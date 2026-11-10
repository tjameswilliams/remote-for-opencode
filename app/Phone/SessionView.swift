import RemoteKit
import SwiftUI

/// One conversation with the agent: prompt at the bottom, the turn
/// streaming above it, approvals as a sheet the moment the agent blocks.
///
/// The turn lifecycle itself — send/resume/abort, the event loop, the
/// reconnection design — lives in the shared `TurnController`; this screen
/// is the phone-shaped shell around it: sheets, dictation, scenePhase.
struct SessionView: View {
    let title: String

    @StateObject private var turn: TurnController
    @State private var input = ""
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var dictation = Dictation()
    @ObservedObject private var models = ModelStore.shared
    @ObservedObject private var commands = CommandStore.shared
    @ObservedObject private var agents = AgentStore.shared
    /// Per conversation, unlike the stores above: which MCP servers this
    /// thread exposes is the thread's own property.
    @StateObject private var mcp: McpStore
    @State private var showingChanges = false
    /// The Files sheet, and the file it opens onto when a tool card's name
    /// was tapped.
    @State private var files: FilesTarget?
    /// The project's files: the Files sheet's tree, and the index that
    /// turns file names in the agent's replies into links.
    @StateObject private var fileBrowser: FileBrowser
    @StateObject private var attachments = PromptAttachments()
    /// What was typed before dictation started, so speech appends to it
    /// rather than eating it.
    @State private var typedBeforeDictation = ""
    /// False while a subagent's conversation is pushed on top. That screen
    /// raises the same asks itself (they're its own, or its subagents'),
    /// and two sheets from one stack would fight over the presentation.
    @State private var onTop = true

    init(project: String, session: String?, title: String) {
        self.title = title
        _turn = StateObject(wrappedValue: TurnController(project: project, session: session))
        _mcp = StateObject(wrappedValue: McpStore(project: project, session: session))
        _fileBrowser = StateObject(wrappedValue: FileBrowser(
            project: project, makeLink: { CompanionLink() }
        ))
    }

    /// Commands to offer right now, or nil when the user isn't typing one.
    private var paletteMatches: [AgentCommand]? {
        guard let query = SlashInput.query(input) else { return nil }
        return commands.matching(query)
    }

    var body: some View {
        VStack(spacing: 0) {
            Transcript(
                rows: turn.rows, diffs: turn.diffs, error: turn.error,
                running: turn.running, activity: turn.activity,
                turnStartedAt: turn.turnStartedAt,
                todos: turn.todos, backgroundWork: turn.backgroundWork, usage: turn.usage,
                loading: turn.loading,
                project: turn.project
            )
            if let matches = paletteMatches {
                CommandPalette(commands: matches) { command in
                    // Leave a trailing space when the command wants
                    // arguments, so the caret is where typing continues.
                    input = "/\(command.name)" + (command.takesArguments ? " " : "")
                }
            }
            Composer(
                input: $input,
                running: turn.running,
                dictation: dictation,
                attachments: attachments,
                models: models,
                agents: agents,
                mcp: mcp,
                onDictate: {
                    if !dictation.recording { typedBeforeDictation = input }
                    dictation.toggle()
                },
                onSend: { turn.running ? turn.abort() : send() }
            )
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { files = FilesTarget(file: nil, line: nil) } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("Browse files")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingChanges = true } label: {
                    Image(systemName: "arrow.triangle.branch")
                }
                .accessibilityLabel("Review changes")
            }
        }
        .environment(\.openFile, OpenFileAction { path, line in files = FilesTarget(file: path, line: line) })
        .environment(\.fileLinks, fileBrowser.links)
        .sheet(isPresented: $showingChanges) {
            ChangesView(project: turn.project)
        }
        .sheet(item: $files) { target in
            FilesView(browser: fileBrowser, file: target.file, line: target.line)
        }
        .sheet(item: onTop ? $turn.permission : .constant(nil)) { request in
            PermissionSheet(request: request, queued: turn.queuedPermissions, conversation: turn.session) { answer in
                turn.answer(request, with: answer)
            }
        }
        .sheet(item: onTop ? $turn.question : .constant(nil)) { request in
            QuestionSheet(request: request, conversation: turn.session) { answers in
                turn.answer(request, answers: answers)
            }
        }
        .onAppear { onTop = true }
        .onDisappear { onTop = false }
        .onChange(of: attachments.error) {
            if let message = attachments.error { turn.error = message }
        }
        .task {
            turn.active = scenePhase == .active
            // Watch first, then load: anything that lands between the two
            // arrives through both and dedupes by part id, where the other
            // order would leave a gap. The watch is what makes a turn
            // driven from the OpenCode TUI show up here live.
            turn.watch()
            await turn.loadTranscript()
        }
        .task { await models.loadIfNeeded() }
        .task { await commands.loadIfNeeded() }
        .task { await agents.loadIfNeeded() }
        .task { await mcp.loadIfNeeded() }
        .task { await fileBrowser.loadIndexIfNeeded() }
        .onChange(of: turn.running) {
            // Files the agent just created should link too.
            if !turn.running { Task { await fileBrowser.reloadIndex() } }
        }
        .animation(.easeOut(duration: 0.15), value: paletteMatches?.count)
        .onChange(of: scenePhase) {
            turn.active = scenePhase == .active
            // Back on screen with a turn unfinished: the socket is dead
            // (iOS killed it), the Mac's work isn't. Pick the turn back up.
            if scenePhase == .active, turn.running { turn.resume() }
            if scenePhase == .active {
                // The watch died with the socket, and whatever the TUI did
                // while this was backgrounded is a gap only the transcript
                // can fill: watch again, then reload (upserts dedupe).
                turn.watch()
                Task { await turn.loadTranscript() }
            }
            // Leaving with the mic live would keep recording off-screen.
            if scenePhase != .active { dictation.stop() }
        }
        .onChange(of: dictation.transcript) {
            guard !dictation.transcript.isEmpty else { return }
            let prefix = typedBeforeDictation.isEmpty ? "" : typedBeforeDictation + " "
            input = prefix + dictation.transcript
        }
        .onChange(of: dictation.error) {
            if let message = dictation.error { turn.error = message }
        }
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        // Order matters: stop the recogniser and drop its transcript before
        // clearing, or its next partial result refills the field.
        dictation.reset()
        typedBeforeDictation = ""
        input = ""
        // A multi-line TextField holds uncommitted text — the predictive
        // suggestion sitting in the field — and commits it to the binding
        // after our button action returns, refilling what we just cleared.
        // Clearing again on the next tick wins that race.
        Task { @MainActor in input = "" }
        turn.send(
            text,
            attachments: attachments,
            model: models.selected,
            agent: agents.selected?.name,
            knownCommands: commands.commands,
            mcp: mcp.wireMap
        )
    }
}

/// What the Files sheet opens onto: the project root, or one file.
private struct FilesTarget: Identifiable {
    let id = UUID()
    let file: String?
    let line: Int?
}
