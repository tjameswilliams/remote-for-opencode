import RemoteKit
import SwiftUI

/// What a conversation needs to know about the window it is in, handed
/// down from the launcher. A conversation cannot work this out itself:
/// inside a split view each column reports its own size class, and the
/// list beside it is the launcher's to hide.
struct WorkspaceLayout {
    /// There is room for panes side by side.
    var wide = false
    /// Folds the session list away, so a pane opening on the other side
    /// takes its width from the list and not from the conversation.
    var hideList: () -> Void = {}
    /// Leaves the conversation: up one level if something was pushed on
    /// top of it, back to the list otherwise.
    var back: () -> Void = {}
}

private struct WorkspaceLayoutKey: EnvironmentKey {
    static let defaultValue = WorkspaceLayout()
}

extension EnvironmentValues {
    var workspaceLayout: WorkspaceLayout {
        get { self[WorkspaceLayoutKey.self] }
        set { self[WorkspaceLayoutKey.self] = newValue }
    }
}

enum SessionInspectorTab: String, CaseIterable, Identifiable {
    case changes, plan
    var id: String { rawValue }

    var label: String {
        switch self {
        case .changes: "Changes"
        case .plan: "Plan"
        }
    }
}

/// The pane beside the conversation, owned by the launcher and driven by
/// whichever conversation is showing.
@MainActor
final class WorkspaceInspector: ObservableObject {
    @Published var open = false
    @Published var tab: SessionInspectorTab = .changes
    /// The showing conversation's turn. Held only while it is on screen:
    /// a turn controller ends its watch when it is released, and this
    /// must not be what keeps it alive.
    @Published private(set) var turn: TurnController?

    func attach(turn: TurnController) {
        self.turn = turn
    }

    func detach(_ turn: TurnController) {
        guard self.turn === turn else { return }
        self.turn = nil
        open = false
    }
}

/// The pane beside a conversation on a wide window: what the agent
/// changed and what it plans to do, standing open next to the thread.
///
/// Nothing in here navigates. A navigation stack inside an inspector is
/// not a boundary: its pushes land on the conversation's stack and cover
/// the thread, and its toolbar items turn up in the conversation's bar.
/// So the diff opens in place, and the file browser stays a sheet.
///
/// No Approvals tab, unlike the Mac's inspector: on this width the ask
/// already sits in the conversation, above the prompt bar.
struct SessionInspector: View {
    @ObservedObject var turn: TurnController
    @Binding var tab: SessionInspectorTab

    var body: some View {
        VStack(spacing: 0) {
            Picker("Pane", selection: $tab) {
                ForEach(SessionInspectorTab.allCases) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            switch tab {
            case .changes:
                InspectorChanges(project: turn.project, running: turn.running)
            case .plan:
                plan
            }
        }
        .background(Color.canvas)
    }

    @ViewBuilder
    private var plan: some View {
        if turn.todos.isEmpty {
            ContentUnavailableView(
                "No plan yet",
                systemImage: "checklist",
                description: Text("The agent's todo list appears here while it works.")
            )
        } else {
            ScrollView {
                TodoList(todos: turn.todos)
                    .padding(12)
            }
        }
    }
}

/// The Changes sheet's two lenses, in a pane: the files that changed,
/// then the one being read, without leaving the pane. Two columns need
/// more width than a pane has, so the diff here is unified and wrapped,
/// with a button that opens it across the whole screen side by side.
private struct InspectorChanges: View {
    let project: String
    /// A turn finishing is when the working tree last moved.
    let running: Bool

    @State private var changes: WorkingChanges?
    @State private var mode = "git"
    @State private var loading = true
    @State private var error: String?
    @State private var selected: String?
    @State private var sideBySide: FileDiff?
    @State private var railed = false

    private var current: FileDiff? {
        changes?.files.first { $0.file == selected }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let diff = current {
                reading(diff)
            } else {
                listing
            }
        }
        .onChange(of: mode) { Task { await load() } }
        .onChange(of: running) { if !running { Task { await load() } } }
        .task { await load() }
        .fullScreenCover(isPresented: Binding(
            get: { sideBySide != nil },
            set: { if !$0 { sideBySide = nil } }
        )) {
            if let diff = sideBySide { NavigationStack {
                SplitDiff(diff: diff)
                    .navigationTitle(name(diff))
                    .navigationBarTitleDisplayMode(.inline)
                    .modifier(RailReader(railed: $railed))
                    .toolbar {
                        // At the foot of the side rail where there is
                        // one, within reach of the thumb that opened it.
                        ToolbarItem(placement: railed ? .bottomBar : .topBarTrailing) {
                            Button { sideBySide = nil } label: {
                                Label("Done", systemImage: "checkmark")
                            }
                        }
                    }
            } }
        }
    }

    private func name(_ diff: FileDiff) -> String {
        diff.file.split(separator: "/").last.map(String.init) ?? diff.file
    }

    // MARK: - The file list

    @ViewBuilder
    private var listing: some View {
        HStack(spacing: 8) {
            Picker("Compare", selection: $mode) {
                Text("Working tree").tag("git")
                Text("vs. branch").tag("branch")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            Spacer()
            if let changes {
                Text("+\(changes.additions)").foregroundStyle(Color.positive)
                Text("−\(changes.deletions)").foregroundStyle(Color.negative)
            }
            Button { Task { await load() } } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Refresh changes")
        }
        .font(.caption.monospacedDigit())
        .tint(.primary)
        .padding(.leading, 4)
        .padding(.trailing, 2)

        if let changes, !changes.files.isEmpty {
            List(changes.files, id: \.file) { diff in
                Button { selected = diff.file } label: {
                    FileRow(diff: diff)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
        } else if loading {
            ProgressView("Reading the working tree…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "Nothing changed",
                systemImage: "checkmark.circle",
                description: Text(error ?? "The working tree is clean.")
            )
        }
    }

    // MARK: - One file

    @ViewBuilder
    private func reading(_ diff: FileDiff) -> some View {
        HStack(spacing: 4) {
            Button { selected = nil } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("All changes")
            Text(name(diff))
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button { sideBySide = diff } label: {
                Image(systemName: "rectangle.split.2x1")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Open side by side")
        }
        .tint(.primary)
        .padding(.horizontal, 2)

        SplitDiff(diff: diff, forceUnified: true)
    }

    private func load() async {
        #if DEBUG
        if let mock = ChangesView.harnessChanges {
            changes = mock
            loading = false
            return
        }
        #endif
        loading = true
        defer { loading = false }
        error = nil
        var request = Wire.Request(kind: "changes")
        request.project = project
        request.mode = mode
        for await event in CompanionLink().run(request) {
            switch event.kind {
            case "changes": changes = event.changes
            case "failed": error = event.text
            default: break
            }
        }
    }
}

/// Reports whether the system has stood the bars up along a side edge.
/// The environment value only exists from iOS 27.1; before that, bars are
/// always horizontal.
struct RailReader: ViewModifier {
    @Binding var railed: Bool

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(Reader(railed: $railed))
        } else {
            content
        }
    }

    @available(iOS 27.1, *)
    private struct Reader: ViewModifier {
        @Binding var railed: Bool
        @Environment(\.toolbarVerticalEdge) private var edge

        func body(content: Content) -> some View {
            content.onChange(of: edge, initial: true) { railed = edge != nil }
        }
    }
}
