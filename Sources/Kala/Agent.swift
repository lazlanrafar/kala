import Foundation
import Observation

/// What an agent action points at. Views turn it into a place on screen, so it stays right while scrolling and zooming.
enum AgentTarget: Hashable {
    case clip(UUID)
    /// A moment on a clip, for example where it is cut.
    case clipTime(UUID, frame: Int)
    case time(Int)
    case media(UUID)
    /// A named area: "library", "player", "inspector" or "timeline".
    case panel(String)
}

struct AgentMessage: Identifiable, Hashable {
    enum Role { case user, agent, action, error }
    var id = UUID()
    var role: Role
    var text: String
}

/// Everything the user can see of the agent. The session writes it, the panel and the cursor read it.
@MainActor @Observable
final class AgentState {
    enum Status { case idle, thinking, working }
    var status = Status.idle
    var messages: [AgentMessage] = []
    /// Since when the user is asked whether the agent may see pictures. nil when nothing is asked.
    var question: Date?
    /// Where the cursor is or is heading, with a short label such as "Splitting". nil hides it.
    var pointer: Pointer?
    /// Clips changed by the latest action, for the highlight. `serial` grows with each action.
    var touched: (clips: Set<UUID>, serial: Int) = ([], 0)

    struct Pointer: Hashable {
        var target: AgentTarget
        var label: String
        /// Several targets are shown as one sweep to this one.
        var end: AgentTarget?
    }
}

/// A refusal the agent can read and act on.
struct AgentError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
