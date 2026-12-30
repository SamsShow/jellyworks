import Foundation

/// One agent on its way to a ticket, or at work on it.
final class Run {
    enum Kind {
        case build, review
        /// The lead brings a card over that is merged already.
        case carry
    }
    let kind: Kind
    let ticket: Ticket
    let agent: Agent
    /// Who the ticket was meant for before this agent took it.
    let chosenID: String?
    var cancelArrival: Cancel = {}
    var hasArrived = false
    /// The worktree is there, or the change to review.
    var isPrepared = false
    /// Reviews only.
    var diff: String?
    /// The app closed in the middle of this one the last time.
    var isResumed = false

    /// nil while no conversation is going on.
    var handle: (any RunHandle)?
    /// Goes up with every conversation, so a late word from an old one is not mistaken for a new one.
    var talk = 0
    var isTalking = false
    /// Goes up with every conversation on the board, so it says which of two began later.
    var order = 0
    /// It was told which files conflict.
    var knowsConflicts = false
    var brain: Brain?
    /// Where to go back to once an open question is answered.
    var stageBeforeQuestion: Stage?
    var lineBeforeCompacting: String?

    init(_ kind: Kind, _ agent: Agent, _ ticket: Ticket) {
        self.kind = kind
        self.agent = agent
        self.ticket = ticket
        chosenID = ticket.agentID
    }

    /// Ends the conversation. Nothing from the agent counts after this. Its processes take a moment to go, see `RunHandle.ended`.
    func endTalk() {
        let open = handle
        hearEnd()
        open?.stop()
    }

    /// The agent ended it with its last word, and its processes are gone. So there is nobody to stop, least of
    /// all from inside that word.
    func hearEnd() {
        isTalking = false
        handle = nil
    }
}

/// A break after something went wrong.
struct Hold {
    let line: String
    let cancel: Cancel
}

/// What the workshop does for one ticket. One thing at a time, because all of it is in the same folder.
final class Line {
    /// Goes up when the ticket is taken away from whatever it was doing. What was asked before is then no longer wanted.
    var turn = 0
    var last: Task<Void, Never>?
    var count = 0
    /// Can be broken off without harm: checks, diffs, sizes and fetching. A commit or a push always runs to its end.
    var stoppable: [Int: Task<Void, Never>] = [:]
    var nextID = 0
    /// The app is busy with the ticket's `Step`.
    var isStepping = false

    func takeAway() {
        turn += 1
        isStepping = false
        for task in stoppable.values { task.cancel() }
    }
}
