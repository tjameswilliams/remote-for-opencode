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

    /// The effort level that went with the most recent pick: one of that
    /// model's variants, or nil for the model's own default.
    @Published var effort: String? {
        didSet {
            UserDefaults.standard.set(effort, forKey: Self.effortKey)
        }
    }

    private static let key = "opencodego.model"
    private static let threadsKey = "opencodego.model.threads"
    private static let effortKey = "opencodego.effort"
    private static let threadEffortsKey = "opencodego.effort.threads"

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

    /// The effort each thread's pick carries, by session id: a variant id,
    /// or "" for the model's default. Only meaningful beside a thread pick.
    static func threadEffort(for session: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: threadEffortsKey) as? [String: String])?[session]
    }

    static func setThreadEffort(_ effort: String, for session: String) {
        var efforts = UserDefaults.standard.dictionary(forKey: threadEffortsKey) as? [String: String] ?? [:]
        guard efforts[session] != effort else { return }
        efforts[session] = effort
        UserDefaults.standard.set(efforts, forKey: threadEffortsKey)
    }

    /// How this store reaches a companion. The phone's singleton keeps the
    /// default (the paired Mac); the desktop workspace injects a per-peer
    /// factory, loopback included.
    private let makeLink: () -> CompanionLink

    init(makeLink: @escaping () -> CompanionLink = { CompanionLink() }) {
        self.makeLink = makeLink
        effort = UserDefaults.standard.string(forKey: Self.effortKey)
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
                       reasoning: true, attachment: true,
                       variants: ["low", "medium", "high", "xhigh", "max"]),
            AgentModel(providerID: "google", modelID: "gemini-3.5-flash",
                       name: "Gemini 3.5 Flash", provider: "Google",
                       reasoning: true, attachment: true,
                       variants: ["low", "high"]),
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
///
/// The effort level is part of the pick, not a setting beside it: which
/// levels exist is the model's business (OpenCode calls them variants),
/// so the two are held, remembered, and followed together.
@MainActor
final class ModelChoice: ObservableObject {
    let catalogue: ModelStore
    private var session: String?
    /// Nil while the thread follows the recent pick; otherwise a model id,
    /// or "" for the Mac's default.
    @Published private var pick: String?
    /// The effort held with `pick`: a variant id, or nil for the model's
    /// default. Not consulted while the thread follows the recent pick.
    @Published private var effortPick: String?
    private var relay: Any?

    init(catalogue: ModelStore, session: String?) {
        self.catalogue = catalogue
        self.session = session
        pick = session.flatMap(ModelStore.threadPick(for:))
        effortPick = session.flatMap(Self.storedEffort(for:))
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

    /// The model a turn sent now would run on, as far as the catalogue
    /// can tell: the pick, or the one the Mac names as its default.
    private var effective: AgentModel? {
        selected ?? catalogue.models.first { $0.id == catalogue.defaultID }
    }

    /// The effort levels the menu offers, lowest first. Empty for a model
    /// with none, and against a Mac too old to list them.
    var efforts: [String] { effective?.variants ?? [] }

    /// The effort the next turn is sent with; nil is the model's default.
    /// A level the model doesn't have (the catalogue changed, or the
    /// thread follows a recent pick made on another model) falls back the
    /// same way.
    var effort: String? {
        guard let wanted = pick == nil ? catalogue.effort : effortPick,
              efforts.contains(wanted)
        else { return nil }
        return wanted
    }

    /// Where the chosen effort sits on the model's ladder, from just above
    /// 0 (the lowest level) to 1 (the highest); 0 at the default.
    var effortLevel: Double {
        guard let effort, let index = efforts.firstIndex(of: effort) else { return 0 }
        return Double(index + 1) / Double(efforts.count)
    }

    /// What a prompt's `variant` carries. A model with no levels says
    /// nothing at all; one with levels always says which, the default
    /// included, so the Mac runs what the chip shows.
    var wireVariant: String? {
        efforts.isEmpty ? nil : effort ?? AgentModel.defaultVariant
    }

    /// The user picked in this thread. Also becomes the recent pick, which
    /// is what the next new thread starts on. The effort comes along when
    /// the new model has a level of the same name.
    func select(_ model: AgentModel?) {
        let levels = (model ?? catalogue.models.first { $0.id == catalogue.defaultID })?.variants ?? []
        let carried = effort.flatMap { levels.contains($0) ? $0 : nil }
        hold(model?.id ?? "", effort: carried)
        catalogue.selected = model
        catalogue.effort = carried
    }

    /// The user picked an effort level in this thread; nil is the model's
    /// default. The thread's model and this level become the recent pick
    /// as a pair.
    func select(effort level: String?) {
        let model = selected
        hold(model?.id ?? "", effort: level)
        catalogue.selected = model
        catalogue.effort = level
    }

    /// A turn is being sent: whatever it runs on is this thread's model
    /// from here on.
    func pin() {
        guard pick == nil else { return }
        hold(catalogue.selected?.id ?? "", effort: effort)
    }

    /// A thread started here now has its session id.
    func adopt(session id: String) {
        guard session != id else { return }
        session = id
        if let pick {
            ModelStore.setThreadPick(pick, for: id)
            ModelStore.setThreadEffort(effortPick ?? "", for: id)
        } else {
            pick = ModelStore.threadPick(for: id)
            effortPick = Self.storedEffort(for: id)
        }
    }

    /// The Mac reported the model this thread last ran on, and the effort
    /// level if it named one. Only settles a thread with nothing on
    /// record, such as one driven from the terminal or opened here for the
    /// first time.
    func observe(model id: String?, effort level: String? = nil) {
        guard pick == nil, session != nil, let id else { return }
        hold(id, effort: level)
    }

    private func hold(_ id: String, effort level: String?) {
        pick = id
        effortPick = level
        if let session {
            ModelStore.setThreadPick(id, for: session)
            ModelStore.setThreadEffort(level ?? "", for: session)
        }
    }

    /// A thread's stored effort, with "" (the default) read back as nil.
    private static func storedEffort(for session: String) -> String? {
        ModelStore.threadEffort(for: session).flatMap { $0.isEmpty ? nil : $0 }
    }
}
