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
    /// Where this conversation's unsent draft is kept, so it outlives
    /// this view.
    private let draftKey: String
    @State private var input: String
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.workspaceLayout) private var layout
    /// The pane beside the conversation, on a window wide enough for one.
    @EnvironmentObject private var inspector: WorkspaceInspector
    /// The bars run down the side of the screen (a folding iPhone, in
    /// most of its poses) and not across the top.
    @State private var railed = false
    @StateObject private var dictation = Dictation()
    @ObservedObject private var models = ModelStore.shared
    /// This thread's model. Per conversation, like the MCP switches: a
    /// thread keeps what it last ran on, whatever is picked elsewhere.
    @StateObject private var model: ModelChoice
    private let activity = ThreadActivity.shared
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
    @StateObject private var attachments: PromptAttachments
    /// What was typed before dictation started, so speech appends to it
    /// rather than eating it.
    @State private var typedBeforeDictation = ""
    /// False while a subagent's conversation is pushed on top. That screen
    /// raises the same asks itself (they're its own, or its subagents'),
    /// and two sheets from one stack would fight over the presentation.
    @State private var onTop = true

    init(project: String, session: String?, title: String) {
        self.title = title
        let key = DraftStore.key(project: project, session: session)
        draftKey = key
        _input = State(initialValue: DraftStore.shared.text(for: key))
        _attachments = StateObject(wrappedValue: DraftStore.shared.attachments(for: key))
        _turn = StateObject(wrappedValue: TurnController(project: project, session: session))
        _mcp = StateObject(wrappedValue: McpStore(project: project, session: session))
        _model = StateObject(wrappedValue: ModelChoice(catalogue: .shared, session: session))
        _fileBrowser = StateObject(wrappedValue: FileBrowser(
            project: project, makeLink: { CompanionLink() }
        ))
    }

    /// Commands to offer right now, or nil when the user isn't typing one.
    private var paletteMatches: [AgentCommand]? {
        guard let query = SlashInput.query(input) else { return nil }
        return commands.matching(query)
    }

    /// On a wide window the agent's asks sit in the conversation, above
    /// the prompt bar, the way the Mac shows them: a sheet there would
    /// cover the plan and the changes the answer depends on. A narrow one
    /// keeps the sheet, where it is the whole screen's business anyway.
    private var asksInline: Bool { layout.wide }

    @ViewBuilder
    private var approvals: some View {
        if let permission = turn.permission {
            PermissionCard(request: permission, queued: turn.queuedPermissions, conversation: turn.session) { answer in
                turn.answer(permission, with: answer)
            }
            .frame(maxWidth: Measure.reading)
            .padding(.vertical, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if let question = turn.question {
            QuestionCard(request: question, conversation: turn.session) { answers in
                turn.answer(question, answers: answers)
            }
            .frame(maxWidth: Measure.reading)
            .padding(.vertical, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Transcript(
                rows: turn.rows, diffs: turn.diffs, error: turn.error,
                running: turn.running, activity: turn.activity,
                turnStartedAt: turn.turnStartedAt,
                todos: turn.todos, backgroundWork: turn.backgroundWork, usage: turn.usage,
                loading: turn.loading,
                project: turn.project,
                readingWidth: Measure.reading
            )
            // The prompt bar's own side margin, so the card and the bar
            // below it share an edge.
            if asksInline { approvals.padding(.horizontal, 10) }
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
                models: model,
                agents: agents,
                mcp: mcp,
                onDictate: {
                    if !dictation.recording { typedBeforeDictation = input }
                    dictation.toggle()
                },
                onSend: { turn.running ? turn.abort() : send() }
            )
            // The same column as the conversation above it. The bar's own
            // margin is 6pt tighter than the transcript's gutter, so its
            // edge sits just outside the text, as it does on a phone.
            .frame(maxWidth: Measure.reading + 32)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // Down the side, the system's back button lands in the upper part
        // of the rail, out of the thumb's reach. Ours takes its place at
        // the foot, with the other two.
        .navigationBarBackButtonHidden(railed && !layout.wide)
        .toolbar {
            if railed, !layout.wide {
                ToolbarItem(placement: .bottomBar) {
                    Button { layout.back() } label: {
                        Label("Back", systemImage: "chevron.backward")
                    }
                }
            }
            ToolbarItem(placement: actionPlacement) {
                // Icon and title both: a bar that runs down the side of
                // the screen only takes items that have the pair.
                Button { files = FilesTarget(file: nil, line: nil) } label: {
                    Label("Files", systemImage: "folder")
                }
                .accessibilityLabel("Browse files")
            }
            ToolbarItem(placement: actionPlacement) {
                Button {
                    if layout.wide { toggle(.changes) } else { showingChanges = true }
                } label: {
                    Label("Changes", systemImage: "arrow.triangle.branch")
                }
                .accessibilityLabel("Review changes")
            }
        }
        .modifier(RailReader(railed: $railed))
        .environment(\.openFile, OpenFileAction { path, line in files = FilesTarget(file: path, line: line) })
        .environment(\.fileLinks, fileBrowser.links)
        .focusedSceneValue(\.conversationActions, ConversationActions(
            changes: { if layout.wide { toggle(.changes) } else { showingChanges.toggle() } },
            // The plan has no sheet of its own: on a narrow window it is
            // already at the foot of the conversation.
            plan: { if layout.wide { toggle(.plan) } },
            files: { files = files == nil ? FilesTarget(file: nil, line: nil) : nil },
            allowOnce: {
                if let permission = turn.permission {
                    turn.answer(permission, with: PermissionAnswer(reply: "once"))
                }
            },
            reject: {
                if let permission = turn.permission {
                    turn.answer(permission, with: PermissionAnswer(reply: "reject"))
                }
            },
            waiting: turn.permission != nil
        ))
        .sheet(isPresented: $showingChanges) {
            ChangesView(project: turn.project)
        }
        // One surface at a time, and the same one across a resize: a
        // sheet that is open when the window widens becomes the pane, and
        // the pane becomes its sheet when the window narrows.
        .onChange(of: layout.wide) {
            if layout.wide {
                if showingChanges {
                    showingChanges = false
                    show(.changes)
                }
            } else if inspector.open {
                inspector.open = false
                if inspector.tab == .changes { showingChanges = true }
            }
        }
        .sheet(item: $files) { target in
            FilesView(browser: fileBrowser, file: target.file, line: target.line)
        }
        .sheet(item: onTop && !asksInline ? $turn.permission : .constant(nil)) { request in
            PermissionSheet(request: request, queued: turn.queuedPermissions, conversation: turn.session) { answer in
                turn.answer(request, with: answer)
            }
        }
        .sheet(item: onTop && !asksInline ? $turn.question : .constant(nil)) { request in
            QuestionSheet(request: request, conversation: turn.session) { answers in
                turn.answer(request, answers: answers)
            }
        }
        .onAppear {
            onTop = true
            DraftStore.shared.keep(attachments, for: draftKey)
            inspector.attach(turn: turn)
            activity.enter(turn.session)
        }
        .onDisappear {
            onTop = false
            activity.leave(turn.session, running: turn.running)
            inspector.detach(turn)
            DraftStore.shared.settle(draftKey)
        }
        .onChange(of: input) { DraftStore.shared.set(input, for: draftKey) }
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
            activity.turn(turn.session, running: turn.running)
        }
        .onChange(of: turn.session) {
            // A thread started here now has a session to be known by.
            guard let id = turn.session else { return }
            model.adopt(session: id)
            if onTop { activity.enter(id) }
            if turn.running { activity.turn(id, running: true) }
        }
        .onChange(of: turn.usage?.model) {
            model.observe(model: turn.usage?.model, effort: turn.usage?.variant)
        }
        .animation(.easeOut(duration: 0.15), value: paletteMatches?.count)
        .animation(.easeOut(duration: 0.2), value: turn.permission?.id)
        .animation(.easeOut(duration: 0.2), value: turn.question?.id)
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

    /// Where Files and Changes go. Across the top they sit at the bar's
    /// trailing end, as always. Down the side, the top of the rail is the
    /// far corner of the screen from the hand holding it, so they move to
    /// the rail's foot, where a thumb already is.
    private var actionPlacement: ToolbarItemPlacement {
        railed ? .bottomBar : .topBarTrailing
    }

    private func show(_ tab: SessionInspectorTab) {
        inspector.tab = tab
        guard !inspector.open else { return }
        layout.hideList()
        inspector.open = true
    }

    /// The toolbar's buttons: a second tap on the pane that is showing
    /// puts it away.
    private func toggle(_ tab: SessionInspectorTab) {
        if inspector.open, inspector.tab == tab {
            inspector.open = false
        } else {
            show(tab)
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
        model.pin()
        turn.send(
            text,
            attachments: attachments,
            model: model.selected,
            variant: model.wireVariant,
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
