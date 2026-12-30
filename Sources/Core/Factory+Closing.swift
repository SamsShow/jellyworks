import Foundation

// Quitting, switching to another project, and coming back.

extension Factory {
    /// How many agents would be interrupted by quitting now. For the question before that.
    var agentsAtWork: Int { runs.values.count { $0.kind != .carry } }

    /// Ends every run, waits for a commit, push or merge that has begun, and saves. Nothing happens on this board after that.
    /// Whatever only reads or fetches is broken off, because a server that does not answer would hold up the user.
    /// Wait for it before the same project is opened again. Everybody carries on in the same conversation then.
    func close() async {
        guard !isClosed else { return }
        isClosed = true
        scheduler.cancelAll()
        for run in runs.values { run.endTalk() }
        for line in lines.values { line.takeAway() }
        polling.task?.cancel()
        // First, because a push can take long and the user may lose patience
        saver.flush()
        for task in lines.values.compactMap(\.last) { await task.value }
        await polling.task?.value
        saver.flush()
    }

    /// After a restart no run is alive. Put every agent back on its ticket and carry on.
    func recover() {
        waitForLimit()
        let canGoOn = settings.running && !isLimited
        for ticket in board[.todo] where ticket.stage != nil && !flow(ticket).isMerged {
            if canGoOn, let worker = freeAgent(.worker, chosen: ticket.agentID) { claim(ticket, worker) } else { queue(ticket, by: .system) }
        }
        for ticket in board[.working] where ticket.stage != .queued && need(of: ticket) == nil && !flow(ticket).isMerged {
            guard canGoOn, let worker = freeAgent(.worker, chosen: ticket.agentID) ?? freeAgent(.worker) else {
                queue(ticket, by: .system)
                continue
            }
            if ticket.stage == .fetching { claim(ticket, worker) } else { resume(.build, worker, ticket) }
        }
        for ticket in board[.review] where need(of: ticket) == nil && !flow(ticket).isMerged {
            // An open step is taken up by itself
            guard flow(ticket).step == nil else { continue }
            if canGoOn, [.reviewing, .waiting].contains(ticket.stage), let reviewer = freeAgent(.reviewer, chosen: ticket.reviewerID) {
                resume(.review, reviewer, ticket)
            } else {
                awaitReview(ticket)
            }
        }
        // A merge that did not work says so until GitHub has something new to say
        for ticket in board[.review] where need(of: ticket)?.isRefusal != true { judge(ticket) }
        // Their folders could not be removed the last time
        for ticket in board[.merged] where ticket.place != nil { tidy(ticket, quietly: true) }
        // Somebody may have merged something meanwhile
        checkGitHub()
    }

    /// The agent is at the card right away, because that is where it was.
    private func resume(_ kind: Run.Kind, _ agent: Agent, _ ticket: Ticket) {
        if ticket.question != nil { log(ticket.id, .system, .note, "The open question was lost when the app closed") }
        let run = begin(kind, agent, ticket)
        run.isResumed = true
        run.hasArrived = true
        change(ticket) {
            $0.question = nil
            $0.context?.isCompacting = false
            $0.statusLine = "Picking up again"
            if kind == .build { ($0.agentID, $0.stage) = (agent.id, .planning) } else { ($0.reviewerID, $0.stage) = (agent.id, .reviewing) }
        }
        agent.activity = "Picking up again"
        prepare(run)
    }
}
