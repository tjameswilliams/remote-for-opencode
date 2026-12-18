import RemoteKit
import SwiftUI

/// What a thread's row says before it is opened.
enum ThreadStatus {
    /// The agent is working in it right now.
    case working
    /// The agent finished, and the answer has not been looked at.
    case unread
}

/// Which threads have something new, and which are working: the dots in
/// the thread list.
///
/// "New" is this device's own judgement. The Mac says when each thread
/// last changed; this remembers how much of that the user has had on
/// screen. Every mark it keeps is one of the Mac's own timestamps, never
/// this device's clock, so two clocks that disagree cannot invent an
/// unread thread or hide one.
@MainActor
final class ThreadActivity: ObservableObject {
    static let shared = ThreadActivity()

    /// The latest activity the user has seen, by session id.
    @Published private var seen: [String: Date]
    /// Threads on screen right now. Never unread: whatever lands in them
    /// is being read as it arrives.
    @Published private var open: Set<String> = []
    /// Threads this device is itself streaming a turn of, known here
    /// before the Mac's next list says so.
    @Published private var running: Set<String> = []
    /// Bumped when a list's copy of a thread has gone out of date (a turn
    /// finished, a thread was left). Lists reload when it moves.
    @Published private(set) var stale = 0

    /// Threads the user just left while they were at rest, with a local
    /// deadline. The list's copy of such a thread may predate its last
    /// answer; the next list to arrive inside the window carries the
    /// timestamp that answer left, and that is the one to mark as seen.
    private var settling: [String: Date] = [:]
    /// What the last list said about each thread.
    private var latest: [String: Date] = [:]
    /// Threads with no mark of their own count as read up to here: the
    /// newest activity in the first list this device ever saw. Without it
    /// every thread that predates the dots would arrive unread.
    private var baseline: Date?

    private static let seenKey = "opencodego.threads.seen"
    private static let baselineKey = "opencodego.threads.baseline"
    private static let settleWindow: TimeInterval = 20
    private static let capacity = 2000

    init() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.seenKey) as? [String: Double] ?? [:]
        seen = stored.mapValues { Date(timeIntervalSince1970: $0) }
        if let stamp = UserDefaults.standard.object(forKey: Self.baselineKey) as? Double {
            baseline = Date(timeIntervalSince1970: stamp)
        }
    }

    func status(of session: Session) -> ThreadStatus? {
        if session.busy == true || running.contains(session.id) { return .working }
        guard !open.contains(session.id), let activity = session.lastActivity,
              let mark = seen[session.id] ?? baseline
        else { return nil }
        return activity > mark ? .unread : nil
    }

    /// A subagent's row: working or nothing. What it finished with is
    /// reported in its thread, so it never holds an unread dot of its own.
    func status(ofSubagent session: Session) -> ThreadStatus? {
        session.busy == true ? .working : nil
    }

    /// This device is streaming a turn somewhere. A turn can start
    /// subagents at any moment, so a list showing them keeps asking while
    /// this holds, whatever its own copy says about who is busy.
    var streaming: Bool { !running.isEmpty }

    /// The loudest status among a folded project's threads.
    func status(of sessions: [Session]) -> ThreadStatus? {
        var unread = false
        for session in sessions {
            switch status(of: session) {
            case .working: return .working
            case .unread: unread = true
            case nil: break
            }
        }
        return unread ? .unread : nil
    }

    /// A list arrived from the Mac.
    func observe(_ sessions: [Session]) {
        let now = Date()
        settling = settling.filter { $0.value > now }
        var marks = seen
        for session in sessions {
            guard let activity = session.lastActivity else { continue }
            latest[session.id] = activity
            if open.contains(session.id) || settling[session.id] != nil {
                marks[session.id] = max(activity, marks[session.id] ?? .distantPast)
            }
        }
        if baseline == nil, let newest = sessions.compactMap(\.lastActivity).max() {
            baseline = newest
            UserDefaults.standard.set(newest.timeIntervalSince1970, forKey: Self.baselineKey)
        }
        commit(marks)
    }

    /// A thread came on screen.
    func enter(_ id: String?) {
        guard let id else { return }
        open.insert(id)
        guard let activity = latest[id] else { return }
        var marks = seen
        marks[id] = max(activity, marks[id] ?? .distantPast)
        commit(marks)
    }

    /// A thread left the screen. One that is still working has an answer
    /// on the way that nobody will have seen, so only a thread at rest is
    /// settled as read.
    func leave(_ id: String?, running stillRunning: Bool) {
        guard let id else { return }
        open.remove(id)
        running.remove(id)
        if !stillRunning { settling[id] = Date().addingTimeInterval(Self.settleWindow) }
        stale += 1
    }

    /// A turn started or stopped in a thread that is on screen.
    func turn(_ id: String?, running isRunning: Bool) {
        guard let id else { return }
        if isRunning {
            running.insert(id)
        } else {
            running.remove(id)
            // The list's copy predates the answer that just landed.
            stale += 1
        }
    }

    /// Publishes and saves only a real change: lists poll while a thread
    /// works, and most of what they bring back is what was already known.
    private func commit(_ marks: [String: Date]) {
        guard marks != seen else { return }
        var marks = marks
        if marks.count > Self.capacity {
            // Forget the oldest, and move the baseline past them so they
            // stay read without a mark of their own.
            let dropped = marks.sorted { $0.value < $1.value }.prefix(marks.count - Self.capacity)
            for (id, _) in dropped { marks[id] = nil }
            if let newest = dropped.last?.value, newest > baseline ?? .distantPast {
                baseline = newest
                UserDefaults.standard.set(newest.timeIntervalSince1970, forKey: Self.baselineKey)
            }
        }
        seen = marks
        UserDefaults.standard.set(marks.mapValues(\.timeIntervalSince1970), forKey: Self.seenKey)
    }
}

/// The dot at the end of a thread's row: pulsing while the agent works,
/// steady when an answer is waiting to be read.
struct ThreadStatusDot: View {
    let status: ThreadStatus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        switch status {
        case .working:
            Circle()
                .fill(Color.clay)
                .frame(width: 8, height: 8)
                // A dot that breathes; with Reduce Motion on, a ring says
                // "in progress" without moving.
                .opacity(reduceMotion ? 1 : (pulsing ? 0.3 : 1))
                .scaleEffect(reduceMotion ? 1 : (pulsing ? 0.75 : 1))
                .overlay {
                    if reduceMotion {
                        Circle().stroke(Color.clay.opacity(0.4), lineWidth: 2).frame(width: 13, height: 13)
                    }
                }
                .frame(width: 14, height: 14)
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                        pulsing = true
                    }
                }
                .accessibilityLabel("Working")
        case .unread:
            Circle()
                .fill(Color.blue)
                .frame(width: 8, height: 8)
                .frame(width: 14, height: 14)
                .accessibilityLabel("Unread")
        case nil:
            EmptyView()
        }
    }
}
