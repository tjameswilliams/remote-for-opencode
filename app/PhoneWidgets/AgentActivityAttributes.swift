import ActivityKit
import Foundation

/// What the Lock Screen and the Dynamic Island show about the agents on
/// the Mac. Coarse on purpose: these are the states the Mac already
/// announces (it is working, it is waiting on you, it finished), which is
/// all a phone that is asleep can be told without a push server.
///
/// Compiled into the app (which starts and updates the activity) and into
/// the widget extension (which draws it).
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable {
            case working, needsYou, finished
        }

        var phase: Phase
        /// Asks waiting on the user; meaningful while `phase` is `.needsYou`.
        var waiting: Int
        /// When this phase began, so the system can run the clock itself
        /// with no update from the app.
        var since: Date
    }

    /// What the activity is about, fixed for its lifetime.
    var title: String
}
