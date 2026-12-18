import Foundation

/// A session list split into threads and the subagents under them.
///
/// The Mac sends subagent sessions in the same list as the threads, each
/// naming its `parent` (see `Wire.Request.subagents`). A thread list shows
/// them as rows indented under the thread that started them, a subagent's
/// own subagents one step further in.
public struct SessionThreads: Equatable, Sendable {
    /// One subagent row: the session, and how far under its thread it
    /// sits (1 for a thread's own subagent).
    public struct Row: Equatable, Identifiable, Sendable {
        public var session: Session
        public var depth: Int
        public var id: String { session.id }
    }

    /// The threads themselves, in the order they arrived.
    public private(set) var threads: [Session] = []
    /// Subagents by the session that started them, in the order they arrived.
    private var children: [String: [Session]] = [:]

    public init(_ sessions: [Session] = []) {
        for session in sessions {
            if let parent = session.parent {
                children[parent, default: []].append(session)
            } else {
                threads.append(session)
            }
        }
    }

    public func hasSubagents(_ id: String) -> Bool {
        children[id]?.isEmpty == false
    }

    /// Everything a session started, depth first: each subagent followed
    /// by its own.
    public func subagents(of id: String) -> [Row] {
        var rows: [Row] = []
        var visited: Set<String> = [id]
        func walk(_ parent: String, depth: Int) {
            for child in children[parent] ?? [] where visited.insert(child.id).inserted {
                rows.append(Row(session: child, depth: depth))
                walk(child.id, depth: depth + 1)
            }
        }
        walk(id, depth: 1)
        return rows
    }

    /// A subagent anywhere in the list, by id.
    public func subagent(_ id: String) -> Session? {
        for list in children.values {
            if let match = list.first(where: { $0.id == id }) { return match }
        }
        return nil
    }

    /// The thread a session belongs to: itself for a thread, the top of
    /// its parent chain for a subagent. Nil when the chain leaves the list.
    public func thread(of id: String) -> Session? {
        var current = id
        var visited: Set<String> = []
        while visited.insert(current).inserted {
            if let thread = threads.first(where: { $0.id == current }) { return thread }
            guard let parent = subagent(current)?.parent else { return nil }
            current = parent
        }
        return nil
    }
}
