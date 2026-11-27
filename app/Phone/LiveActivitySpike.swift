#if LIVE_ACTIVITY_SPIKE
import ActivityKit
import RemoteKit
import SwiftUI
import UserNotifications

// A spike, not a feature: it exists to answer one question on a real
// phone. When the Mac publishes "needs you" or "finished" and this app is
// suspended, how often does iOS wake it in time to update a Live Activity?
//
// Compiled only into the PhoneSpike target. The Phone target that ships
// defines no LIVE_ACTIVITY_SPIKE and sees none of this.

/// A timestamped trail of what happened, kept in the app's Documents so it
/// survives being suspended, killed and relaunched over a day of testing.
enum SpikeLog {
    private static let url = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("live-activity-spike.log")
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    static func write(_ line: String) {
        let data = Data("\(stamp.string(from: Date()))  \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    static func read() -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    static func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// The one activity, and the three things that can happen to it.
@MainActor
enum AgentActivity {
    typealias State = AgentActivityAttributes.ContentState

    private static var current: Activity<AgentActivityAttributes>? {
        Activity<AgentActivityAttributes>.activities.first
    }

    static var running: Bool { current != nil }

    /// Only possible while the app is in front: iOS does not let a
    /// suspended app start an activity.
    static func start() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            SpikeLog.write("start refused: Live Activities are off in Settings")
            return
        }
        guard current == nil else { return }
        do {
            _ = try Activity.request(
                attributes: AgentActivityAttributes(title: "Agents on your Mac"),
                content: content(State(phase: .working, waiting: 0, since: Date())),
                pushType: nil
            )
            SpikeLog.write("activity started")
        } catch {
            SpikeLog.write("start failed: \(error.localizedDescription)")
        }
    }

    /// What a wake does with the kind of record the Mac published.
    static func apply(kind: String) async {
        guard let activity = current else {
            SpikeLog.write("no activity to update (kind=\(kind))")
            return
        }
        var state = activity.content.state
        switch kind {
        case "permission", "question":
            state.waiting = state.phase == .needsYou ? state.waiting + 1 : 1
            if state.phase != .needsYou { state.since = Date() }
            state.phase = .needsYou
        case "done", "failed":
            state.phase = .finished
            state.waiting = 0
            state.since = Date()
        case "working":
            state = State(phase: .working, waiting: 0, since: Date())
        default:
            SpikeLog.write("ignored kind=\(kind)")
            return
        }
        await activity.update(content(state))
        SpikeLog.write("activity updated: \(state.phase.rawValue) waiting=\(state.waiting)")
    }

    static func end() async {
        guard let activity = current else { return }
        await activity.end(activity.content, dismissalPolicy: .immediate)
        SpikeLog.write("activity ended")
    }

    /// Marked stale after an hour without news, so a wake that never came
    /// shows on the Lock Screen as old instead of as current.
    private static func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(3600))
    }
}

/// The spike's control panel and its results.
struct SpikeView: View {
    @State private var log = SpikeLog.read()
    @State private var running = AgentActivity.running
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button(running ? "End Activity" : "Start Activity") {
                        Task {
                            if running { await AgentActivity.end() } else { AgentActivity.start() }
                            refresh()
                        }
                    }
                    Button("Mark Working") { simulate("working") }
                    Button("Simulate Needs You") { simulate("permission") }
                    Button("Simulate Finished") { simulate("done") }
                } footer: {
                    Text("Start the activity, lock the phone, and let the Mac do real work. Each background wake is logged below with the app's state at the time.")
                }
                Section("Log") {
                    Text(log.isEmpty ? "Nothing yet." : log)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Live Activity Spike")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        SpikeLog.clear()
                        refresh()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: log)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable { refresh() }
            .onAppear { refresh() }
            // A paired phone has been asked already. This is for the
            // simulator, which never gets as far as pairing and refuses a
            // test push to an app that has not been allowed any.
            .task {
                _ = try? await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound, .badge])
            }
        }
    }

    private func simulate(_ kind: String) {
        Task {
            await AgentActivity.apply(kind: kind)
            refresh()
        }
    }

    private func refresh() {
        log = SpikeLog.read()
        running = AgentActivity.running
    }
}

extension PushManager {
    /// The measurement itself. A push that carries the content-available
    /// flag asks iOS to run this, in the background if need be; whether
    /// and how soon it does is what the spike is here to find out.
    ///
    /// Spelled with the completion handler and an explicit Objective-C
    /// name: written as an async method in this extension, Swift did not
    /// expose it to UIKit at all and no wake was ever delivered.
    @objc(application:didReceiveRemoteNotification:fetchCompletionHandler:)
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let name = switch application.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
        SpikeLog.write("wake: app \(name)")
        // `simctl push` cannot forge a CloudKit notification, so the
        // simulator names the kind outright.
        let named = userInfo["spikeKind"] as? String
        Task { @MainActor in
            // Peek, never resolve: resolving deletes the record, and the
            // tap on this same notification still needs to find it.
            var kind = named
            if kind == nil { kind = await Attention.peek(userInfo: userInfo)?.kind }
            guard let kind else {
                SpikeLog.write("wake: could not read the record")
                completionHandler(.noData)
                return
            }
            SpikeLog.write("wake: kind=\(kind)")
            await AgentActivity.apply(kind: kind)
            completionHandler(.newData)
        }
    }
}
#endif
