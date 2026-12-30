import Foundation

// Every fixed name the interface shows, in one place, so the same thing is never called two things.

extension TicketStatus {
    var name: String {
        switch self {
        case .todo: "To do"
        case .working: "Working"
        case .review: "In review"
        case .merged: "Merged"
        }
    }

    var isActive: Bool { self == .working || self == .review }
}

extension TicketLabel {
    var name: String { rawValue.capitalized }
}

extension Priority {
    var name: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .urgent: "Urgent"
        }
    }
}

extension AgentRole {
    var name: String { rawValue.capitalized }

    var about: String {
        switch self {
        case .lead: "Hands out tickets and brings over what is merged."
        case .worker: "Picks up tickets and writes the code."
        case .reviewer: "Reads finished work and asks for changes."
        }
    }
}

extension ClaudeModel {
    var name: String { rawValue.capitalized }

    var about: String {
        switch self {
        case .fable: "For the hardest work"
        case .opus: "Strong all round"
        case .sonnet: "Quick and capable"
        case .haiku: "Fastest and lightest"
        }
    }
}

extension Thinking {
    var name: String {
        switch self {
        case .auto: "Auto"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Extra high"
        case .max: "Max"
        }
    }
}

extension JellyColor { var name: String { rawValue.capitalized } }
extension JellyShape { var name: String { rawValue.capitalized } }
extension JellyAccessory { var name: String { self == .none ? "Nothing" : rawValue.capitalized } }

extension Stage {
    var name: String {
        switch self {
        case .queued: "Waiting for a free agent"
        case .fetching: "Picking it up"
        case .planning: "Planning"
        case .editing: "Editing"
        case .testing: "Testing"
        case .openingPR: "Opening PR"
        case .checks: "Waiting for a review"
        case .reviewing: "Reviewing"
        case .approved: "Approved"
        case .waiting: "Needs you"
        }
    }

    /// An agent is doing something right now, so there is a conversation to compact.
    var isRunning: Bool {
        switch self {
        case .planning, .editing, .testing, .openingPR, .reviewing, .waiting: true
        case .queued, .fetching, .checks, .approved: false
        }
    }
}

extension Ticket {
    var liveLine: String { statusLine ?? stage?.name ?? "Nobody is on this" }
}

// MARK: - What waits for the user

extension Need {
    /// Over the reason. The card's own line says it shorter.
    func title(base: String) -> String {
        switch self {
        case .merge: "Ready to merge"
        case .noChange: "Finished without a change"
        case .rounds: "The reviewers still want changes"
        case .checkFails: "The check keeps failing"
        case .conflict: "It conflicts with \(base)"
        case .closed: "The pull request was closed"
        case .stopped: "The review was stopped"
        case .failed: "This needs your help"
        case .checkIsBroken: "The check fails without this change too"
        case .startsOnServer: "It changes what GitHub runs by itself"
        case .refused: "It was not merged"
        }
    }

    func reason(base: String) -> String {
        switch self {
        case .merge: "Nothing is merged before you say so."
        case .noChange(let words), .rounds(let words), .failed(let words), .refused(let words): words
        case .checkFails: "This is the end of its output."
        case .checkIsBroken: "So no agent can put it right here. Every ticket works in a fresh copy of the project, without installed packages and without files that are not in git. A command that prepares a new copy can be set in the project's settings."
        case .startsOnServer: "GitHub starts these files as soon as they are pushed, before anybody has looked at the pull request, and they can have rights to push or merge. Nothing is pushed until you say so."
        case .conflict: "Bringing it up to date merges the newest \(base) into its branch. If files conflict, the worker puts them right."
        case .closed: "Somebody closed it on GitHub. Open it again there, send the ticket back and it gets a new one, or close the ticket."
        case .stopped: "Let a reviewer start again, or approve it yourself."
        }
    }

    /// What `start` does with it, on a button.
    var startName: String {
        switch self {
        case .stopped: "Review again"
        case .rounds: "Another round"
        default: "Try again"
        }
    }
}

/// The question whether pull requests may go out although GitHub does not protect the base.
enum OpenBaseWords {
    static func title(_ base: String) -> String { "\(base) is not protected on GitHub" }
    static func reason(_ base: String) -> String {
        "GitHub runs these workflows when a branch is pushed, with the scripts of that branch. If they have rights to write, what an agent changed could reach \(base) before you have looked at it. "
            + "It is best to protect \(base) first: on GitHub under Settings, Branches, require a pull request. With others, also require an approval. Alone you cannot approve your own. "
            + "Going on without that counts for every ticket of this project. You can take it back in the project's settings."
    }
}

extension PullRequest {
    var stateName: String {
        switch state {
        case .open: isDraft ? "Draft" : "Open"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }

    var decisionName: String? {
        switch decision {
        case "APPROVED": "Approved on GitHub"
        case "CHANGES_REQUESTED": "Changes requested on GitHub"
        case "REVIEW_REQUIRED": "GitHub asks for a review"
        default: nil
        }
    }
}

extension PullRequest.Checks {
    var name: String {
        switch self {
        case .none: "No checks on GitHub"
        case .running: "Checks are running"
        case .passed: "Checks passed"
        case .failed: "Checks failed"
        }
    }
}

extension MergeMethod {
    var name: String {
        switch self {
        case .squash: "Squash"
        case .merge: "Merge commit"
        case .rebase: "Rebase"
        }
    }

    var about: String {
        switch self {
        case .squash: "All of its commits become one."
        case .merge: "Keeps its commits and adds one that joins them."
        case .rebase: "Puts its commits on top, one by one."
        }
    }

    /// On the button that does it.
    var action: String {
        switch self {
        case .squash: "Squash and merge"
        case .merge: "Merge"
        case .rebase: "Rebase and merge"
        }
    }
}

extension URL {
    /// "~/Projects/jellyworks"
    var short: String {
        let home = NSHomeDirectory()
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

extension Inherited {
    private static let open = "Depends on the agent"
    var modelName: String { isModelOpen ? Self.open : brain.model.name }
    var thinkingName: String { isThinkingOpen ? Self.open : brain.thinking.name }
}

extension Factory {
    /// Workers go by what they run. The lead and the reviewers go by what they do.
    func tag(for agent: Agent) -> String {
        guard agent.role == .worker else { return agent.role.name }
        guard agent.cli == .claude else { return agent.cli.name }
        // On a ticket that asks for another model, that is the one at work
        let brain = agent.ticketID.flatMap(ticket).map { self.brain(for: $0, by: agent) } ?? agent.brain.applied(to: settings.brain)
        return "\(agent.cli.name) · \(brain.model.name)"
    }

    /// What letting go of a card over a lane will do.
    func dropHint(_ ticket: Ticket, over lane: TicketStatus) -> String {
        if ticket.status == lane { return "Changes the order" }
        if let reason = refusal(ticket.id, to: lane), lane != .merged || ticket.status != .review { return reason }
        switch lane {
        case .working: return "Starts an agent"
        case .review: return "Asks for a review"
        case .merged: return "Asks you to merge"
        case .todo: return ticket.stage != nil && ticket.status != .merged ? "Sends the agent home" : "Back on the list"
        }
    }

    func name(of actor: Actor) -> String {
        switch actor {
        case .user: "You"
        case .system: "Jellyworks"
        case .agent(let id): agent(id)?.name ?? "A former agent"
        }
    }

    func matches(_ ticket: Ticket, _ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        if needle.isEmpty { return true }
        let owner = ticket.agentID.flatMap { agent($0)?.name } ?? ""
        return ([ticket.key, ticket.title, owner] + ticket.labels.map(\.name))
            .contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}

enum Words {
    /// What quitting or leaving does to the agents at work.
    static func leaving(_ agents: Int) -> String {
        "\(agents.of("agent")) \(agents == 1 ? "is" : "are") at work. They stop now, and carry on in the same conversation when you open this project again."
    }

    /// "at 14:30", or "Thursday at 9:00" when that is not soon.
    static func moment(_ date: Date, now: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return date.timeIntervalSince(now) < 20 * 3600 ? "at \(time)" : "\(date.formatted(.dateTime.weekday(.wide))) at \(time)"
    }

    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<10: return "now"
        case ..<60: return "\(seconds)s ago"
        case ..<3600: return "\(seconds / 60)m ago"
        case ..<86400: return "\(seconds / 3600)h ago"
        default: return "\(seconds / 86400)d ago"
        }
    }

    /// 61_240 becomes "61k".
    static func tokens(_ count: Int) -> String {
        count < 1000 ? "\(count)" : "\(Int((Double(count) / 1000).rounded()))k"
    }

    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    static func context(_ use: ContextUse) -> String {
        "\(tokens(use.used)) of \(tokens(use.window)) tokens, \(percent(use.fraction))"
    }
}
