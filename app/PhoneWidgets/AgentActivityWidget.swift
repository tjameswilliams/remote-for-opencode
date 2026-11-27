import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PhoneWidgets: WidgetBundle {
    var body: some Widget {
        AgentActivityWidget()
    }
}

struct AgentActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            // The Lock Screen banner.
            HStack(spacing: 12) {
                PhaseIcon(phase: context.state.phase)
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(headline(context.state))
                        .font(.headline)
                }
                Spacer()
                if context.state.phase != .finished {
                    Text(context.state.since, style: .timer)
                        .font(.title3.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 80)
                }
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhaseIcon(phase: context.state.phase).font(.title2)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(headline(context.state)).font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.phase != .finished {
                        Text(context.state.since, style: .timer)
                            .monospacedDigit()
                            .frame(maxWidth: 60)
                    }
                }
            } compactLeading: {
                PhaseIcon(phase: context.state.phase)
            } compactTrailing: {
                if context.state.phase == .needsYou {
                    Text("\(context.state.waiting)").monospacedDigit()
                } else if context.state.phase == .working {
                    Text(context.state.since, style: .timer)
                        .monospacedDigit()
                        .frame(maxWidth: 44)
                }
            } minimal: {
                PhaseIcon(phase: context.state.phase)
            }
        }
    }

    private func headline(_ state: AgentActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .working: "Working"
        case .needsYou: state.waiting > 1 ? "\(state.waiting) asks need you" : "Needs you"
        case .finished: "Finished"
        }
    }
}

private struct PhaseIcon: View {
    let phase: AgentActivityAttributes.ContentState.Phase

    var body: some View {
        switch phase {
        case .working:
            Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        case .needsYou:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .finished:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}
