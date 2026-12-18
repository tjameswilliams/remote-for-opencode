import RemoteKit
import SwiftUI

/// The composer's chips and controls, apart from the composer itself:
/// they are pure SwiftUI and serve the phone's prompt bar and the
/// desktop's alike.

/// The model selector: a chip that opens a menu of what's configured,
/// grouped into a submenu per provider so a long catalogue stays usable.
///
/// Reasoning effort lives here too, as a submenu, and not as a chip of its
/// own: which levels exist depends on the model, and the row under the
/// field has no width left to give.
struct ModelMenu: View {
    /// This thread's pick; the catalogue it chooses from rides along.
    @ObservedObject var choice: ModelChoice
    /// The effort level as a glyph and not a word, for a prompt bar with
    /// no width to spell it out.
    var compact = false
    private var models: ModelStore { choice.catalogue }

    private var byProvider: [(provider: String, models: [AgentModel])] {
        Dictionary(grouping: models.models, by: \.provider)
            .map { (provider: $0.key, models: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.provider < $1.provider }
    }

    var body: some View {
        Menu {
            if let error = models.error {
                Section(error) {
                    Button {
                        Task { await models.load() }
                    } label: {
                        Label("Try again", systemImage: "arrow.clockwise")
                    }
                }
            }
            if !choice.efforts.isEmpty {
                effortMenu
                Divider()
            }
            Button {
                choice.select(nil)
            } label: {
                Label(
                    "Mac's default",
                    systemImage: choice.selected == nil ? "checkmark" : "desktopcomputer"
                )
            }
            // One flat list when it fits in a menu; providers as submenus
            // when it doesn't. Twelve is about where scrolling starts.
            if models.models.count <= 12 {
                ForEach(models.models) { model in
                    button(for: model)
                }
            } else {
                ForEach(byProvider, id: \.provider) { group in
                    Menu(group.provider) {
                        ForEach(group.models) { model in
                            button(for: model)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if models.loading, models.models.isEmpty {
                    ProgressView().controlSize(.mini)
                }
                Text(choice.label).lineLimit(1)
                // Only a level the user chose is worth the width. It holds
                // its ground when the row is tight: the name truncates
                // first, because half a level's name says nothing.
                if let effort = choice.effort {
                    if compact {
                        // Bars filled to the level's place on the model's
                        // own ladder: a third of the width of the word.
                        Image(systemName: "cellularbars", variableValue: choice.effortLevel)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(AgentModel.variantName(effort))
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                            .layoutPriority(1)
                    }
                }
                // On a tight row the glyph takes the chevron's place, so
                // choosing a level costs the name nothing. The agent and
                // tools chips are menus without one already.
                if !(compact && choice.effort != nil) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
        .tint(.primary)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        guard let effort = choice.effort else { return "Model: \(choice.label). Tap to change." }
        return "Model: \(choice.label), \(AgentModel.variantName(effort)) effort. Tap to change."
    }

    /// The selected model's effort levels, lowest first, under the choice
    /// of leaving it to the model. The title carries the current level so
    /// it reads without opening the submenu.
    private var effortMenu: some View {
        Menu {
            effortButton(nil)
            ForEach(choice.efforts, id: \.self) { level in
                effortButton(level)
            }
        } label: {
            // The symbol sits in the column the checkmarks use, so the
            // title lines up with the model names around it.
            Label(
                "Effort: \(choice.effort.map(AgentModel.variantName) ?? "Default")",
                systemImage: "gauge.with.dots.needle.50percent"
            )
        }
    }

    @ViewBuilder
    private func effortButton(_ level: String?) -> some View {
        let name = level.map(AgentModel.variantName) ?? "Default"
        Button {
            choice.select(effort: level)
        } label: {
            if choice.effort == level {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }

    @ViewBuilder
    private func button(for model: AgentModel) -> some View {
        Button {
            choice.select(model)
        } label: {
            if choice.selected?.id == model.id {
                Label(model.name, systemImage: "checkmark")
            } else {
                Text(model.name)
            }
        }
    }
}

/// Which agent the turn runs as. Plan mode is the one that matters most —
/// it cannot edit anything, so it is the only mode that is safe by
/// construction rather than by vigilance. Shown tinted when active,
/// because it changes what the whole screen means.
struct AgentMenu: View {
    @ObservedObject var agents: AgentStore
    /// Icon only, for a prompt bar too narrow to spell the name out.
    var compact = false

    private var symbol: String {
        switch agents.selected?.name ?? "build" {
        case "plan": "eye"
        case "build": "hammer"
        default: "person.crop.circle"
        }
    }

    var body: some View {
        Menu {
            ForEach(agents.agents) { agent in
                Button {
                    agents.selected = agent.name == "build" ? nil : agent
                } label: {
                    let chosen = (agents.selected?.name ?? "build") == agent.name
                    if chosen {
                        Label(agent.name.capitalized, systemImage: "checkmark")
                    } else {
                        Text(agent.name.capitalized)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if compact {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                } else {
                    if agents.isReadOnly {
                        Image(systemName: "eye")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(agents.label).lineLimit(1)
                }
            }
            .font(.subheadline)
            .foregroundStyle(agents.isReadOnly ? Color.clay : Color.primary)
            .padding(.horizontal, compact ? 0 : 12)
            .frame(width: compact ? 36 : nil, height: 36)
            .background(
                Capsule().fill(agents.isReadOnly
                    ? Color.clay.opacity(0.15) : Color.primary.opacity(0.08))
            )
        }
        .tint(.primary)
        .accessibilityLabel("Agent: \(agents.label)")
    }
}

/// Which MCP servers' tools this conversation exposes: one switch per
/// server. Only rendered when the user's OpenCode has MCP servers at all,
/// so the composer stays uncluttered for everyone else. Tinted while
/// filtered, because a conversation missing tools it usually has is worth
/// saying out loud.
///
/// A chip on the desktop, where the row has the width. The phone's row
/// does not, so there the same switches are a submenu of its add menu
/// (`McpMenuItems`).
struct McpMenu: View {
    @ObservedObject var mcp: McpStore

    var body: some View {
        Menu {
            McpMenuItems(mcp: mcp)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.system(size: 11, weight: .semibold))
                Text(mcp.label).lineLimit(1)
            }
            .font(.subheadline)
            .foregroundStyle(mcp.filtered ? Color.clay : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                Capsule().fill(mcp.filtered
                    ? Color.clay.opacity(0.15) : Color.primary.opacity(0.08))
            )
        }
        .tint(.primary)
        .accessibilityLabel(
            "Tools: \(mcp.enabledCount) of \(mcp.servers.count) MCP servers on. Tap to change."
        )
    }
}

/// The MCP switches themselves, for whichever menu holds them.
struct McpMenuItems: View {
    @ObservedObject var mcp: McpStore

    var body: some View {
        if let error = mcp.error {
            Section(error) {
                Button {
                    Task { await mcp.load() }
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
            }
        }
        ForEach(mcp.servers) { server in
            Button {
                mcp.toggle(server)
            } label: {
                // A configured-but-unreachable server would do nothing
                // switched on; say so where the switch is.
                let name = server.connected ? server.displayName : "\(server.displayName) (offline)"
                if server.enabled {
                    Label(name, systemImage: "checkmark")
                } else {
                    Text(name)
                }
            }
        }
        if mcp.servers.count > 1 {
            Divider()
            Button("All On") { mcp.setAll(true) }
            Button("All Off") { mcp.setAll(false) }
        }
    }
}

/// A 36pt circular control — comfortably tappable, visually weighted to
/// match the field it sits under.
struct CircleButton: View {
    let systemName: String
    let foreground: Color
    let background: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 36, height: 36)
                .background(Circle().fill(background))
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
    }
}
