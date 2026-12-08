import Combine
import RemoteKit
import SwiftUI

/// The catalogue of models, and the most recent pick made anywhere.
///
/// The recent pick is remembered across launches and is where a new thread
/// starts: picking a model is the kind of decision people make once and
/// then forget about. A thread that has run keeps its own (`ModelChoice`),
/// so picking something faster for one question elsewhere does not change
/// what an older thread continues on.
@MainActor
final class ModelStore: ObservableObject {
    static let shared = ModelStore()

    @Published private(set) var models: [AgentModel] = []
    /// What the Mac would use if we said nothing — shown as "Default" until
    /// the catalogue names it.
    @Published private(set) var defaultID: String?
    @Published private(set) var loading = false
    /// Why the catalogue is empty, when it is. Shown in the menu rather
    /// than swallowed — an older Mac companion answers "Unknown request."
    /// here, and a silent empty menu makes that look like a phone bug.
    @Published private(set) var error: String?
    /// The most recent pick, in any thread. Nil is "the Mac's default".
    @Published var selected: AgentModel? {
        didSet {
            UserDefaults.standard.set(selected?.id, forKey: Self.key)
        }
    }

    private static let key = "opencodego.model"
    private static let threadsKey = "opencodego.model.threads"

    /// Each thread's own pick, by session id: a model id, or "" for a
    /// thread deliberately left on the Mac's default.
    static func threadPick(for session: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: threadsKey) as? [String: String])?[session]
    }

    static func setThreadPick(_ pick: String, for session: String) {
        var picks = UserDefaults.standard.dictionary(forKey: threadsKey) as? [String: String] ?? [:]
        guard picks[session] != pick else { return }
        picks[session] = pick
        UserDefaults.standard.set(picks, forKey: threadsKey)
    }

    /// How this store reaches a companion. The phone's singleton keeps the
    /// default (the paired Mac); the desktop workspace injects a per-peer
    /// factory, loopback included.
    private let makeLink: () -> CompanionLink

    init(makeLink: @escaping () -> CompanionLink = { CompanionLink() }) {
        self.makeLink = makeLink
    }

    /// What the composer's chip says.
    var label: String {
        if let selected { return selected.name }
        if let fallback = models.first(where: { $0.id == defaultID }) { return fallback.name }
        return "Default model"
    }

    #if DEBUG
    /// Populates a plausible catalogue for tools/uiharness, which has no
    /// Mac to ask. Debug-only so it can't be reached from a shipped build.
    func mockForHarness() {
        models = [
            AgentModel(providerID: "anthropic", modelID: "claude-opus-5",
                       name: "Claude Opus 5", provider: "Anthropic",
                       reasoning: true, attachment: true),
            AgentModel(providerID: "google", modelID: "gemini-3.5-flash",
                       name: "Gemini 3.5 Flash", provider: "Google",
                       reasoning: true, attachment: true),
            AgentModel(providerID: "lmstudio", modelID: "qwen3-coder-30b",
                       name: "Qwen3 Coder 30B", provider: "LMStudio"),
        ]
        defaultID = "google/gemini-3.5-flash"
    }
    #endif

    /// Fetches the catalogue once per app run (models change when the user
    /// edits OpenCode's config, which is not a phone-session event).
    func loadIfNeeded() async {
        guard models.isEmpty, !loading else { return }
        await load()
    }

    /// Unconditional refetch — what the menu's Reload does after a failure.
    func load() async {
        loading = true
        error = nil
        defer { loading = false }
        for await event in makeLink().run(Wire.Request(kind: "models")) {
            if event.kind == "failed" { error = event.text }
            guard event.kind == "models" else { continue }
            models = event.models ?? []
            defaultID = event.defaultModel
            if models.isEmpty, error == nil {
                error = "No tool-capable models are configured in OpenCode."
            }
            // Restore the remembered pick now that names exist to match it
            // against; a model that has since been removed from the config
            // silently falls back rather than failing a prompt later.
            if selected == nil, let remembered = UserDefaults.standard.string(forKey: Self.key) {
                selected = models.first { $0.id == remembered }
            }
        }
    }
}

/// One thread's model: what its picker shows and what its next turn runs
/// on.
///
/// A new thread starts on the most recent pick made anywhere and follows
/// it until it has a reason to hold its own: a pick made in the thread, a
/// turn sent from it, or (for a thread opened with no pick on record) the
/// model the Mac says it last ran on. From then on it stays put, whatever
/// is picked elsewhere.
@MainActor
final class ModelChoice: ObservableObject {
    let catalogue: ModelStore
    private var session: String?
    /// Nil while the thread follows the recent pick; otherwise a model id,
    /// or "" for the Mac's default.
    @Published private var pick: String?
    private var relay: Any?

    init(catalogue: ModelStore, session: String?) {
        self.catalogue = catalogue
        self.session = session
        pick = session.flatMap(ModelStore.threadPick(for:))
        // The catalogue's changes are this object's changes: the names to
        // match a pick against arrive after the thread is on screen.
        relay = catalogue.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// The model the next turn is sent with; nil lets the Mac choose. A
    /// pick whose model has since left the config falls back the same way
    /// rather than failing a prompt later.
    var selected: AgentModel? {
        guard let pick else { return catalogue.selected }
        return catalogue.models.first { $0.id == pick }
    }

    /// What the composer's chip says.
    var label: String {
        if let selected { return selected.name }
        if let fallback = catalogue.models.first(where: { $0.id == catalogue.defaultID }) {
            return fallback.name
        }
        return "Default model"
    }

    /// The user picked in this thread. Also becomes the recent pick, which
    /// is what the next new thread starts on.
    func select(_ model: AgentModel?) {
        hold(model?.id ?? "")
        catalogue.selected = model
    }

    /// A turn is being sent: whatever it runs on is this thread's model
    /// from here on.
    func pin() {
        guard pick == nil else { return }
        hold(catalogue.selected?.id ?? "")
    }

    /// A thread started here now has its session id.
    func adopt(session id: String) {
        guard session != id else { return }
        session = id
        if let pick {
            ModelStore.setThreadPick(pick, for: id)
        } else {
            pick = ModelStore.threadPick(for: id)
        }
    }

    /// The Mac reported the model this thread last ran on. Only settles a
    /// thread with nothing on record, such as one driven from the terminal
    /// or opened here for the first time.
    func observe(model id: String?) {
        guard pick == nil, session != nil, let id else { return }
        hold(id)
    }

    private func hold(_ id: String) {
        pick = id
        if let session { ModelStore.setThreadPick(id, for: session) }
    }
}
