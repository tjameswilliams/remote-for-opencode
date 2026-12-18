import RemoteKit
import SwiftUI

/// The launcher: every project, with its conversations nested underneath.
/// Tap a project to expand it; the freshest one arrives already open, so
/// continuing the last conversation stays one tap. Both lists come from
/// the Mac in one round trip each; pull-to-refresh re-asks. Errors render
/// inline where the list would be: on a phone, away from home, "couldn't
/// reach your Mac" IS the content.
struct HomeView: View {
    @State private var projects: [Project] = []
    @State private var sessions: [Session] = []
    /// The Mac's whole list: `sessions`, plus the subagent sessions that
    /// sit under them. `sessions` stays threads only.
    @State private var threads = SessionThreads()
    /// Threads whose subagents the user has shown or hidden by hand, by
    /// session id. Anything absent follows `showsSubagents`' default.
    @State private var threadToggled: [String: Bool] = [:]
    /// Which threads are working, and which hold an unread answer.
    @ObservedObject private var activity = ThreadActivity.shared
    /// Disclosure the user has set by hand, by project id. Anything absent
    /// falls back to the default: only the freshest project open.
    @State private var toggled: [String: Bool] = [:]
    /// How many conversations each expanded project shows, by group id.
    /// A project can hold hundreds; they arrive newest first, a page at a time.
    @State private var shown: [String: Int] = [:]
    @State private var error: String?
    /// Asks the agent is blocked on right now, across the projects worked
    /// in most recently. Answerable from the list, without opening the
    /// conversation each one belongs to.
    @State private var waiting: [WaitingAsk] = []
    #if LIVE_ACTIVITY_SPIKE
    @State private var showingSpike = false
    #endif
    @State private var loading = false
    /// Nil = unknown/checking, true = a path to the Mac exists right now.
    @State private var reachable: Bool?
    @State private var search = ""
    /// Debounces typing into one request per pause, so a search doesn't
    /// fire a round trip to the Mac per keystroke.
    @State private var searchTask: Task<Void, Never>?
    @State private var renaming: Session?
    @State private var newTitle = ""
    /// The phone can't browse the Mac's disk, so a new project source is a
    /// typed path, validated on the Mac.
    @State private var addingFolder = false
    @State private var confirmingRestart = false
    /// True from the tap until the Mac's lists come back from the fresh
    /// server, so a second tap can't stack restarts.
    @State private var restarting = false
    @State private var newFolderPath = ""
    /// The Mac's scheduled tasks; created here so the list survives
    /// pushing in and out of the schedules screen.
    @StateObject private var schedules = ScheduleStore()
    /// The Mac's MCP servers and their defaults, same lifetime reasoning.
    @StateObject private var mcpServers = McpRegistryStore()
    /// Bound so screens without a link of their own (the schedules page
    /// opening a run's output) can still push.
    @State private var path = NavigationPath()
    /// What the detail side shows. One selection serves both shapes of
    /// this screen: beside the list on a wide window, pushed over it on a
    /// narrow one. The system moves between the two without rebuilding
    /// the conversation, so a draft or a running turn survives a phone
    /// being folded or a window being resized.
    @State private var selection: Destination?
    /// The list stays beside the conversation wherever there is room;
    /// left to itself the system hides it behind a button.
    @State private var columns: NavigationSplitViewVisibility = .all
    /// Which of the two shows when there is only room for one.
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    /// The pane on the far side of the conversation (changes and plan),
    /// which the showing conversation opens and fills.
    @StateObject private var inspector = WorkspaceInspector()
    @Environment(\.scenePhase) private var scenePhase
    /// Read out here, above the split view: inside it, the list's own
    /// column always reports compact.
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
            sidebar
        } detail: {
            NavigationStack(path: $path) {
                detail
                    // ScheduleListView pushes Session values directly; they
                    // land in the same session screen as the launcher's rows.
                    .navigationDestination(for: Session.self) { session in
                        SessionView(
                            project: session.directory ?? "", session: session.id,
                            title: session.title ?? "Session"
                        )
                    }
                    // A subagent card in any conversation opens the
                    // subagent's own, stacked on the one that started it so
                    // Back returns there.
                    .navigationDestination(for: SubagentRoute.self) { route in
                        SubagentSessionView(route: route)
                    }
            }
            // Hung on the stack, not on the conversation inside it, so
            // the conversation's title and toolbar still reach the bar.
            .inspector(isPresented: $inspector.open) {
                if let turn = inspector.turn {
                    SessionInspector(turn: turn, tab: $inspector.tab)
                    // Wider than the system's 280: a diff needs the columns.
                    .inspectorColumnWidth(min: 320, ideal: 400, max: 480)
                }
            }
        }
        .environmentObject(inspector)
        .environment(\.workspaceLayout, WorkspaceLayout(
            wide: sizeClass == .regular,
            hideList: { columns = .detailOnly },
            back: {
                if path.isEmpty {
                    selection = nil
                    compactColumn = .sidebar
                } else {
                    path.removeLast()
                }
            }
        ))
        .focusedSceneValue(\.launcherActions, LauncherActions(
            newChat: {
                if let chat = projects.first(where: { $0.scratch == true }) {
                    selection = .project(chat)
                }
            },
            refresh: { Task { await load() } },
            previousSession: { step(-1) },
            nextSession: { step(1) }
        ))
        // Whatever was pushed on top belonged to the previous selection.
        .onChange(of: selection) {
            path = NavigationPath()
            if selection != nil { compactColumn = .detail }
        }
        // Opening out from a narrow window with a conversation showing,
        // the system leaves the list hidden. The point of the extra
        // width is to have both.
        .onChange(of: sizeClass) {
            if sizeClass == .regular { columns = .all }
        }
    }

    /// Moves the selection through the conversations the list is showing,
    /// in the order it shows them. From nothing selected, either direction
    /// lands on the first.
    private func step(_ offset: Int) {
        let visible = groups.filter(isExpanded).flatMap { $0.sessions.prefix(visibleCount($0)) }
        guard !visible.isEmpty else { return }
        guard case let .session(current) = selection,
              let index = visible.firstIndex(where: { $0.id == current.id })
        else {
            selection = .session(visible[0])
            return
        }
        let next = index + offset
        if visible.indices.contains(next) { selection = .session(visible[next]) }
    }

    /// The selected destination, keyed by what it is so choosing another
    /// conversation builds a fresh screen instead of re-pointing this one.
    @ViewBuilder
    private var detail: some View {
        switch selection {
        case let .session(session) where session.parent != nil:
            // A subagent picked in the list: its own conversation, read
            // only, exactly as its card in the thread opens it.
            SubagentSessionView(route: SubagentRoute(
                session: session.id, project: session.directory ?? "",
                title: session.title ?? "Subagent", agent: nil
            ))
            .id(selection)
        case let .session(session):
            SessionView(
                project: session.directory ?? "", session: session.id,
                title: session.title ?? "Session"
            )
            .id(selection)
        case let .project(project):
            // A fresh chat is titled for what it is, not for the
            // folder that quietly holds it.
            SessionView(
                project: project.worktree, session: nil,
                title: project.scratch == true ? "New Chat" : project.displayName
            )
            .id(selection)
        case .schedules:
            ScheduleListView(
                store: schedules, models: ModelStore.shared, projects: projects
            ) { session in
                path.append(session)
            }
        case .mcpServers:
            McpServersView(store: mcpServers)
        case nil:
            // Only ever seen on a wide window: a narrow one shows the
            // list until something is chosen.
            VStack(spacing: 12) {
                BrandWordmark(height: 15, color: .inkFaint)
                Text("Choose a conversation, or start a new one.")
                    .foregroundStyle(Color.inkMuted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvas)
        }
    }

    private var sidebar: some View {
            List(selection: $selection) {
                if let error {
                    Section {
                        Label(error, systemImage: "wifi.exclamationmark")
                            .foregroundStyle(Color.inkMuted)
                    }
                }
                needsYouSection
                chatSection
                toolsSection
                groupSection
            }
            // The grouped look this list has always had; a split view's
            // column would otherwise restyle it as a sidebar.
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Beside a conversation the list is a 320pt column whose
                // bar also holds the button that hides it: no room for the
                // wordmark, which the system would fold into a "more"
                // menu along with the status dot. It shows on the empty
                // conversation side instead.
                if sizeClass != .regular {
                    ToolbarItem(placement: .principal) {
                        // 15 rather than 13: five rows of whole-point cells.
                        BrandWordmark(height: 15, color: .ink)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // The standing answer to "is my Mac in reach?" — probed
                    // over the punched path, which is the only honest test:
                    // it proves packets travel, from home or anywhere.
                    Circle()
                        .fill(reachable == true ? .green : reachable == false ? .red : .gray)
                        .frame(width: 10, height: 10)
                        .accessibilityLabel(
                            reachable == true ? "Mac connected"
                                : reachable == false ? "Mac unreachable" : "Checking"
                        )
                }
            }
            .overlay {
                if loading, sessions.isEmpty, projects.isEmpty {
                    ProgressView("Reaching your Mac…")
                }
            }
            .searchable(text: $search, prompt: "Search projects and sessions")
            .onChange(of: search) {
                searchTask?.cancel()
                searchTask = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    await loadSessions()
                }
            }
            .refreshable { await load() }
            .task { await load() }
            // A turn finished or a thread was left: the list's copy is old.
            .onChange(of: activity.stale) {
                Task { await loadSessions(quiet: true) }
            }
            // A thread working in the background has nobody watching it,
            // so while one is and this list is on screen, it asks again
            // until the thread stops: that is what turns its pulsing dot
            // into an unread one.
            // A turn streaming on this device counts too (the list stays
            // beside it on a wide window): it can start a subagent at any
            // moment, and its row should appear while it works.
            .task(id: polling) {
                guard polling else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    await loadSessions(quiet: true)
                }
            }
            // Returning to the app is the moment a session started
            // elsewhere (the OpenCode CLI on the Mac) should already be in
            // the list, without knowing to pull down.
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await load() }
            }
            .confirmationDialog(
                "Restart OpenCode on your Mac?",
                isPresented: $confirmingRestart, titleVisibility: .visible
            ) {
                Button("Restart", role: .destructive) { Task { await restartOpenCode() } }
            } message: {
                Text("Any turn that's running stops. Use this when OpenCode is stuck or crashing, or to pick up a config change.")
            }
            .alert("Rename session", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )) {
                TextField("Title", text: $newTitle)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Save") { if let s = renaming { rename(s, to: newTitle) } }
            }
            .alert("Add a folder on your Mac", isPresented: $addingFolder) {
                TextField("~/path/to/project", text: $newFolderPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { addingFolder = false }
                Button("Add") {
                    let path = newFolderPath
                    newFolderPath = ""
                    addFolder(path)
                }
            } message: {
                Text("The full path of the folder, as your Mac sees it. It becomes a project you can start sessions in.")
            }
    }

    /// Equal by what it points at, not by every field: a session that was
    /// renamed or touched since it was selected is still the selection.
    private enum Destination: Hashable {
        case session(Session)
        case project(Project)
        case schedules
        case mcpServers

        private var key: String {
            switch self {
            case let .session(session): "session:\(session.id)"
            case let .project(project): "project:\(project.id)"
            case .schedules: "schedules"
            case .mcpServers: "mcp"
            }
        }

        static func == (lhs: Destination, rhs: Destination) -> Bool { lhs.key == rhs.key }
        func hash(into hasher: inout Hasher) { hasher.combine(key) }
    }

    #if DEBUG
    /// Stands in for the Mac in tools/uiharness, which has none to ask.
    /// Debug-only so a shipped build cannot reach it.
    static var harnessData: (projects: [Project], sessions: [Session], waiting: [WaitingAsk])?
    /// The session the harness wants open when the lists land.
    static var harnessSelection: String?
    #endif

    private func load() async {
        #if DEBUG
        if let mock = Self.harnessData {
            projects = mock.projects
            threads = SessionThreads(mock.sessions)
            sessions = threads.threads
            activity.observe(sessions)
            waiting = mock.waiting
            reachable = true
            if selection == nil, let id = Self.harnessSelection,
               let session = mock.sessions.first(where: { $0.id == id }) {
                // Once: the list loads again each time it comes back
                // on screen, and must not undo a Back.
                Self.harnessSelection = nil
                selection = .session(session)
            }
            return
        }
        #endif
        loading = true
        defer { loading = false }
        error = nil
        // Probe alongside the lists, not before them — the lists are their
        // own proof of reach when they arrive, and a successful probe
        // leaves a proven punch path for the next request to reuse.
        Task { reachable = await PunchClient.shared.reachable().isSuccess }
        await loadSessions()
        for await event in CompanionLink().run(Wire.Request(kind: "projects")) {
            switch event.kind {
            case "projects": projects = event.projects ?? []
            case "failed": error = event.text
            default: break
            }
        }
        await loadWaiting()
    }

    /// How many projects are asked what they are blocked on. The Mac
    /// answers per project, so this is a round trip each; the freshest few
    /// are where an agent is plausibly still running.
    private static let waitingProjects = 6

    /// Failures here stay quiet: this is a convenience on top of the
    /// lists, and the lists have already said whether the Mac is in reach.
    private func loadWaiting() async {
        var seen = Set<String>()
        let directories = sessions
            .sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
            .compactMap(\.directory)
            .filter { seen.insert($0).inserted }
            .prefix(Self.waitingProjects)
        let found = await withTaskGroup(of: [WaitingAsk].self) { group in
            for directory in directories {
                group.addTask {
                    var request = Wire.Request(kind: "pending")
                    request.project = directory
                    var asks: [WaitingAsk] = []
                    for await event in CompanionLink().run(request) where event.kind == "pending" {
                        asks += (event.permissions ?? []).map { WaitingAsk(directory: directory, kind: .permission($0)) }
                        asks += (event.questions ?? []).map { WaitingAsk(directory: directory, kind: .question($0)) }
                    }
                    return asks
                }
            }
            var all: [WaitingAsk] = []
            for await asks in group { all += asks }
            return all
        }
        waiting = found.sorted { $0.id < $1.id }
    }

    /// Same gate as the conversation's own sheet: the device confirms it
    /// is you before granting, never before declining.
    private func answer(_ ask: WaitingAsk, _ request: PermissionRequest, _ reply: String) {
        Task {
            if reply != "reject", await !Approver.confirm() { return }
            waiting.removeAll { $0.id == ask.id }
            var wire = Wire.Request(kind: "permission")
            wire.permissionID = request.id
            wire.project = ask.directory
            wire.reply = reply
            for await event in CompanionLink().run(wire) where event.kind == "failed" {
                error = event.text
                // Nothing was decided; put it back to be answered again.
                await loadWaiting()
            }
        }
    }

    /// What is blocked on the user, first: the reason most visits to this
    /// screen happen at all. A permission can be answered here, where the
    /// command is in view; a question opens its conversation, because its
    /// answer is a form.
    @ViewBuilder
    private var needsYouSection: some View {
        if search.isEmpty, !waiting.isEmpty {
            Section("Needs You") {
                ForEach(waiting) { ask in
                    VStack(alignment: .leading, spacing: 8) {
                        Button { open(ask) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title(of: ask))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.ink)
                                    .lineLimit(1)
                                Text(ask.summary)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(Color.inkMuted)
                                    .lineLimit(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if case let .permission(request) = ask.kind {
                            HStack(spacing: 8) {
                                Button("Reject", role: .destructive) { answer(ask, request, "reject") }
                                Spacer()
                                Button("Allow Once") { answer(ask, request, "once") }
                                    .buttonStyle(.borderedProminent)
                                    // The approval sheet's colour, so the
                                    // same verb looks the same everywhere.
                                    .tint(Color.clay)
                            }
                            // Bordered, so each is its own tap target in
                            // a row that is otherwise one.
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func session(of ask: WaitingAsk) -> Session? {
        ask.sessionID.flatMap { id in sessions.first { $0.id == id } }
    }

    private func title(of ask: WaitingAsk) -> String {
        session(of: ask)?.title ?? (ask.directory as NSString).lastPathComponent
    }

    private func open(_ ask: WaitingAsk) {
        if let session = session(of: ask) { selection = .session(session) }
    }

    /// The Mac answers as soon as the old server is told to stop; the new
    /// one takes a few seconds to come up, so the lists are re-read after
    /// a pause (the same wait the MCP screen's restart uses).
    private func restartOpenCode() async {
        restarting = true
        defer { restarting = false }
        error = nil
        var failed = false
        for await event in CompanionLink().run(Wire.Request(kind: "opencode.restart"))
            where event.kind == "failed" {
            error = event.text
            failed = true
        }
        guard !failed else { return }
        try? await Task.sleep(for: .seconds(4))
        await load()
    }

    /// The grouped list, built fresh from whatever the last round trips
    /// returned. Session matching happened on the Mac; project names are
    /// matched here, so a search covers both.
    private var groups: [ProjectGroup] {
        ProjectGrouping.groups(projects: projects, sessions: sessions, search: search)
    }

    /// The one project open by default: the freshest, so "continue where I
    /// left off" is the state the launcher arrives in.
    private var defaultExpandedID: String? {
        ProjectGrouping.defaultExpanded(groups)?.id
    }

    /// The very first row, where Claude Code and Codex keep theirs: a
    /// conversation that belongs to no project. Absent while the project
    /// list is still on its way, from a companion too old to send a chat
    /// folder, and during a search (which is for finding, not starting).
    @ViewBuilder
    private var chatSection: some View {
        if search.isEmpty, let chat = projects.first(where: { $0.scratch == true }) {
            Section {
                NavigationLink(value: Destination.project(chat)) {
                    Label("New Chat", systemImage: "plus.bubble")
                        .foregroundStyle(Color.ink)
                }
            }
        }
    }

    /// Rows rather than toolbar buttons: the bar above this list is a
    /// phone's width at most (it is the list's own column on a wide
    /// window), with room for the wordmark and the status dot.
    @ViewBuilder
    private var toolsSection: some View {
        if search.isEmpty {
            Section {
                NavigationLink(value: Destination.schedules) {
                    Label("Scheduled Tasks", systemImage: "clock.badge")
                        .foregroundStyle(Color.ink)
                }
                NavigationLink(value: Destination.mcpServers) {
                    Label("MCP Servers", systemImage: "wrench.and.screwdriver")
                        .foregroundStyle(Color.ink)
                }
                Button { confirmingRestart = true } label: {
                    Label(
                        restarting ? "Restarting OpenCode…" : "Restart OpenCode",
                        systemImage: "arrow.clockwise.circle"
                    )
                    .foregroundStyle(restarting ? Color.inkMuted : Color.ink)
                }
                .disabled(restarting)
                #if LIVE_ACTIVITY_SPIKE
                Button { showingSpike = true } label: {
                    Label("Live Activity Spike", systemImage: "waveform.path.ecg")
                        .foregroundStyle(Color.ink)
                }
                .sheet(isPresented: $showingSpike) { SpikeView() }
                #endif
            }
        }
    }

    private var polling: Bool {
        activity.streaming || sessions.contains { $0.busy == true }
    }

    private func isExpanded(_ group: ProjectGroup) -> Bool {
        // A search result that stayed folded would be a result withheld.
        if !search.isEmpty { return true }
        return toggled[group.id] ?? (group.id == defaultExpandedID)
    }

    @ViewBuilder
    private var groupSection: some View {
        Section(search.isEmpty ? "Projects" : "Results") {
            ForEach(groups) { group in
                projectRow(group)
                if isExpanded(group) {
                    // Searching means looking for a conversation, not a
                    // place to start one. The chat folder's "new" row is
                    // the one at the top of the screen.
                    if search.isEmpty, !group.project.worktree.isEmpty,
                       group.project.scratch != true {
                        NavigationLink(value: Destination.project(group.project)) {
                            Label("New Session", systemImage: "plus")
                                .foregroundStyle(Color.inkMuted)
                                .padding(.leading, indent)
                        }
                    }
                    ForEach(group.sessions.prefix(visibleCount(group))) { session in
                        sessionRow(session)
                        if showsSubagents(session) {
                            ForEach(threads.subagents(of: session.id)) { row in
                                subagentRow(row)
                            }
                        }
                    }
                    showMoreRow(group)
                }
            }
            if search.isEmpty {
                Button {
                    addingFolder = true
                } label: {
                    Label("Add Folder…", systemImage: "plus")
                        .foregroundStyle(Color.inkMuted)
                }
            } else if groups.isEmpty, !loading {
                Text("No matching projects or sessions")
                    .foregroundStyle(Color.inkMuted)
            }
        }
    }

    /// Nested rows sit past the disclosure chevron's column, so a group
    /// reads as one indented block under its project.
    private let indent: CGFloat = 22

    /// Conversations per page in an expanded project.
    private static let pageSize = 10

    /// A search shows every match: a result paged out of sight would be a
    /// result withheld.
    private func visibleCount(_ group: ProjectGroup) -> Int {
        search.isEmpty ? shown[group.id] ?? Self.pageSize : group.sessions.count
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
                    .foregroundStyle(Color.inkMuted)
                    .padding(.leading, indent)
            }
            .accessibilityLabel("Show more conversations, \(remaining) hidden")
        }
    }

    private func projectRow(_ group: ProjectGroup) -> some View {
        Button {
            withAnimation(Motion.easeOut(0.25)) {
                toggled[group.id] = !isExpanded(group)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.inkMuted)
                    .rotationEffect(.degrees(isExpanded(group) ? 90 : 0))
                Text(group.project.displayName)
                    .foregroundStyle(Color.ink)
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
        .accessibilityLabel(
            "\(group.project.displayName), \(isExpanded(group) ? "expanded" : "collapsed"), \(group.sessions.count) sessions"
        )
        .swipeActions(edge: .trailing) {
            // Only folders the user pinned by hand: known projects are
            // OpenCode's history, and discovered repos would just be
            // found again.
            if group.project.added == true {
                Button(role: .destructive) { removeFolder(group.project) } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    /// Whether a thread's subagents are listed under it. By default only
    /// where they matter right now: under the thread on screen (or the
    /// thread of the subagent on screen), and under any thread with a
    /// subagent at work.
    private func showsSubagents(_ session: Session) -> Bool {
        guard threads.hasSubagents(session.id) else { return false }
        if let toggled = threadToggled[session.id] { return toggled }
        if case let .session(selected) = selection,
           threads.thread(of: selected.id)?.id == session.id {
            return true
        }
        return threads.subagents(of: session.id).contains { $0.session.busy == true }
    }

    /// A subagent under the thread that started it, one step in per level.
    /// Choosing it opens its own conversation, read only.
    private func subagentRow(_ row: SessionThreads.Row) -> some View {
        NavigationLink(value: Destination.session(row.session)) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(Color.inkFaint)
                Text(row.session.title ?? "Subagent")
                    .font(.subheadline)
                    .foregroundStyle(Color.inkMuted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                ThreadStatusDot(status: activity.status(ofSubagent: row.session))
            }
            .padding(.leading, indent + CGFloat(row.depth) * 14)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Subagent, \(row.session.title ?? "untitled")")
        }
    }

    /// No directory subtitle here: the project row above already says it.
    /// A thread that started subagents carries a count that shows or
    /// hides them.
    private func sessionRow(_ session: Session) -> some View {
        NavigationLink(value: Destination.session(session)) {
            HStack(spacing: 8) {
                Text(session.title ?? "Untitled session")
                    .lineLimit(1)
                Spacer(minLength: 0)
                if threads.hasSubagents(session.id) {
                    let count = threads.subagents(of: session.id).count
                    Button {
                        withAnimation(Motion.easeOut(0.25)) {
                            threadToggled[session.id] = !showsSubagents(session)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("\(count)")
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(showsSubagents(session) ? 90 : 0))
                        }
                        .font(.caption)
                        .foregroundStyle(Color.inkFaint)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(
                        "\(count) \(count == 1 ? "subagent" : "subagents"), \(showsSubagents(session) ? "shown" : "hidden")"
                    )
                }
                ThreadStatusDot(status: activity.status(of: session))
            }
            .padding(.leading, indent)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { delete(session) } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                renaming = session
                newTitle = session.title ?? ""
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(.gray)
        }
    }

    /// Both edits answer with the merged project list, so the phone shows
    /// exactly what the Mac decided, never its own guess.
    private func addFolder(_ path: String) {
        sendFolderEdit(kind: "project.add", path: path)
    }

    private func removeFolder(_ project: Project) {
        sendFolderEdit(kind: "project.remove", path: project.worktree)
    }

    private func sendFolderEdit(kind: String, path: String) {
        var request = Wire.Request(kind: kind)
        request.project = path
        Task {
            for await event in CompanionLink().run(request) {
                switch event.kind {
                case "projects": projects = event.projects ?? []
                case "failed": error = event.text
                default: break
                }
            }
        }
    }

    /// Removed locally first: the list should respond to the swipe, not to
    /// a round trip. A failure puts it back and says why.
    private func delete(_ session: Session) {
        let index = sessions.firstIndex(of: session)
        sessions.removeAll { $0.id == session.id }
        // Its conversation should not stay open beside a list it left.
        if selection == .session(session) { selection = nil }
        var request = Wire.Request(kind: "session.delete")
        request.session = session.id
        request.project = session.directory
        Task {
            for await event in CompanionLink().run(request) where event.kind == "failed" {
                error = event.text
                if let index { sessions.insert(session, at: min(index, sessions.count)) }
            }
        }
    }

    private func rename(_ session: Session, to title: String) {
        renaming = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index].title = trimmed
        }
        var request = Wire.Request(kind: "session.rename")
        request.session = session.id
        request.project = session.directory
        request.title = trimmed
        Task {
            for await event in CompanionLink().run(request) where event.kind == "failed" {
                error = event.text
            }
        }
    }

    /// Sessions alone — what a search re-runs without disturbing the
    /// project list or the presence probe. `quiet` is for the list's own
    /// background refreshes, whose failures are not worth a banner.
    private func loadSessions(quiet: Bool = false) async {
        #if DEBUG
        if Self.harnessData != nil { return }
        #endif
        var request = Wire.Request(kind: "sessions")
        request.search = search.isEmpty ? nil : search
        request.subagents = true
        for await event in CompanionLink().run(request) {
            switch event.kind {
            case "sessions":
                let all = SessionThreads(event.sessions ?? [])
                let fresh = all.threads
                // Asked again every few seconds while a thread works; an
                // unchanged list is not worth a redraw.
                if fresh != sessions { sessions = fresh }
                if all != threads { threads = all }
                activity.observe(fresh)
            case "failed": if !quiet { error = event.text }
            default: break
            }
        }
    }
}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

/// One thing an agent is blocked on, and the project it is blocked in.
struct WaitingAsk: Identifiable, Sendable {
    enum Kind: Sendable {
        case permission(PermissionRequest)
        case question(QuestionRequest)
    }

    let directory: String
    let kind: Kind

    var id: String {
        switch kind {
        case let .permission(request): "permission:\(request.id)"
        case let .question(request): "question:\(request.id)"
        }
    }

    var sessionID: String? {
        switch kind {
        case let .permission(request): request.sessionID
        case let .question(request): request.sessionID
        }
    }

    /// The command or the question, as the line under the title.
    var summary: String {
        switch kind {
        case let .permission(request):
            let patterns = (request.patterns ?? []).joined(separator: "\n")
            return patterns.isEmpty ? (request.permission ?? "Permission") : patterns
        case let .question(request):
            return request.questions.first?.question ?? "The agent has a question."
        }
    }
}
