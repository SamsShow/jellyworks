import Foundation

/// What a choice comes down to when it is left alone, and where that comes from.
struct Inherited: Equatable {
    var brain: Brain
    var modelSource = "app default"
    var thinkingSource = "app default"
    /// Nobody is chosen yet, and the workers differ in this.
    var isModelOpen = false
    var isThinkingOpen = false
}

extension Factory {
    /// What a ticket gets when it does not choose for itself.
    func inherited(by ticket: Ticket) -> Inherited { inherited(from: performer(of: ticket)?.id) }

    func inherited(from agentID: String?) -> Inherited {
        if let agent = agentID.flatMap({ agent($0) }) { return inherited(from: agent) }
        // Whoever is free first takes it, so it is only certain if all of them would do the same
        let all = agents.filter { $0.role == .worker && $0.cli == .claude }.map(inherited(from:))
        guard var first = all.first else { return Inherited(brain: settings.brain) }
        first.isModelOpen = all.contains { $0.brain.model != first.brain.model }
        first.isThinkingOpen = all.contains { $0.brain.thinking != first.brain.thinking }
        if first.isModelOpen { first.modelSource = "agent default" }
        if first.isThinkingOpen { first.thinkingSource = "agent default" }
        return first
    }

    private func inherited(from agent: Agent) -> Inherited {
        Inherited(
            brain: agent.brain.applied(to: settings.brain),
            modelSource: agent.brain.model == nil ? "app default" : "agent default",
            thinkingSource: agent.brain.thinking == nil ? "app default" : "agent default"
        )
    }
}
