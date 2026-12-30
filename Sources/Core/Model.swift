import Foundation
import Observation

// The shared contract between the engine and the interface. No UI imports here.

enum TicketStatus: String, Codable, CaseIterable, Sendable { case todo, working, review, merged }
enum TicketLabel: String, Codable, CaseIterable, Sendable { case bug, feature, infra }
enum Priority: Int, Codable, CaseIterable, Sendable { case low, medium, high, urgent }

/// Where a run has got to. nil on a ticket means nobody is running it.
enum Stage: String, Codable, Sendable {
    case queued      // in Working, but no worker is free yet
    case fetching    // an agent has claimed it and is on its way to the card
    case planning, editing, testing, openingPR
    case checks      // in review, no reviewer yet
    case reviewing
    case approved    // reviewed, waiting to be merged
    case waiting     // the agent asked the user a question
}

enum Actor: Codable, Equatable, Sendable { case user, system, agent(String) }

struct Question: Codable, Equatable, Sendable {
    /// What the agent wants to do and may not do by itself, for example run a command or open a site.
    struct Permission: Codable, Equatable, Sendable {
        /// The exact command, address or path, shown to the user as it is.
        var subject: String
    }
    var text: String
    /// Suggested answers. The user can also type their own.
    var options: [String]
    /// Set when only Allow and Don't allow make sense.
    var permission: Permission?
}

// MARK: - What the user can choose about Claude

/// Aliases the CLI's --model flag accepts. They follow the newest model of each family.
enum ClaudeModel: String, Codable, CaseIterable, Sendable { case fable, opus, sonnet, haiku }

/// The CLI's --effort flag. `auto` passes nothing and leaves the CLI's own default.
enum Thinking: String, Codable, CaseIterable, Sendable { case auto, low, medium, high, xhigh, max }

/// A full set of choices. The app has one as its default.
struct Brain: Codable, Equatable, Sendable {
    var model: ClaudeModel = .opus
    var thinking: Thinking = .auto
    /// Compact by itself when the context is this full, 0 to 1. nil means only when asked.
    var compactAt: Double? = 0.8
}

/// Choices that differ from the level above. The order is ticket, then agent, then app default.
struct BrainOverride: Codable, Equatable, Sendable {
    var model: ClaudeModel?
    var thinking: Thinking?

    func applied(to base: Brain) -> Brain {
        Brain(model: model ?? base.model, thinking: thinking ?? base.thinking, compactAt: base.compactAt)
    }
}

/// How full a run's conversation is, in tokens. The window comes from the runner, never from a guess in the UI.
struct ContextUse: Codable, Equatable, Sendable {
    var used: Int
    var window: Int
    var compactions = 0
    var isCompacting = false
    var fraction: Double { window > 0 ? min(1, Double(used) / Double(window)) : 0 }
}

// MARK: - Tickets and agents

/// A reference type with per-property observation, so a status tick redraws one line of one card.
@Observable final class Ticket: Identifiable {
    let id: String
    /// Display key, for example "JW-128".
    let key: String
    let createdAt: Date
    var title: String
    var details: String
    var labels: [TicketLabel]
    var priority: Priority
    var brain = BrainOverride()

    var status: TicketStatus
    /// The worker who owns the change. Kept after the run finishes.
    var agentID: String?
    var reviewerID: String?
    var stage: Stage?
    /// Short live line, for example "Editing hooks/slack.ts".
    var statusLine: String?
    /// 0 to 1 for the current lane.
    var progress = 0.0
    var additions = 0
    var deletions = 0
    var place: Workplace?
    var pullRequest: PullRequest?
    /// The worker's own words about the finished change. Goes into the pull request.
    var summary: String?
    /// The Claude session, so a run can be resumed or compacted.
    var sessionID: String?
    var context: ContextUse?
    var question: Question?
    var mergedAt: Date?

    init(id: String = UUID().uuidString, key: String, title: String, details: String = "", labels: [TicketLabel] = [],
         priority: Priority = .medium, status: TicketStatus = .todo, createdAt: Date = Date()) {
        self.id = id
        self.key = key
        self.title = title
        self.details = details
        self.labels = labels
        self.priority = priority
        self.status = status
        self.createdAt = createdAt
    }
}

enum AgentRole: String, Codable, CaseIterable, Sendable { case lead, worker, reviewer }
enum AgentCLI: String, Codable, CaseIterable, Sendable { case claude, codex, cursor = "cursor-agent" }
enum AgentStatus: String, Codable, Sendable { case idle, working, waiting }

enum JellyColor: String, Codable, CaseIterable, Sendable {
    case mint, grape, peach, berry, taffy, mocha, lemon, cherry, biscuit, pebble
}
enum JellyShape: String, Codable, CaseIterable, Sendable { case gumdrop, bun, drop, cube, bean }
enum JellyAccessory: String, Codable, CaseIterable, Sendable {
    case none, sprout, crown, shades, headphones, bow, cap, star, headband, glasses, antenna
}
struct JellyLook: Codable, Hashable, Sendable {
    var color: JellyColor
    var shape: JellyShape
    var accessory: JellyAccessory
}

@Observable final class Agent: Identifiable {
    let id: String
    var name: String
    var role: AgentRole
    var cli: AgentCLI
    var brain = BrainOverride()
    var look: JellyLook

    var status: AgentStatus = .idle
    /// The ticket this agent is at, including while fetching it. nil means at home.
    var ticketID: String?
    /// Short line for the sidebar, for example "Next ticket".
    var activity = ""

    init(id: String = UUID().uuidString, name: String, role: AgentRole, cli: AgentCLI = .claude, look: JellyLook) {
        self.id = id
        self.name = name
        self.role = role
        self.cli = cli
        self.look = look
    }
}

struct Activity: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case created, moved, started, stopped, edit, command, note, question, answer, review, merged, compacted, error
    }
    var id: Int
    var ticketID: String?
    var actor: Actor
    var kind: Kind
    var text: String
    var at: Date
}

struct FactorySettings: Codable, Equatable, Sendable {
    /// false freezes every simulated run where it is.
    var running = true
    /// 1, 2 or 4.
    var speed = 1.0
    /// The lead hands out To do tickets by itself.
    var autopilot = true
    /// How many workers may run at once.
    var maxParallel = 5
    var brain = Brain()
    /// The base branch for which the user knows that GitHub does not protect it, and lets workflows run all the same.
    var knownOpenBase: String?
}
