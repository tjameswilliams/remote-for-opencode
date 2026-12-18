import Foundation
import Testing

@testable import RemoteKit

/// Subagent sessions arrive in the same list as the threads that started
/// them. Shown as threads they would bury the real ones, so the split and
/// the nesting are pinned down here.
@Suite("Session threads")
struct SessionThreadsTests {
    private let sessions = [
        Session(id: "a", title: "Fix login"),
        Session(id: "b", title: "New landing"),
        Session(id: "a1", title: "Find the handler", parent: "a"),
        Session(id: "a2", title: "Write the test", parent: "a"),
        Session(id: "a1x", title: "Read the router", parent: "a1"),
    ]

    @Test("Subagents leave the thread list")
    func split() {
        let threads = SessionThreads(sessions)
        #expect(threads.threads.map(\.id) == ["a", "b"])
        #expect(threads.hasSubagents("a"))
        #expect(!threads.hasSubagents("b"))
    }

    @Test("A thread's subagents come depth first, each followed by its own")
    func nesting() {
        let rows = SessionThreads(sessions).subagents(of: "a")
        #expect(rows.map(\.id) == ["a1", "a1x", "a2"])
        #expect(rows.map(\.depth) == [1, 2, 1])
    }

    @Test("A subagent leads back to its thread")
    func threadOf() {
        let threads = SessionThreads(sessions)
        #expect(threads.thread(of: "a1x")?.id == "a")
        #expect(threads.thread(of: "b")?.id == "b")
        #expect(threads.thread(of: "nowhere") == nil)
    }

    @Test("A parent loop ends instead of spinning")
    func loop() {
        let threads = SessionThreads([
            Session(id: "x", parent: "y"), Session(id: "y", parent: "x"),
        ])
        #expect(threads.thread(of: "x") == nil)
        #expect(threads.subagents(of: "x").map(\.id) == ["y"])
    }

    @Test("A list from a Mac that sends no parents is all threads")
    func older() throws {
        let json = #"[{"id":"a","title":"Fix login"}]"#
        let decoded = try JSONDecoder().decode([Session].self, from: Data(json.utf8))
        #expect(SessionThreads(decoded).threads.map(\.id) == ["a"])
    }
}
