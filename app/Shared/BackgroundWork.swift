import RemoteKit
import SwiftUI

/// What the agent left running when its turn ended.
///
/// OpenCode 2 lets the agent move a shell command to the background and
/// end its turn; when the command exits, OpenCode wakes the session by
/// itself and the agent carries on. Without this the transcript looks
/// finished while something is very much still going, and the agent's
/// "I'll be notified when it completes" has nothing on screen to point at.
/// OpenCode's own TUI says "1 shell" in its footer; this names the command
/// and how long it has run, and says what happens when it finishes.
struct BackgroundWork: View {
    let tasks: [BackgroundJob]

    @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.clay)
                    .frame(width: dot, height: dot)
                Text("Running in background")
                    .font(.caption.weight(.semibold))
                Spacer()
                if tasks.count > 1 {
                    Text("\(tasks.count)")
                        .font(.caption.monospacedDigit())
                }
            }
            .foregroundStyle(Color.inkMuted)

            // Once a second is plenty for an elapsed clock, and it stops
            // the moment the block leaves the screen.
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(tasks) { task in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: symbol(for: task))
                                .font(.caption)
                                .foregroundStyle(Color.clay)
                            Text(task.title.isEmpty ? "Command" : task.title)
                                .font(.footnote.monospaced())
                                .foregroundStyle(Color.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(task.title)
                            Spacer(minLength: 8)
                            if let started = task.started {
                                Text(Self.elapsed(since: started, now: timeline.date))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.inkFaint)
                            }
                        }
                    }
                }
            }

            Text(tasks.count == 1
                ? "The agent picks up again when it finishes."
                : "The agent picks up again as each one finishes.")
                .font(.caption)
                .foregroundStyle(Color.inkFaint)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.block, style: .continuous)
                .fill(Color.surface)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private func symbol(for task: BackgroundJob) -> String {
        task.kind == "subagent" ? "person.2" : "terminal"
    }

    private var accessibilityText: String {
        let names = tasks.map { $0.title.isEmpty ? "a command" : $0.title }
        return "Running in background: \(names.joined(separator: ", ")). "
            + "The agent picks up again when it finishes."
    }

    /// "42s", "3m 07s", "1h 12m": short enough to sit beside a command.
    static func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return String(format: "%dm %02ds", seconds / 60, seconds % 60) }
        return String(format: "%dh %02dm", seconds / 3600, (seconds % 3600) / 60)
    }
}
