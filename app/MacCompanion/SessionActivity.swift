import Foundation
import RemoteKit

/// Which sessions the agent is working in right now, and when each one
/// last finished: what lets a client's thread list show a working dot and
/// an unread dot without opening anything.
///
/// OpenCode has no cheap "what is busy" question to ask across every
/// project, so this is learned from the event feed the companion already
/// reads. On 2.x that feed is one stream for every location, and a
/// standing subscription here sees every session, a turn started in the
/// TUI included. On 1.x the feed is per project, so only the sessions
/// something is reading are known: a turn started through the companion
/// (followed to its end by LiveTurns, whoever is connected) and a thread a
/// client has open.
///
/// Memory only. A companion that restarts mid-turn learns the session is
/// busy again from its next event.
@MainActor
final class SessionActivity {
    static let shared = SessionActivity()

    private var busy: Set<String> = []
    private var finished: [String: Date] = [:]
    /// The standing subscription to 2.x's one feed.
    private var follower: Task<Void, Never>?

    /// One event from an OpenCode feed, in 1.x's vocabulary (2.x's is
    /// translated before it gets here).
    func note(_ type: String, properties: [String: Any], session: String?) {
        guard let session else { return }
        switch type {
        case "message.part.updated", "message.part.delta":
            busy.insert(session)
        case "session.status":
            // 1.x says it outright; an idle status is followed by
            // `session.idle`, which is where the finish is stamped.
            let status = (properties["status"] as? [String: Any])?["type"] as? String
            if let status, status != "idle" { busy.insert(session) }
        case "session.idle":
            busy.remove(session)
            finished[session] = Date()
        default:
            break
        }
    }

    /// The last reader of this session's events has gone. With the 2.x
    /// feed followed, nothing is lost; without it, a session nobody reads
    /// can no longer be vouched for, and a working dot that outlived the
    /// work would be worse than none.
    func unobserved(_ session: String) {
        guard follower == nil, !LiveTurns.shared.isRunning(session: session) else { return }
        busy.remove(session)
    }

    /// Start reading 2.x's feed, if nothing is. Called whenever a client
    /// asks for the list, so the subscription exists exactly as long as
    /// someone has a list to keep honest, and comes back by itself after
    /// OpenCode restarts.
    func follow(_ adapter: OpenCodeAdapter) {
        guard adapter.api == .v2, follower == nil else { return }
        follower = Task { @MainActor [weak self] in
            let events = await adapter.events(directory: "")
            do {
                for try await event in events {
                    let properties = event["properties"] as? [String: Any] ?? [:]
                    let session = properties["sessionID"] as? String
                        ?? (properties["part"] as? [String: Any])?["sessionID"] as? String
                    self?.note(event["type"] as? String ?? "", properties: properties, session: session)
                }
            } catch {}
            // The feed ended, so OpenCode went away and took its turns
            // with it. Whatever survives says so in its next event.
            self?.busy.removeAll()
            self?.follower = nil
        }
    }

    /// The list a client is about to receive, with what is known here.
    func stamp(_ sessions: [Session]) -> [Session] {
        sessions.map { session in
            var session = session
            // A turn started through the companion counts from the
            // moment it is asked for, before its first event.
            session.busy = busy.contains(session.id)
                || LiveTurns.shared.isRunning(session: session.id)
            session.finished = finished[session.id]
            return session
        }
    }
}
