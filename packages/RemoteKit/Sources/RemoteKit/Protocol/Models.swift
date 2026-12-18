import Foundation

/// The phone-facing shapes of mobile protocol v1. These deliberately do NOT
/// mirror OpenCode's API models — the Mac adapter maps whatever the
/// installed OpenCode version returns into these, and the phone is coupled
/// only to this file. Fields are optional wherever a future Mac might
/// reasonably omit them; the phone must render around absence, not crash.
/// See docs/protocol-v1.md for the verified OpenCode calls behind each.

/// What this Mac's OpenCode installation can do — sent on `ready`, so the
/// phone can enable or hide features before asking for anything.
public struct Capabilities: Codable, Equatable, Sendable {
    public var opencodeVersion: String?
    public var permissions: Bool?
    public var questions: Bool?
    public var diffs: Bool?
    /// This Mac understands the schedule.* request kinds.
    public var schedules: Bool?
    /// This Mac understands the mcp.* request kinds: the global MCP server
    /// list, edits to it, and per-server defaults.
    public var mcpManagement: Bool?

    public init(
        opencodeVersion: String? = nil, permissions: Bool? = nil,
        questions: Bool? = nil, diffs: Bool? = nil, schedules: Bool? = nil,
        mcpManagement: Bool? = nil
    ) {
        self.opencodeVersion = opencodeVersion
        self.permissions = permissions
        self.questions = questions
        self.diffs = diffs
        self.schedules = schedules
        self.mcpManagement = mcpManagement
    }
}

/// A place the agent can work: a project OpenCode has opened before, or a
/// git repo the Mac companion discovered that OpenCode hasn't seen yet
/// (`known == false`) — the launcher offers both.
public struct Project: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Absolute path on the Mac. Displayed by its last component; the full
    /// path is detail, not identity, on a phone screen.
    public var worktree: String
    public var name: String?
    public var updated: Date?
    /// False for discovered-but-never-opened repos.
    public var known: Bool?
    /// True for folders the user pinned by hand ("Add Folder"), which are
    /// the only projects a client may offer to remove: known projects are
    /// OpenCode's history and discovered repos would reappear on the next
    /// disk walk.
    public var added: Bool?
    /// True for the Mac's chat folder: a scratch directory the companion
    /// owns, where conversations that belong to no project live. OpenCode
    /// has no notion of a session without a directory, so this is how the
    /// clients offer "just chat" the way a terminal in a non-repo folder
    /// would. Clients pin it first and never offer to remove it.
    public var scratch: Bool?

    public init(
        id: String, worktree: String, name: String? = nil,
        updated: Date? = nil, known: Bool? = nil, added: Bool? = nil,
        scratch: Bool? = nil
    ) {
        self.id = id
        self.worktree = worktree
        self.name = name
        self.updated = updated
        self.known = known
        self.added = added
        self.scratch = scratch
    }

    public var displayName: String {
        name ?? worktree.split(separator: "/").last.map(String.init) ?? worktree
    }
}

/// One OpenCode session — a thread the user can continue from the phone.
public struct Session: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String?
    /// The project worktree it belongs to.
    public var directory: String?
    public var updated: Date?
    /// The agent is working in this session right now, as far as the Mac
    /// has seen. Absent from an older companion, and for a turn the Mac
    /// has had no way to notice; a client reads absence as "not known to
    /// be working", never as proof of rest.
    public var busy: Bool?
    /// When the Mac last saw a turn of this session end, on the Mac's
    /// clock. Kept only for the companion's current run. A client compares
    /// it (and `updated`) with what it last showed the user to decide
    /// whether the thread has an answer nobody has read.
    public var finished: Date?
    /// The session that started this one as a subagent. Only sent to a
    /// client that asked for subagents with its list (`Request.subagents`);
    /// such a session is a row under its parent's thread, never a thread
    /// of its own.
    public var parent: String?

    public init(
        id: String, title: String? = nil, directory: String? = nil, updated: Date? = nil,
        busy: Bool? = nil, finished: Date? = nil, parent: String? = nil
    ) {
        self.id = id
        self.title = title
        self.directory = directory
        self.updated = updated
        self.busy = busy
        self.finished = finished
        self.parent = parent
    }

    /// The latest moment anything is known to have happened here: what a
    /// client holds against its own "last looked" mark.
    public var lastActivity: Date? {
        switch (updated, finished) {
        case let (updated?, finished?): max(updated, finished)
        case let (updated?, nil): updated
        case let (nil, finished): finished
        }
    }
}

/// The agent wants to do something and is blocked until someone answers.
/// This is the object the approval sheet renders — everything the user
/// needs to decide is here, because fetching more mid-decision is exactly
/// the round trip a phone can't afford.
public struct PermissionRequest: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var sessionID: String?
    /// What class of thing: "bash", "edit", …
    public var permission: String?
    /// The concrete ask, e.g. the exact command.
    public var patterns: [String]?
    /// What an "always" reply would whitelist — shown so "always allow"
    /// is an informed choice, not a mystery toggle.
    public var always: [String]?
    /// "low" | "medium" | "high". Drives how loud the card is.
    ///
    /// Anthropic reports users approve 93% of permission prompts, and a
    /// card that looks identical every time is optimising for exactly that
    /// habituation — varying presentation by risk is the empirically
    /// supported answer.
    public var risk: String?
    /// Wider grants the Mac worked out for this ask (the whole project,
    /// every `git` command), narrowest first. Absent from an older
    /// companion, in which case the card offers only OpenCode's own
    /// "always".
    public var scopes: [PermissionScope]?

    public init(
        id: String, sessionID: String? = nil, permission: String? = nil,
        patterns: [String]? = nil, always: [String]? = nil, risk: String? = nil,
        scopes: [PermissionScope]? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.permission = permission
        self.patterns = patterns
        self.always = always
        self.risk = risk
        self.scopes = scopes
    }

    public enum Risk: String {
        /// Reversible and inside the project — git makes the cost of a
        /// wrong edit small.
        case low
        case medium
        /// Destructive, privileged, networked, or outside the workspace.
        case high
    }

    public var riskLevel: Risk { Risk(rawValue: risk ?? "") ?? .medium }
}

/// A file riding along with a prompt — a screenshot, a photo of a
/// whiteboard, a log. The bytes travel inline (base64) because the Mac
/// hosting a URL the model could fetch would mean exposing something, and
/// not exposing anything is the point of this product.
///
/// The phone shrinks images before they get here; see PromptAttachment on
/// the phone side for why a 12MP original is nobody's friend on cellular.
public struct Attachment: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// "image/jpeg", "application/pdf", "text/plain"…
    public var mime: String
    /// Base64 of the file's bytes.
    public var data: String

    public init(id: String = UUID().uuidString, name: String, mime: String, data: String) {
        self.id = id
        self.name = name
        self.mime = mime
        self.data = data
    }

    /// Roughly what this costs on the wire (base64 is 4 bytes per 3).
    public var byteCount: Int { data.count * 3 / 4 }
}

/// An agent the session can run as. The important one is `plan`, which
/// OpenCode describes as "Plan mode. Disallows all edit tools" — the
/// safest possible mode for someone steering from a phone, and the reason
/// this is worth surfacing at all.
public struct AgentInfo: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var description: String?
    /// "primary" | "subagent" | "all". Only primary agents are pickable
    /// for a session.
    public var mode: String?

    public var id: String { name }

    public init(name: String, description: String? = nil, mode: String? = nil) {
        self.name = name
        self.description = description
        self.mode = mode
    }
}

/// One item on the agent's own plan for the turn.
public struct TodoItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var content: String
    /// "pending" | "in_progress" | "completed" | "cancelled"
    public var status: String

    public init(id: String = UUID().uuidString, content: String, status: String) {
        self.id = id
        self.content = content
        self.status = status
    }

    public var done: Bool { status == "completed" }
    public var active: Bool { status == "in_progress" }
    public var cancelled: Bool { status == "cancelled" }
}

/// Work the agent started and left running while its turn ended: a shell
/// command it moved to the background (OpenCode 2's `shell` tool with
/// `background: true`). OpenCode wakes the session by itself when one
/// finishes, so between turns this is the only sign anything is going on.
public struct BackgroundJob: Codable, Hashable, Identifiable, Sendable {
    /// OpenCode's shell id (`sh_…`).
    public var id: String
    /// "shell" today; a subagent left running would be "subagent".
    public var kind: String
    /// What is running: the command line.
    public var title: String
    /// When it started, for the elapsed time.
    public var started: Date?

    public init(id: String, kind: String = "shell", title: String, started: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.started = started
    }
}

/// The state of the working tree — everything the agent has changed,
/// accumulated, rather than one turn's worth.
public struct WorkingChanges: Codable, Hashable, Sendable {
    public var branch: String?
    public var defaultBranch: String?
    public var files: [FileDiff]
    /// "git" (working tree vs HEAD) or "branch" (vs the default branch —
    /// what a reviewer would see in a pull request).
    public var mode: String?

    public init(
        branch: String? = nil, defaultBranch: String? = nil,
        files: [FileDiff], mode: String? = nil
    ) {
        self.branch = branch
        self.defaultBranch = defaultBranch
        self.files = files
        self.mode = mode
    }

    public var additions: Int { files.reduce(0) { $0 + ($1.additions ?? 0) } }
    public var deletions: Int { files.reduce(0) { $0 + ($1.deletions ?? 0) } }
}

/// A slash command the user's OpenCode offers — built in (`/init`,
/// `/review`), user-authored in `.opencode/command/*.md`, an MCP prompt, or
/// a skill.
///
/// Deliberately carries no template. OpenCode expands the template itself
/// when we invoke the command by name, so the phone never parses one, never
/// substitutes `$ARGUMENTS`, and never has an opinion about template syntax
/// — which is exactly the coupling that would break on their next release.
/// The templates are also enormous (several KB each); shipping them to a
/// phone would be pointless bytes.
public struct AgentCommand: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var description: String?
    /// "command" | "skill" | "mcp" — worth showing, since a skill behaves
    /// rather differently from a one-shot command.
    public var source: String?
    /// What the command expects after its name, e.g. ["$ARGUMENTS"]. Empty
    /// means it takes none.
    public var hints: [String]?
    /// Runs in a subagent rather than this session.
    public var subtask: Bool?

    public var id: String { name }

    public init(
        name: String, description: String? = nil, source: String? = nil,
        hints: [String]? = nil, subtask: Bool? = nil
    ) {
        self.name = name
        self.description = description
        self.source = source
        self.hints = hints
        self.subtask = subtask
    }

    /// True when the command wants something typed after it.
    public var takesArguments: Bool { !(hints ?? []).isEmpty }
}

/// One model the user can pick, flattened from OpenCode's provider config.
public struct AgentModel: Codable, Hashable, Identifiable, Sendable {
    public var providerID: String
    public var modelID: String
    /// Display name ("Claude Opus 5"), falling back to the raw id.
    public var name: String
    /// Display name of the provider it belongs to ("Anthropic").
    public var provider: String
    /// Can it think before answering? Worth surfacing — on a phone the
    /// difference is minutes.
    public var reasoning: Bool?
    /// Can it accept images/files? Gates the attachment UI when that lands.
    public var attachment: Bool?
    /// The model's variants, by id and in the order to offer them ("low",
    /// "medium", "high"): OpenCode's name for reasoning effort levels. Nil
    /// or empty when the model has none, or the Mac predates them.
    public var variants: [String]?

    public var id: String { "\(providerID)/\(modelID)" }

    public init(
        providerID: String, modelID: String, name: String, provider: String,
        reasoning: Bool? = nil, attachment: Bool? = nil, variants: [String]? = nil
    ) {
        self.providerID = providerID
        self.modelID = modelID
        self.name = name
        self.provider = provider
        self.reasoning = reasoning
        self.attachment = attachment
        self.variants = variants
    }

    /// What a prompt's `variant` says to mean "this model's own default",
    /// as opposed to saying nothing. It is OpenCode 2's id for the same.
    public static let defaultVariant = "default"

    /// The effort ladder, lowest first. OpenCode 1.x lists a model's
    /// variants as an unordered object, so the order has to come from here.
    private static let effortLadder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// Variant ids in the order to offer them: the known effort levels
    /// lowest first, then anything else (a variant the user defined in
    /// their config) by name.
    public static func ordered(variants: [String]) -> [String] {
        func rank(_ id: String) -> Int { effortLadder.firstIndex(of: id) ?? effortLadder.count }
        return variants.filter { $0 != defaultVariant }.sorted {
            (rank($0), $0) < (rank($1), $1)
        }
    }

    /// A variant id as a menu or chip would say it: "xhigh" is "Extra
    /// High", anything else is the id with its words capitalized.
    public static func variantName(_ id: String) -> String {
        if id == "xhigh" { return "Extra High" }
        return id.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

/// One MCP server configured in the user's OpenCode, and whether this
/// conversation exposes its tools to the model.
///
/// Every connected server's tools ride along on every turn, and a couple
/// of chatty servers can crowd the context before the user has said a
/// word. `enabled` is per conversation: the durable truth lives in the
/// session's permission rules on the Mac, so the same conversation shows
/// the same switches on every device.
public struct McpServer: Codable, Hashable, Identifiable, Sendable {
    /// The server's name as configured ("sentry", "github"), also the key
    /// a prompt's `mcp` map uses.
    public var name: String
    /// "connected" | "failed" | "disabled" | "needs_auth" | …. Worth
    /// showing: a switched-on server that failed to start explains why its
    /// tools aren't doing anything.
    public var status: String?
    /// Whether this conversation's session exposes the server's tools. On
    /// a list with no session, this is what a fresh conversation would
    /// start with: the default.
    public var enabled: Bool
    /// Whether a fresh conversation starts with this server's tools on.
    /// Set globally on the Mac (the MCP Servers page, or the management
    /// tools); a conversation's own switch overrides it.
    public var defaultEnabled: Bool?
    /// "local" | "remote", when the global config defines the server.
    public var type: String?
    /// The command or the URL, for the list row.
    public var summary: String?
    /// True when the server is defined in the Mac's global opencode.json,
    /// which is the only place the clients can edit or remove it. A server
    /// from a project's own config shows up with its status but is the
    /// project's business.
    public var configured: Bool?
    /// True for the companion's own tool server (the management tools the
    /// global chat uses). Not editable, not removable, and its default is
    /// fixed: on in the chat folder, off everywhere else.
    public var builtin: Bool?
    /// Why a `failed` server failed, from OpenCode.
    public var error: String?
    /// The full definition from the global config, for the editor; only
    /// sent for configured servers.
    public var config: McpServerConfig?

    public var id: String { name }

    public init(
        name: String, status: String? = nil, enabled: Bool = true,
        defaultEnabled: Bool? = nil, type: String? = nil, summary: String? = nil,
        configured: Bool? = nil, builtin: Bool? = nil, error: String? = nil,
        config: McpServerConfig? = nil
    ) {
        self.name = name
        self.status = status
        self.enabled = enabled
        self.defaultEnabled = defaultEnabled
        self.type = type
        self.summary = summary
        self.configured = configured
        self.builtin = builtin
        self.error = error
        self.config = config
    }

    /// What a switch or a row calls the server. The companion's own tool
    /// server is named for what it is rather than by its config key.
    public var displayName: String {
        builtin == true ? "Remote for OpenCode tools" : name
    }

    public var isDefaultEnabled: Bool { defaultEnabled ?? true }

    /// False when the server is configured but not answering; its tools
    /// wouldn't work even switched on.
    public var connected: Bool { status == nil || status == "connected" }
}

/// The agent is asking the user something — distinct from a permission:
/// there's nothing to allow, just a decision only the user can make.
public struct QuestionRequest: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var sessionID: String?
    public var questions: [QuestionItem]

    public init(id: String, sessionID: String? = nil, questions: [QuestionItem]) {
        self.id = id
        self.sessionID = sessionID
        self.questions = questions
    }
}

public struct QuestionItem: Codable, Hashable, Sendable {
    public var question: String
    /// Very short label (chip-sized).
    public var header: String?
    public var options: [QuestionOption]
    public var multiple: Bool?
    /// True when a free-text answer is allowed alongside the options.
    public var custom: Bool?

    public init(
        question: String, header: String? = nil, options: [QuestionOption],
        multiple: Bool? = nil, custom: Bool? = nil
    ) {
        self.question = question
        self.header = header
        self.options = options
        self.multiple = multiple
        self.custom = custom
    }
}

public struct QuestionOption: Codable, Hashable, Sendable {
    public var label: String
    public var description: String?

    public init(label: String, description: String? = nil) {
        self.label = label
        self.description = description
    }
}

/// One file's worth of change from a turn, as a unified patch — the review
/// screen's unit.
public struct FileDiff: Codable, Hashable, Sendable {
    public var file: String
    public var patch: String?
    public var additions: Int?
    public var deletions: Int?
    /// "modified" | "added" | "deleted"
    public var status: String?

    public init(
        file: String, patch: String? = nil, additions: Int? = nil,
        deletions: Int? = nil, status: String? = nil
    ) {
        self.file = file
        self.patch = patch
        self.additions = additions
        self.deletions = deletions
        self.status = status
    }
}

/// The latest assistant step's token accounting, as OpenCode reports it.
/// A step's input covers the whole conversation, so these numbers read as
/// "how much of the model's context window this thread now occupies", the
/// number that says when to /summarize. They are one step's reading, not
/// a sum over the session. Cost is the session's accumulated total. Sent
/// as `usage` events whenever the numbers change, and once on a
/// transcript load.
public struct TurnUsage: Codable, Equatable, Sendable {
    public var input: Int?
    public var output: Int?
    public var reasoning: Int?
    public var cacheRead: Int?
    public var cacheWrite: Int?
    /// Dollars, accumulated across the session.
    public var cost: Double?
    /// The context window of the model the session is running, resolved on
    /// the Mac — the client can't always name the model (a default-model
    /// prompt never learns which one the Mac picked).
    public var contextLimit: Int?
    /// The model these numbers were measured on, as "provider/model": the
    /// one the thread last ran with, whichever client drove it. What a
    /// thread's model picker settles on when nobody has picked here.
    public var model: String?
    /// The variant (effort level) that step ran with, when it named one.
    /// Travels with `model` for the same reason.
    public var variant: String?

    public init(
        input: Int? = nil, output: Int? = nil, reasoning: Int? = nil,
        cacheRead: Int? = nil, cacheWrite: Int? = nil,
        cost: Double? = nil, contextLimit: Int? = nil, model: String? = nil,
        variant: String? = nil
    ) {
        self.model = model
        self.variant = variant
        self.input = input
        self.output = output
        self.reasoning = reasoning
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.cost = cost
        self.contextLimit = contextLimit
    }

    /// Everything occupying the window right now.
    public var total: Int {
        (input ?? 0) + (output ?? 0) + (reasoning ?? 0)
            + (cacheRead ?? 0) + (cacheWrite ?? 0)
    }

    /// 0…1 of the window used, when the window is known.
    public var fraction: Double? {
        guard let contextLimit, contextLimit > 0, total > 0 else { return nil }
        return min(1, Double(total) / Double(contextLimit))
    }
}

/// One streaming piece of a running turn. Flattened from OpenCode's
/// message-part events into the little the phone actually renders; `type`
/// mirrors OpenCode's part types ("text", "reasoning", "tool", "step-start",
/// "step-finish", "patch") without promising the phone all of them.
public struct TurnPart: Codable, Equatable, Sendable {
    public var type: String
    /// The part's stable id, so a replayed or re-sent snapshot updates in
    /// place instead of appending a duplicate.
    public var id: String?
    /// text/reasoning: the accumulated content so far.
    public var text: String?
    /// tool: which tool.
    public var tool: String?
    /// tool: "pending" | "running" | "completed" | "error".
    public var status: String?
    /// tool: the file a write/edit is touching (absolute path on the Mac).
    public var file: String?
    /// tool: the code being written there (a write's whole content, an
    /// edit's replacement), capped at the adapter so a generated 2,000-line
    /// file can't flood the link. The full change still arrives as the
    /// turn's diff; this is the live preview.
    public var preview: String?
    /// tool: set when the tool started a subagent (OpenCode's `task` tool,
    /// called `subagent` on 2.x). Older peers ignore it.
    public var subagent: SubagentRef?

    public init(
        type: String, id: String? = nil, text: String? = nil,
        tool: String? = nil, status: String? = nil,
        file: String? = nil, preview: String? = nil,
        subagent: SubagentRef? = nil
    ) {
        self.type = type
        self.id = id
        self.text = text
        self.tool = tool
        self.status = status
        self.file = file
        self.preview = preview
        self.subagent = subagent
    }

    /// True for a tool part that started a subagent, whether or not the
    /// companion sent the `subagent` details.
    public var isSubagent: Bool {
        subagent != nil || (type == "tool" && (tool == "task" || tool == "subagent"))
    }
}

/// The child session a subagent runs in. OpenCode gives every subagent its
/// own session whose parent is the conversation that started it; `session`
/// is that child's id, so a client can open its transcript.
public struct SubagentRef: Codable, Equatable, Hashable, Sendable {
    /// The child session's id. Nil until OpenCode reports it (on 2.x it
    /// arrives with the tool's first progress event).
    public var session: String?
    /// Which agent runs it ("general", "explore", ...).
    public var agent: String?
    /// The model's short label for the task.
    public var description: String?
    /// The tool returned while the subagent keeps working in the background.
    public var background: Bool?

    public init(
        session: String? = nil, agent: String? = nil,
        description: String? = nil, background: Bool? = nil
    ) {
        self.session = session
        self.agent = agent
        self.description = description
        self.background = background
    }
}
