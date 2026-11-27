import Foundation

/// Unsent drafts, kept per conversation and outside any view.
///
/// A draft held in a view's own state lasts exactly as long as that view
/// does: backing out of a conversation discards it, and so would any
/// layout that rebuilds the screen (a wider window that swaps the
/// navigation container, a second window). Held here, the text and the
/// staged files are still there when the conversation comes back.
///
/// Memory only. A draft does not survive the app being killed.
@MainActor
final class DraftStore {
    static let shared = DraftStore()

    private var texts: [String: String] = [:]
    private var staged: [String: PromptAttachments] = [:]

    /// A conversation that has no id yet shares one draft per project:
    /// "the new conversation I was about to start here".
    static func key(project: String, session: String?) -> String {
        project + "\n" + (session ?? "new")
    }

    func text(for key: String) -> String { texts[key] ?? "" }

    func set(_ text: String, for key: String) {
        texts[key] = text.isEmpty ? nil : text
    }

    /// The same object every time, so files staged before the view went
    /// away are the files it finds when it returns.
    func attachments(for key: String) -> PromptAttachments {
        if let existing = staged[key] { return existing }
        let fresh = PromptAttachments()
        staged[key] = fresh
        return fresh
    }

    /// Called when the conversation comes back on screen, in case its
    /// tray was let go while it was away.
    func keep(_ attachments: PromptAttachments, for key: String) {
        staged[key] = attachments
    }

    /// Called when the conversation leaves the screen: an empty tray is
    /// not worth keeping an object alive for.
    func settle(_ key: String) {
        if staged[key]?.isEmpty == true { staged[key] = nil }
    }
}
