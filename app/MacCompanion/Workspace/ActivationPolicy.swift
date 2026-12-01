import AppKit

/// The app ships as a menu-bar item (`LSUIElement`), which macOS runs as
/// an `.accessory`: no Dock icon, and — the part that actually bites — no
/// main menu bar, so a window full of keyboard commands would have nowhere
/// to put them. The moment a workspace window opens the app must become a
/// `.regular` citizen, and when the last one closes it should disappear
/// from the Dock again rather than lingering as an iconless oddity.
///
/// One place counts the windows and flips the policy, so the two flips
/// can't disagree.
@MainActor
final class ActivationPolicy {
    static let shared = ActivationPolicy()

    private var open = Set<Int>()
    /// Every policy-bearing window ever seen. SwiftUI keeps a closed
    /// `Window` around and shows the same one again, without rebuilding
    /// its views, so a reopen never comes back through `windowOpened`
    /// from the view side; it is caught here instead, when a known window
    /// becomes key again.
    private var known = Set<Int>()
    private var observers: [NSObjectProtocol] = []
    private var fullScreenWatches: [Int: NSKeyValueObservation] = [:]

    /// Call when a policy-bearing window has appeared and is known.
    func windowOpened(_ window: NSWindow) {
        let number = window.windowNumber
        if known.insert(number).inserted {
            // Behind a `MenuBarExtra`, SwiftUI gives a `Window` scene the
            // auxiliary collection behavior: its green button only zooms
            // and it can't own a full screen Space. SwiftUI also writes
            // that value again later (after the window is up, and on each
            // reopen), so setting it once doesn't hold; watch it for the
            // window's whole life and put full screen back each time.
            // (macOS 15 has `windowManagerRole(.principal)` for this, but
            // a scene modifier can't sit behind an availability check
            // while we deploy to 14.)
            fullScreenWatches[number] = window.observe(\.collectionBehavior) { window, _ in
                Task { @MainActor in Self.allowFullScreen(window) }
            }
        }
        Self.allowFullScreen(window)
        guard open.insert(number).inserted else { return }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if observers.isEmpty {
            let center = NotificationCenter.default
            // willClose rather than the view's onDisappear: a closed window
            // can keep its view hierarchy alive, and the policy must follow
            // the window, not the view.
            observers.append(center.addObserver(
                forName: NSWindow.willCloseNotification, object: nil, queue: .main
            ) { note in
                guard let window = note.object as? NSWindow else { return }
                let number = window.windowNumber
                Task { @MainActor in Self.shared.windowClosed(number) }
            })
            observers.append(center.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
            ) { note in
                guard let window = note.object as? NSWindow else { return }
                Task { @MainActor in
                    guard Self.shared.known.contains(window.windowNumber) else { return }
                    Self.shared.windowOpened(window)
                }
            })
        }
    }

    /// Writes only when something is off, so the observer above settles
    /// instead of chasing its own change.
    private static func allowFullScreen(_ window: NSWindow) {
        var behavior = window.collectionBehavior
        behavior.subtract([.fullScreenAuxiliary, .fullScreenNone, .auxiliary])
        behavior.formUnion([.fullScreenPrimary, .primary])
        if behavior != window.collectionBehavior {
            window.collectionBehavior = behavior
        }
    }

    private func windowClosed(_ windowNumber: Int) {
        guard open.remove(windowNumber) != nil else { return }
        if open.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

import SwiftUI

/// Hands the hosting `NSWindow` to whoever needs it — SwiftUI has no
/// supported way to reach it, and the policy dance above needs the real
/// window, not a guess from `NSApp.windows`.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        // The window is attached after this view lands in a hierarchy,
        // never during make — hence the hop.
        DispatchQueue.main.async {
            if let window = view.window { onWindow(window) }
        }
        return view
    }

    func updateNSView(_: NSView, context _: Context) {}
}
