import RemoteKit
import SwiftUI
import UniformTypeIdentifiers

/// The workspace's left column: which Mac, which conversation, which
/// project. Structure is space and weight, not separators — the sidebar
/// list style already agrees with the design language.
struct WorkspaceSidebar: View {
    @ObservedObject var state: WorkspaceState
    /// Which threads are working, and which hold an unread answer.
    @ObservedObject private var activity = ThreadActivity.shared
    /// The list's own selection, forwarded to the store from `onChange`.
    /// Bound to the store directly, the outline view writes it from
    /// inside SwiftUI's update pass, and a published property written
    /// there is undefined behavior (SwiftUI says so in the log); on one
    /// Mac it surfaced as an AppKit layout loop that took the window
    /// down a few seconds after every click on a conversation.
    @State private var selected: WorkspaceSelection?
    /// Same arrangement for the search field, which AppKit's field editor
    /// writes on every keystroke and on focus changes.
    @State private var query = ""
    @State private var renaming: Session?
    @State private var newTitle = ""
    /// Disclosure the user has set by hand, by project id. Anything absent
    /// falls back to the default: only the freshest project open.
    @State private var toggled: [String: Bool] = [:]
    /// Threads whose subagents the user has shown or hidden by hand, by
    /// session id. Anything absent follows `showsSubagents`' default.
    @State private var threadToggled: [String: Bool] = [:]
    /// How many conversations each expanded project shows, by group id.
    /// A project can hold hundreds; they arrive newest first, a page at a time.
    @State private var shown: [String: Int] = [:]
    /// This Mac's folders come from a real picker; a remote Mac's disk
    /// can't be browsed from here, so its path gets typed instead.
    @State private var pickingFolder = false
    @State private var typingFolder = false
    @State private var typedFolderPath = ""

    var body: some View {
        List(selection: $selected) {
            chatSection
            scheduledSection
            macSection
            if let error = state.error {
                Section {
                    Label(error, systemImage: "wifi.exclamationmark")
                        .foregroundStyle(Color.inkMuted)
                        .font(.callout)
                }
            }
            groupSection
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 340)
        .safeAreaInset(edge: .top, spacing: 0) { searchField }
        // Two-way sync with the store, each direction guarded so the
        // echo of its own write is a no-op rather than a second publish.
        .onAppear {
            selected = state.selection
            query = state.search
        }
        .onChange(of: selected) {
            if state.selection != selected { state.selection = selected }
        }
        .onChange(of: state.selection) {
            if selected != state.selection { selected = state.selection }
        }
        .onChange(of: query) {
            guard state.search != query else { return }
            state.search = query
            state.searchChanged()
        }
        .onChange(of: state.search) {
            if query != state.search { query = state.search }
        }
        // A turn finished or a thread was left: the list's copy is old.
        .onChange(of: activity.stale) {
            Task { await state.loadSessions(quiet: true) }
        }
        // A thread working in the background has nobody watching it, so
        // while one is, the list asks again until it stops: that is what
        // turns its pulsing dot into an unread one.
        // A turn streaming in this window counts too: it can start a
        // subagent at any moment, and its row should appear under the
        // thread while it works, not when the turn is over.
        .task(id: polling) {
            guard polling else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                await state.loadSessions(quiet: true)
            }
        }
        .alert("Rename session", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Save") {
                if let s = renaming { state.rename(s, to: newTitle) }
                renaming = nil
            }
        }
        .fileImporter(
            isPresented: $pickingFolder, allowedContentTypes: [.folder]
        ) { result in
            if case let .success(url) = result { state.addFolder(url.path) }
        }
        .alert("Add a folder on \(state.activePeer?.name ?? "this Mac")", isPresented: $typingFolder) {
            TextField("~/path/to/project", text: $typedFolderPath)
            Button("Cancel", role: .cancel) { typingFolder = false }
            Button("Add") {
                let path = typedFolderPath
                typedFolderPath = ""
                state.addFolder(path)
            }
        } message: {
            Text("The full path of the folder, as that Mac sees it.")
        }
    }

    private var polling: Bool {
        activity.streaming || state.sessions.contains { $0.busy == true }
    }

    /// The very first row, where Claude Code and Codex keep theirs: a
    /// conversation that belongs to no project. Absent only while the
    /// project list is still on its way (or from a companion too old to
    /// send a chat folder).
    @ViewBuilder
    private var chatSection: some View {
        if let chat = state.chatProject {
            Section {
                Label("New Chat", systemImage: "plus.bubble")
                    .tag(WorkspaceSelection.project(chat))
                    .help("Start a conversation outside any project (⇧⌘N)")
            }
        }
    }

    /// The standing entry above everything else: what this Mac runs on
    /// its own, reachable without hunting through the toolbar.
    private var scheduledSection: some View {
        Section {
            Label("Scheduled", systemImage: "clock.badge")
                .tag(WorkspaceSelection.schedules)
            // Over the wire, so it works for a remote Mac too: its own
            // opencode.json is what gets edited.
            Label("MCP Servers", systemImage: "wrench.and.screwdriver")
                .tag(WorkspaceSelection.mcpServers)
            // Edits this Mac's own opencode.json, so a remote Mac's
            // workspace has nothing to show here.
            if state.activePeer == nil {
                // A trailing count rather than `.badge`: on macOS 14 the
                // badge modifier swallows the row's tag and the row can no
                // longer be selected at all.
                HStack {
                    Label("Model Sources", systemImage: "cpu")
                    if !modelSources.pending.isEmpty {
                        Spacer()
                        Text("\(modelSources.pending.count)")
                            .font(.caption)
                            .foregroundStyle(Color.clay)
                    }
                }
                .tag(WorkspaceSelection.modelSources)
            }
        }
    }

    @ObservedObject private var modelSources = ModelSourceStore.shared

    /// This Mac, then every paired Mac. The active one's dot is honest —
    /// green until a request fails, red after; an inactive remote Mac gets
    /// the neutral dot because nothing has been asked of it yet.
    @Environment(\.openWindow) private var openWindow

    private var macSection: some View {
        Section("Macs") {
            macRow(name: "This Mac", peer: nil)
            ForEach(state.pairedMacs) { peer in
                macRow(name: peer.name, peer: peer)
            }
            Button {
                openWindow(id: "devices")
            } label: {
                Label("Pair another Mac…", systemImage: "plus")
                    .font(.callout)
                    .foregroundStyle(Color.inkMuted)
            }
            .buttonStyle(.plain)
        }
    }

    private func macRow(name: String, peer: PairedPeer?) -> some View {
        let active = state.activePeer?.id == peer?.id
        return Button {
            state.selectPeer(peer)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(active ? (state.error == nil ? Color.green : .red) : Color.gray.opacity(0.5))
                    .frame(width: 8, height: 8)
                Text(name)
                    .fontWeight(active ? .semibold : .regular)
                if peer?.legacy == true {
                    Spacer()
                    Text("update")
                        .font(.caption2.smallCaps())
                        .foregroundStyle(Color.inkFaint)
                        .help("This Mac runs a pre-1.2 companion — update it for the best connection.")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            active
                ? "\(name), active\(state.error == nil ? "" : ", unreachable")"
                : name
        )
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            TextField("Search projects and sessions", text: $query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            // The lists load once per window otherwise, and a session
            // started in a terminal has no way to announce itself.
            Button {
                Task { await state.load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(state.loading)
            .help("Refresh sessions and projects (⌘R)")
            .accessibilityLabel("Refresh sessions and projects")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    /// The grouped list, built fresh from whatever the last round trips
    /// returned. Session matching happened on the active Mac; project
    /// names are matched here, so a search covers both.
    private var groups: [ProjectGroup] {
        ProjectGrouping.groups(
            projects: state.projects, sessions: state.sessions, search: state.search
        )
    }

    /// The one project open by default: the freshest, so continuing the
    /// last conversation is the state the sidebar arrives in.
    private var defaultExpandedID: String? {
        ProjectGrouping.defaultExpanded(groups)?.id
    }

    private func isExpanded(_ group: ProjectGroup) -> Bool {
        // A search result that stayed folded would be a result withheld.
        if !state.search.isEmpty { return true }
        return toggled[group.id] ?? (group.id == defaultExpandedID)
    }

    @ViewBuilder
    private var groupSection: some View {
        Section(state.search.isEmpty ? "Projects" : "Results") {
            ForEach(groups) { group in
                projectRow(group)
                if isExpanded(group) {
                    // Searching means looking for a conversation, not a
                    // place to start one. The chat folder's "new" row is
                    // the one at the top of the sidebar.
                    if state.search.isEmpty, !group.project.worktree.isEmpty,
                       group.project.scratch != true {
                        Label("New Session", systemImage: "plus")
                            .font(.callout)
                            .foregroundStyle(Color.inkMuted)
                            .padding(.leading, indent)
                            .tag(WorkspaceSelection.project(group.project))
                    }
                    ForEach(group.sessions.prefix(visibleCount(group))) { session in
                        sessionRow(session)
                        if showsSubagents(session) {
                            ForEach(state.threads.subagents(of: session.id)) { row in
                                subagentRow(row)
                            }
                        }
                    }
                    showMoreRow(group)
                }
            }
            if state.search.isEmpty {
                Button {
                    // A remote Mac's disk can't be browsed from here.
                    if state.activePeer == nil {
                        pickingFolder = true
                    } else {
                        typingFolder = true
                    }
                } label: {
                    Label("Add Folder…", systemImage: "plus")
                        .font(.callout)
                        .foregroundStyle(Color.inkMuted)
                }
                .buttonStyle(.plain)
            } else if groups.isEmpty, !state.loading {
                Text("No matching projects or sessions")
                    .font(.callout)
                    .foregroundStyle(Color.inkMuted)
            }
        }
    }

    /// Nested rows sit past the disclosure chevron's column, so a group
    /// reads as one indented block under its project.
    private let indent: CGFloat = 16

    /// Conversations per page in an expanded project.
    private static let pageSize = 10

    /// A search shows every match: a result paged out of sight would be a
    /// result withheld.
    private func visibleCount(_ group: ProjectGroup) -> Int {
        state.search.isEmpty ? shown[group.id] ?? Self.pageSize : group.sessions.count
    }

    @ViewBuilder
    private func showMoreRow(_ group: ProjectGroup) -> some View {
        let remaining = group.sessions.count - visibleCount(group)
        if remaining > 0 {
            Button {
                withAnimation(Motion.easeOut(0.25)) {
                    shown[group.id] = visibleCount(group) + Self.pageSize
                }
            } label: {
                Label("Show \(min(remaining, Self.pageSize)) More", systemImage: "ellipsis")
                    .font(.callout)
                    .foregroundStyle(Color.inkMuted)
                    .padding(.leading, indent)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show more conversations, \(remaining) hidden")
        }
    }

    private func projectRow(_ group: ProjectGroup) -> some View {
        Button {
            withAnimation(Motion.easeOut(0.25)) {
                toggled[group.id] = !isExpanded(group)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.inkMuted)
                    .rotationEffect(.degrees(isExpanded(group) ? 90 : 0))
                Text(group.project.displayName)
                Spacer()
                if group.project.known == false {
                    // Discovered on disk, never opened with OpenCode;
                    // starting a session here is what opens it.
                    Text("new")
                        .font(.caption2.smallCaps())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(Color.inkMuted)
                } else if !group.sessions.isEmpty, !isExpanded(group) {
                    // A folded group still says how much it holds, and
                    // whether anything inside wants a look.
                    ThreadStatusDot(status: activity.status(of: group.sessions))
                    Text("\(group.sessions.count)")
                        .font(.caption)
                        .foregroundStyle(Color.inkFaint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "\(group.project.displayName), \(isExpanded(group) ? "expanded" : "collapsed"), \(group.sessions.count) sessions"
        )
        .contextMenu {
            if !group.project.worktree.isEmpty {
                Button(group.project.scratch == true ? "New Chat" : "New Session") {
                    state.selection = .project(group.project)
                }
            }
            if group.project.added == true {
                Button("Remove from Projects", role: .destructive) {
                    state.removeFolder(group.project)
                }
            }
        }
    }

    /// Whether a thread's subagents are listed under it. By default only
    /// where they matter right now: under the thread on screen (or the
    /// thread of the subagent on screen), and under any thread with a
    /// subagent at work. Every thread that ever started one, opened out,
    /// would bury the threads themselves.
    private func showsSubagents(_ session: Session) -> Bool {
        guard state.threads.hasSubagents(session.id) else { return false }
        if let toggled = threadToggled[session.id] { return toggled }
        if case let .session(selected) = state.selection,
           state.threads.thread(of: selected.id)?.id == session.id {
            return true
        }
        return state.threads.subagents(of: session.id).contains { $0.session.busy == true }
    }

    /// No directory subtitle here: the project row above already says it.
    /// A thread that started subagents carries a chevron in the gutter its
    /// indent would otherwise leave empty, so every title keeps its edge.
    private func sessionRow(_ session: Session) -> some View {
        HStack(spacing: 0) {
            Group {
                if state.threads.hasSubagents(session.id) {
                    let count = state.threads.subagents(of: session.id).count
                    Button {
                        withAnimation(Motion.easeOut(0.25)) {
                            threadToggled[session.id] = !showsSubagents(session)
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Color.inkFaint)
                            .rotationEffect(.degrees(showsSubagents(session) ? 90 : 0))
                            .frame(width: indent, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showsSubagents(session) ? "Hide subagents" : "Show subagents")
                    .accessibilityLabel(
                        "\(count) \(count == 1 ? "subagent" : "subagents"), \(showsSubagents(session) ? "shown" : "hidden")"
                    )
                } else {
                    Color.clear.frame(width: indent, height: 1)
                }
            }
            Text(session.title ?? "Untitled session")
                .lineLimit(1)
            Spacer(minLength: 6)
            ThreadStatusDot(status: activity.status(of: session))
        }
        .tag(WorkspaceSelection.session(session))
        .contextMenu {
            Button("Rename…") {
                renaming = session
                newTitle = session.title ?? ""
            }
            Button("Delete", role: .destructive) {
                state.delete(session)
            }
        }
    }

    /// A subagent under the thread that started it, one step in per level.
    /// Selecting it opens its own conversation, read only.
    private func subagentRow(_ row: SessionThreads.Row) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.caption2)
                .foregroundStyle(Color.inkFaint)
            Text(row.session.title ?? "Subagent")
                .font(.callout)
                .foregroundStyle(Color.inkMuted)
                .lineLimit(1)
            Spacer(minLength: 0)
            ThreadStatusDot(status: activity.status(ofSubagent: row.session))
        }
        .padding(.leading, indent + CGFloat(row.depth) * 12)
        .tag(WorkspaceSelection.session(row.session))
        .accessibilityLabel("Subagent, \(row.session.title ?? "untitled")")
    }
}
