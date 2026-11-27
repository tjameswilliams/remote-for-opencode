import SwiftUI

/// What the launcher offers to a hardware keyboard. Published by the
/// window that has focus, so with two windows open a shortcut acts on the
/// one being typed into and not on both.
struct LauncherActions {
    var newChat: () -> Void
    var refresh: () -> Void
    var previousSession: () -> Void
    var nextSession: () -> Void
}

/// The same, for the conversation showing in the focused window.
struct ConversationActions {
    var changes: () -> Void
    var plan: () -> Void
    var files: () -> Void
    var allowOnce: () -> Void
    var reject: () -> Void
    /// An ask is waiting, so Allow Once and Reject mean something.
    var waiting: Bool
}

private struct LauncherActionsKey: FocusedValueKey {
    typealias Value = LauncherActions
}

private struct ConversationActionsKey: FocusedValueKey {
    typealias Value = ConversationActions
}

extension FocusedValues {
    var launcherActions: LauncherActions? {
        get { self[LauncherActionsKey.self] }
        set { self[LauncherActionsKey.self] = newValue }
    }

    var conversationActions: ConversationActions? {
        get { self[ConversationActionsKey.self] }
        set { self[ConversationActionsKey.self] = newValue }
    }
}

/// Keyboard shortcuts for a phone with a keyboard attached: the Mac
/// companion's chords wherever the two apps do the same thing, so the
/// hands already know them. Command-N is left to the system, which uses
/// it for a new window where the device has windows.
struct PhoneCommands: Commands {
    @FocusedValue(\.launcherActions) private var launcher
    @FocusedValue(\.conversationActions) private var conversation

    var body: some Commands {
        CommandGroup(after: .newItem) {
            // A conversation outside any project, in the chat folder.
            Button("New Chat") { launcher?.newChat() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(launcher == nil)
        }

        CommandMenu("Session") {
            // Allow is deliberately chorded and explicit, and there is no
            // shortcut at all for "Always".
            Button("Allow Once") { conversation?.allowOnce() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(conversation?.waiting != true)
            Button("Reject") { conversation?.reject() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(conversation?.waiting != true)
            Divider()
            Button("Previous Session") { launcher?.previousSession() }
                .keyboardShortcut(.upArrow, modifiers: [.command, .control])
                .disabled(launcher == nil)
            Button("Next Session") { launcher?.nextSession() }
                .keyboardShortcut(.downArrow, modifiers: [.command, .control])
                .disabled(launcher == nil)
        }

        CommandGroup(after: .sidebar) {
            // Sessions started outside this app (the OpenCode CLI, another
            // device) only show up when the lists are re-asked for.
            Button("Refresh Sessions") { launcher?.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(launcher == nil)
            Divider()
            Button("Changes") { conversation?.changes() }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(conversation == nil)
            Button("Plan") { conversation?.plan() }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(conversation == nil)
            // 4, not 3: the Mac's third pane is Approvals, which this app
            // shows in the conversation, and Files should not move.
            Button("Files") { conversation?.files() }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(conversation == nil)
        }
    }
}
