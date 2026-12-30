import Foundation

func timingTests(_ t: TestRun) {
    let clock = FakeClock(), scheduler = Scheduler(clock: clock)
    var fired: [String] = []
    _ = scheduler.after(1) { fired.append("one") }
    _ = scheduler.after(1.04) { fired.append("near") }
    let cancel = scheduler.after(1.5) { fired.append("cancelled") }
    _ = scheduler.after(4) { fired.append("four") }
    t.equal(clock.pending, 1, "many tasks share one timer")
    cancel()
    clock.advance(0.9)
    t.equal(fired, [], "nothing is early")
    clock.advance(0.2)
    t.equal(fired, ["one", "near"], "near ones go in order")

    clock.advance(2.8)
    t.equal(fired.count, 2, "what was cancelled does not come")
    clock.advance(0.2)
    t.equal(fired.last, "four", "the last one comes on time")
    t.equal(clock.pending, 0, "without work there are no timers")
    _ = scheduler.after(1) { fired.append("never") }
    scheduler.cancelAll()
    clock.advance(5)
    t.check(fired.last == "four" && clock.pending == 0, "all of them can be cancelled at once")
}

func lifeTests(_ t: TestRun) async {
    let world = World()
    let ticket = world.factory.createTicket(title: "Fix scroll jump on resize", details: "It jumps.")
    world.factory.start(ticket.id)
    t.check(ticket.status == .todo && ticket.stage == .fetching && ticket.agentID == "grape", "the worker sets off first")
    t.check(world.agent("grape").ticketID == ticket.id && world.agent("grape").activity == "Picking it up", "the worker is on its way")
    await world.settle()
    t.check(ticket.place != nil && ticket.status == .todo, "and meanwhile the ticket gets its own copy")

    world.moves = []
    await world.advance(World.step)
    t.check(ticket.status == .working && ticket.stage == .planning, "the ticket is in Working")
    t.equal(world.moves, [.willMove(ticket.id, .working, .agent("grape")), .didChange], "one willMove, then one didChange")
    t.equal(ticket.place?.branch, "jellyworks/jw-1-fix-scroll-jump-on", "the branch is named after the ticket")
    t.equal(ticket.place?.folder.lastPathComponent, "jw-1", "the folder has the key")

    let build = world.run(ticket)
    t.check(build.job.kind == .build && build.job.place == ticket.place && build.job.notes == nil, "a build was started there, without notes")
    world.moves = []
    build.emit(.session("session-1"))
    build.emit(.stage(.editing, line: "Editing chat/scroll.ts", progress: 0.4))
    build.emit(.context(used: 50_000, window: 200_000))
    t.check(ticket.stage == .editing && ticket.progress == 0.4, "progress shows on the ticket")
    t.equal(ticket.context?.fraction, 0.25, "context shows on the ticket")
    t.equal(world.agent("grape").activity, "Editing chat/scroll.ts", "the agent says what it does")
    t.equal(world.moves, [], "status ticks do not disturb the stage")

    world.workshop.work(on: ticket.place!.branch, to: DiffSize(files: 2, additions: 12, deletions: 3))
    build.emit(.done("Keeps the place while the width changes"))
    t.check(ticket.status == .working && ticket.statusLine == Rules.savingLine && world.agent("grape").status == .working, "the app saves the work first")
    await world.settle()
    t.check(!build.isStopped && world.factory.runs[ticket.id]?.handle == nil, "after the agent ended by itself, so nobody has to stop it")
    t.check(ticket.status == .review && ticket.stage == .checks && ticket.reviewerID == nil, "then it is delivered to review")
    t.equal([ticket.additions, ticket.deletions, world.factory.flow(ticket).files], [12, 3, 2], "with its size")
    t.check(world.agent("grape").ticketID == ticket.id && world.agent("biscuit").ticketID == nil, "the worker stays for the carry")
    await world.advance(World.step)
    t.check(world.agent("grape").status == .idle && world.agent("grape").ticketID == nil, "then goes home")
    t.check(ticket.stage == .reviewing && ticket.reviewerID == "biscuit", "a reviewer comes")

    await world.advance(World.step)
    let review = world.run(ticket)
    t.check(review.job.kind == .review && review.job.diff == "diff of commit-1", "a review of that commit was started")
    review.emit(.session("session-2"))
    t.equal(ticket.sessionID, "session-1", "the ticket keeps the worker's session")
    review.emit(.done("Looks good"))
    t.equal(ticket.stage, .openingPR, "approved, so the app opens the pull request")
    await world.settle()
    t.check(ticket.stage == .approved && ticket.pullRequest?.number == 41 && world.need(ticket) == .merge, "then it is the user's turn")
    t.equal(world.workshop.titles[ticket.place!.branch], "Fix scroll jump on resize", "the pull request has the ticket's title")
    t.equal(world.workshop.bodies[ticket.place!.branch], "Keeps the place while the width changes", "and the worker's words")
    t.equal(world.factory.waitingForUser.map(\.id), [ticket.id], "it is listed for the user")
    await world.advance(3600)
    t.check(ticket.status == .review && world.workshop.merged.isEmpty, "and waits for as long as it takes")

    world.moves = []
    t.check(world.sayYes(to: ticket), "the user says yes")
    t.check(ticket.status == .review && world.factory.merging == [ticket.id], "the card stays until it is merged")
    await world.settle()
    t.check(ticket.status == .review && world.agent("mint").ticketID == ticket.id, "then the lead walks over")
    let left = world.clock.now
    await world.advance(World.step)
    t.check(ticket.status == .merged && ticket.stage == nil, "merged")
    // The step is a little longer than the walk, so the clock has gone on since
    t.check(ticket.mergedAt.map { $0 >= left + Rules.fetch && $0 < world.clock.now } == true, "at the moment the card arrived")
    t.equal(world.moves.first { $0 != .didChange }, .willMove(ticket.id, .merged, .agent("mint")), "the lead moved it")
    t.equal(world.factory.mergedTotal, 1, "the total went up")
    t.check(ticket.place == nil && world.workshop.discarded.count == 1, "the copy is tidied away")
    await world.advance(World.step)
    t.equal(world.agent("mint").activity, "Running the floor", "the lead goes home")
    t.equal(world.factory.activity(for: ticket.id).map(\.kind), [.created, .started, .started, .note, .review, .note, .note, .note, .merged], "the history is complete")
}

func queueTests(_ t: TestRun) async {
    let world = World()
    let first = await world.building("One")
    _ = await world.building("Two")
    let third = world.add("Three")
    world.factory.start(third.id)
    t.check(third.status == .working && third.stage == .queued && third.agentID == nil, "queued when everyone is busy")
    t.equal(third.statusLine, "Waiting for a free agent", "and it says so")
    world.finish(first)
    await world.settle()
    t.equal(third.stage, .queued, "a worker finishing a carry is not free yet")
    await world.advance(World.step)
    t.check(third.stage == .fetching && third.agentID == "grape", "the first free worker takes it")

    let chosen = World()
    let busy = await chosen.building()
    let forGrape = chosen.add("For Grape", agentID: "grape")
    chosen.factory.start(forGrape.id)
    t.check(forGrape.stage == .queued && forGrape.statusLine == "Waiting for Grape", "it waits for the chosen agent")
    t.equal(chosen.agent("peach").status, .idle, "even when another is free")
    chosen.factory.stop(busy.id)
    t.equal(forGrape.stage, .fetching, "and starts when that one is")

    let over = World()
    over.factory.updateSettings { $0.maxParallel = 1 }
    let one = await over.building("One")
    t.equal(await over.building("Two").stage, .planning, "the user may go over the limit")
    let next = over.add("Next", agentID: "grape")
    over.factory.start(next.id)
    t.equal(next.statusLine, "Waiting for Grape", "and queue for a busy agent")
    over.finish(one)
    await over.advance(World.step)
    t.check(next.stage == .fetching && next.agentID == "grape", "which comes as soon as it is free, limit or not")

    let auto = World()
    let low = auto.add("Low", priority: .low), urgent = auto.add("Urgent", priority: .urgent)
    await auto.advance(120)
    t.check(low.stage == nil && urgent.stage == nil, "nothing happens without autopilot")
    auto.factory.updateSettings { ($0.autopilot, $0.maxParallel) = (true, 1) }
    await auto.advance(1)
    t.equal(urgent.stage, .fetching, "the most urgent goes first")
    await auto.advance(60)
    t.equal(low.stage, nil, "autopilot stays inside the limit")
    auto.factory.updateSettings { $0.maxParallel = 2 }
    await auto.advance(1)
    t.equal(low.stage, .fetching, "a higher limit lets the next one start")
    await auto.advance(3600)
    t.equal(auto.factory.lane(.todo).count, 0, "nobody makes up tickets")

    let picky = World()
    _ = await picky.building()
    let wanted = picky.add("For Grape", priority: .urgent, agentID: "grape"), open = picky.add("Anyone", priority: .low)
    picky.factory.updateSettings { $0.autopilot = true }
    await picky.advance(1)
    t.check(wanted.stage == nil && open.agentID == "peach", "autopilot respects the chosen agent")

    let rework = World()
    rework.factory.updateSettings { ($0.autopilot, $0.maxParallel) = (true, 1) }
    let back = await rework.reviewing()
    _ = await rework.building("In the way")
    rework.run(back).emit(.changesRequested("Again"))
    await rework.advance(World.step)
    t.equal(back.stage, .queued, "work from a review respects the limit")

    let odd = World()
    let running = await odd.building(), idle = odd.add("Idle")
    let runs = odd.runner.runs.count
    odd.factory.start(running.id)
    odd.factory.stop(idle.id)
    odd.factory.answer(running.id, "Yes")
    odd.factory.answer(running.id, isAllowed: true)
    odd.factory.start(idle.id, with: "biscuit")
    odd.factory.start("nothing")
    odd.factory.sendBack("nothing", notes: "Hello")
    odd.factory.sendBack(running.id, notes: "  \n")
    odd.factory.edit(running) { $0.agentID = "peach" }
    odd.factory.move(idle.id, to: .review)
    await odd.advance(5)
    t.check(odd.runner.runs.count == runs && idle.status == .todo && idle.stage == nil && running.agentID == "grape" && odd.run(running).answers.isEmpty,
            "what makes no sense changes nothing")
    t.check(odd.factory.refusal(idle.id, to: .review) != nil && odd.factory.refusal(idle.id, to: .working) == nil, "and the reason can be asked for")
    t.equal(odd.factory.createTicket(title: "For Mint", agentID: "mint").agentID, nil, "only workers can be chosen")
}

func stopTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building()
    let run = world.run(ticket)
    world.workshop.work(on: ticket.place!.branch, to: DiffSize(files: 1, additions: 9, deletions: 1))
    run.emit(.touchedFiles)
    run.emit(.session("s"))
    run.emit(.context(used: 90_000, window: 200_000))
    await world.advance(Rules.measure)
    run.emit(.compacting)
    let place = ticket.place
    world.factory.stop(ticket.id)
    t.check(run.isStopped && ticket.status == .todo && ticket.stage == nil, "stopping sends it back")
    t.check(ticket.additions == 9 && ticket.place == place && ticket.context == ContextUse(used: 90_000, window: 200_000), "with the work so far")
    t.equal(ticket.agentID, nil, "for anybody, because nobody was chosen")
    t.check(world.agent("grape").status == .idle, "and the agent goes home")
    run.emit(.stage(.testing, line: "Running tests", progress: 0.9))
    run.emit(.done("Too late"))
    await world.advance(60)
    t.check(ticket.status == .todo && ticket.stage == nil && world.workshop.count(.discard) == 0, "late events are ignored, and the work stays on disk")
    world.factory.start(ticket.id)
    await world.advance(World.step)
    t.check(world.run(ticket).job.place == place && world.run(ticket).job.ticket.sessionID == "s" && world.run(ticket).job.notes == Rules.carryOn, "started again it carries on in the same place and conversation")

    let auto = World()
    auto.factory.updateSettings { $0.autopilot = true }
    let stopped = await auto.building()
    auto.factory.stop(stopped.id)
    await auto.advance(600)
    t.check(stopped.status == .todo && stopped.stage == nil, "autopilot leaves it alone")
    let reopened = await auto.reopened()
    await reopened.advance(600)
    t.check(reopened.factory.parked == [stopped.id] && reopened.same(stopped).stage == nil, "after a restart too")
    reopened.factory.start(stopped.id)
    t.check(reopened.factory.parked.isEmpty && reopened.same(stopped).stage == .fetching, "until the user starts it")

    // An agent that was stopped may still write for a moment, so nobody touches its folder before it is gone
    for (name, count, change) in [
        ("saving", ScriptedWorkshop.Kind.commit, { $0.factory.move($1.id, to: .review) }), ("removing", .discard, { $0.factory.deleteTicket($1.id) }),
        ("starting again", .prepare, { $0.factory.stop($1.id); $0.factory.start($1.id) }),
    ] as [(String, ScriptedWorkshop.Kind, (World, Ticket) -> Void)] {
        let slow = World(), taken = await slow.building(), before = slow.workshop.count(count)
        slow.workshop.work(on: taken.place!.branch, to: DiffSize(files: 1, additions: 9, deletions: 1))
        slow.run(taken).isSlowToGo = true
        let last = slow.run(taken)
        change(slow, taken)
        await slow.advance(1)
        t.check(last.isStopped && slow.workshop.count(count) == before, "\(name) waits for the agent to be gone")
        last.isSlowToGo = false
        await slow.advance(World.step)
        t.equal(slow.workshop.count(count), before + 1, "\(name) goes on after that")
    }

    let peach = World()
    let meant = peach.add("For Peach", agentID: "peach")
    peach.factory.start(meant.id)
    peach.factory.stop(meant.id)
    t.equal(meant.agentID, "peach", "a stop on the way keeps the chosen agent")
    peach.factory.start(meant.id)
    await peach.advance(World.step)
    peach.factory.stop(meant.id)
    t.equal(meant.agentID, "peach", "and so does a stop at work")

    let queue = World()
    let sentBack = await queue.reviewing()
    queue.run(sentBack).emit(.changesRequested("Again"))
    queue.factory.stop(sentBack.id)
    t.check(sentBack.status == .todo && sentBack.additions == 40 && sentBack.place != nil && sentBack.agentID == "grape", "leaving the queue keeps finished work with its author")

    let again = World()
    let over = await again.merged()
    let old = over.pullRequest
    again.factory.move(over.id, to: .todo)
    t.check(over.additions == 0 && over.place == nil && over.pullRequest == nil && over.agentID == nil && old != nil, "what is merged starts over")
    again.factory.start(over.id)
    await again.advance(World.step)
    t.check(over.place?.branch == "jellyworks/jw-1-2-build-me" && over.place?.folder.lastPathComponent == "jw-1-2", "on a branch and in a folder of its own")

    let early = World()
    let fetched = early.add("Early")
    early.factory.start(fetched.id)
    early.factory.stop(fetched.id)
    await early.advance(10)
    t.check(fetched.stage == nil && early.runner.runs.isEmpty, "a run can be stopped before it starts")

    let review = World()
    let checked = await review.reviewing()
    review.factory.stop(checked.id)
    t.check(checked.status == .review && checked.stage == nil && review.need(checked) == .stopped, "a stopped review stays in review and waits for the user")
    await review.advance(3600)
    t.check(checked.stage == nil && review.agent("biscuit").status == .idle, "nobody starts it again behind the user's back")
    review.factory.start(checked.id)
    t.equal(checked.stage, .reviewing, "until the user does")

    let gone = World()
    let deleted = await gone.building()
    gone.workshop.work(on: deleted.place!.branch, to: DiffSize(files: 3, additions: 5, deletions: 0))
    gone.run(deleted).emit(.touchedFiles)
    await gone.advance(Rules.measure)
    let facts = gone.factory.whatDeletingMeans(deleted.id)
    t.check(facts.count == 2 && facts[0].contains("Grape is at work") && facts[1].contains("3 files") && facts[1].contains("jw-1"), "deleting work says what it means")
    gone.factory.deleteTicket(deleted.id)
    gone.run(deleted).emit(.done("Late"))
    await gone.settle()
    t.check(gone.run(deleted).isStopped && gone.factory.ticket(deleted.id) == nil, "deleting stops the run")
    t.check(gone.agent("grape").status == .idle && !gone.factory.activity.contains { $0.ticketID == deleted.id }, "and leaves nothing behind on the board")
    t.check(gone.workshop.discarded.isEmpty && gone.factory.activity.last!.text.contains("Kept the folder of JW-1"), "but the work that is nowhere else stays on disk, and the log says where")
    t.equal(gone.add("Next").key, "JW-2", "keys are never used twice")

    let safe = World()
    let published = await safe.ready()
    t.equal(safe.factory.whatDeletingMeans(published.id), ["Pull request #41 stays open on GitHub."], "what is published is safe")
    safe.factory.deleteTicket(published.id)
    await safe.settle()
    t.check(safe.workshop.discarded == [published.place?.branch ?? "jellyworks/jw-1-build-me"], "so its folder goes")
    t.equal(safe.workshop.requests.values.first?.state, .open, "and the pull request is left alone")
    let empty = safe.add("Empty")
    t.equal(safe.factory.whatDeletingMeans(empty.id), [], "an idle ticket has nothing to lose")
}

func dragTests(_ t: TestRun) async {
    let starts: [(String, (World) async -> Ticket)] = [
        ("an idle ticket", { $0.add("Plain") }),
        ("a ticket being fetched", { world in
            let ticket = world.add("Fetched")
            world.factory.start(ticket.id)
            return ticket
        }),
        ("a running build", { await $0.building() }),
        ("a waiting build", { world in
            let ticket = await world.building()
            world.run(ticket).emit(.question(Question(text: "Ok?", options: ["Yes", "No"])))
            return ticket
        }),
        ("a queued ticket", { world in
            _ = (await world.building("One"), await world.building("Two"))
            let ticket = world.add("Three")
            world.factory.start(ticket.id)
            return ticket
        }),
        ("work that is being saved", { world in
            let ticket = await world.building()
            world.workshop.holding = [.commit]
            world.finish(ticket)
            await world.settle()
            world.workshop.holding = []
            return ticket
        }),
        ("a card being carried to review", { await $0.delivered() }),
        ("a running review", { await $0.reviewing() }),
        ("a pull request being opened", { world in
            let ticket = await world.reviewing()
            world.workshop.holding = [.publish]
            world.run(ticket).emit(.done("Fine"))
            await world.settle()
            world.workshop.holding = []
            return ticket
        }),
        ("a ready ticket", { await $0.ready() }),
        ("a ticket without a change", { world in
            let ticket = await world.building()
            world.run(ticket).emit(.done("Nothing to do"))
            await world.settle()
            return ticket
        }),
        ("a merged ticket", { await $0.merged() }),
    ]
    for (name, start) in starts {
        for target in TicketStatus.allCases {
            let world = World()
            let ticket = await start(world)
            let origin = ticket.status, merges = world.workshop.merged.count
            let isAllowed = world.factory.refusal(ticket.id, to: target) == nil
            let isLive = [.planning, .waiting, .reviewing].contains(ticket.stage) && world.factory.runs[ticket.id]?.handle != nil
            let stale = world.runner.runs.filter { $0.job.ticket === ticket }
            world.moves = []
            world.factory.move(ticket.id, to: target)
            let label = "\(name) to \(target)"
            t.equal(isAllowed, origin == target || target == .todo || target == .working || (target == .review && ticket.place != nil && origin != .merged), "\(label) is allowed or not")
            t.equal(ticket.status, isAllowed ? target : origin, label)
            t.equal(problems(in: world), [], label)
            if !isAllowed {
                t.equal(world.moves, [], "\(label) does nothing")
            } else if origin != target {
                t.equal(world.moves, [.willMove(ticket.id, target, .user), .didChange], "\(label) is reported once")
                if isLive { t.check(stale.last!.isStopped, "\(label) stops the run") }
                let (stage, line) = (ticket.stage, ticket.statusLine)
                for run in stale { run.emit(.failed("Late")) }
                t.check(ticket.status == target && ticket.stage == stage && ticket.statusLine == line, "\(label) ignores the old run")
            }
            for kind in ScriptedWorkshop.Kind.allCases { world.workshop.release(kind) }
            await world.advance(10 * World.step)
            t.equal(problems(in: world), [], "\(label), later")
            t.equal(world.workshop.merged.count, merges, "\(label) merges nothing")
            t.check(world.workshop.opened.values.allSatisfy { $0 == 1 }, "\(label) opens no second pull request")
        }
    }

    let world = World()
    let dropped = world.add("Drop me")
    world.factory.move(dropped.id, to: .working)
    t.check(dropped.stage == .fetching && dropped.agentID == "grape", "a drop on Working starts a run")
    await world.advance(World.step)
    t.check(world.run(dropped).job.kind == .build, "that really runs")
    let other = await world.building("Other")
    world.factory.move(dropped.id, to: .working, before: other.id)
    t.check(world.titles(.working) == ["Drop me", "Other"] && !world.run(dropped).isStopped, "reordering keeps the run")

    let author = World()
    let reviewed = await author.ready()
    let busy = author.add("Busy", agentID: "grape")
    author.factory.start(busy.id)
    author.factory.move(reviewed.id, to: .working)
    t.equal(reviewed.agentID, "peach", "someone else takes it when the author is busy")
    await author.advance(World.step)
    t.check(author.run(reviewed).job.notes == Rules.movedBack && author.run(reviewed).job.ticket.sessionID != nil, "in the same conversation, and it is told why")

    let asked = World()
    let early = await asked.building()
    asked.workshop.work(on: early.place!.branch, to: DiffSize(files: 1, additions: 1, deletions: 0))
    asked.factory.move(early.id, to: .review)
    await asked.advance(World.step * 2)
    t.check(asked.workshop.messages.count == 1 && asked.run(early).job.kind == .review, "a drop on In review saves the work so far and asks for a review")
}

func agentTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building()
    t.check(world.factory.deleteAgent("grape"), "a worker can be deleted")
    t.check(world.run(ticket).isStopped && ticket.status == .todo && ticket.agentID == nil, "its ticket goes back to To do")

    let review = World()
    let checked = await review.reviewing()
    review.factory.deleteAgent("biscuit")
    t.check(checked.status == .review && checked.stage == .checks && checked.reviewerID == nil, "without a reviewer the ticket waits in review")
    let pebble = review.factory.createAgent(name: "Pebble", role: .reviewer, look: World.look)
    t.check(checked.stage == .reviewing && checked.reviewerID == pebble.id, "and the next reviewer takes it")
    review.factory.edit(pebble) { $0.role = .worker }
    t.equal(checked.statusLine, Rules.noReviewerLine, "and it says so when nobody reviews")
    review.factory.updateSettings { $0.running = false }
    review.factory.edit(pebble) { $0.role = .reviewer }
    t.equal(checked.statusLine, Rules.pausedLine, "until somebody does, and then that it is paused")
    review.factory.updateSettings { $0.running = true }
    t.equal(checked.stage, .reviewing, "and after the pause it is reviewed")

    let waiting = World()
    _ = await waiting.building()
    let queued = waiting.add("For Grape", agentID: "grape")
    waiting.factory.start(queued.id)
    waiting.factory.deleteAgent("grape")
    t.check(queued.stage == .fetching && queued.agentID == "peach", "tickets that waited for a deleted agent are free")

    let lead = World()
    t.check(!lead.factory.deleteAgent("mint"), "the last lead cannot be deleted")
    lead.factory.edit(lead.agent("mint")) { $0.role = .worker }
    t.equal(lead.agent("mint").role, .lead, "or given another role")
    lead.factory.edit(lead.agent("peach")) { $0.role = .lead }
    t.check(lead.factory.deleteAgent("mint") && lead.agent("peach").activity == "Running the floor", "unless there is another")

    let role = World()
    let built = await role.building()
    role.factory.edit(role.agent("grape")) { ($0.name, $0.look.shape) = ("Plum", .cube) }
    t.check(built.stage == .planning && !role.run(built).isStopped, "a new look does not stop the run")
    role.factory.edit(role.agent("grape")) { $0.role = .reviewer }
    t.check(built.status == .todo && role.agent("grape").activity == "Next review", "a new role does")

    let carrying = World()
    let card = await carrying.ready()
    carrying.sayYes(to: card)
    await carrying.settle()
    let second = carrying.factory.createAgent(name: "Second", role: .lead, look: World.look)
    carrying.factory.deleteAgent("mint")
    t.check(card.status == .review && carrying.agent(second.id).ticketID == card.id, "another lead takes over a carry")
    await carrying.advance(World.step)
    t.equal(card.status, .merged, "and finishes it")
}

func orderTests(_ t: TestRun) async {
    let world = World()
    let (a, _, c) = (world.add("A"), world.add("B"), world.add("C"))
    world.moves = []
    world.factory.move(c.id, to: .todo, before: a.id)
    t.equal(world.titles(.todo), ["C", "A", "B"], "before another")
    t.equal(world.moves, [.didChange], "reordering is not a lane change")
    world.factory.move(a.id, to: .todo)
    t.equal(world.titles(.todo), ["C", "B", "A"], "to the end")
    world.factory.move(a.id, to: .todo, before: a.id)
    t.equal(world.titles(.todo), ["C", "B", "A"], "before itself changes nothing")

    // As many merged tickets as fit, and then three real ones
    let full = World(seed: { now in
        var seed = World.small(now)
        seed.lanes[.merged] = (0..<Rules.mergedLimit).map {
            let ticket = Ticket(key: "JW-\($0 + 1)", title: "Seeded \($0)", status: .merged)
            ticket.mergedAt = now - Double($0)
            return ticket
        }
        seed.nextNumber = 1000
        return seed
    })
    var last: [Ticket] = []
    let oldest = full.factory.lane(.merged).last!
    for title in ["X", "Y", "Z"] {
        let ticket = await full.building(title)
        full.finish(ticket)
        await full.advance(World.step * 2)
        full.run(ticket).emit(.done("Fine"))
        await full.advance(World.step)
        full.sayYes(to: ticket)
        await full.advance(World.step * 3)
        last.append(ticket)
    }
    t.equal(Array(full.titles(.merged).prefix(3)), ["Z", "Y", "X"], "the newest merge is first")
    t.equal(full.factory.lane(.merged).count, Rules.mergedLimit, "old merges leave the board")
    t.equal(full.factory.mergedTotal, Rules.mergedLimit + 3, "but still count")
    t.check(full.factory.ticket(oldest.id) == nil, "and are no longer in memory")
}

func brainTests(_ t: TestRun) async {
    let world = World()
    let ticket = world.add("Think")
    world.factory.updateSettings { $0.brain = Brain(model: .sonnet, thinking: .low, compactAt: 0.7) }
    t.equal(world.factory.brain(for: ticket), Brain(model: .sonnet, thinking: .low, compactAt: 0.7), "the app default comes last")
    world.factory.start(ticket.id)
    await world.advance(World.step)
    let run = world.run(ticket)
    t.equal(run.job.brain.model, .sonnet, "the run gets the resolved choice")

    world.factory.edit(world.agent("grape")) { $0.brain = BrainOverride(model: .opus, thinking: .high) }
    t.equal(run.brains.last, Brain(model: .opus, thinking: .high, compactAt: 0.7), "the agent is over the app, also mid run")
    world.factory.edit(ticket) { $0.brain.model = .haiku }
    t.equal(run.brains.last, Brain(model: .haiku, thinking: .high, compactAt: 0.7), "the ticket is over the agent, field by field")
    world.factory.updateSettings { $0.brain.model = .fable }
    t.equal(run.brains.count, 2, "a default that is overridden tells nobody")
    world.factory.updateSettings { $0.brain.compactAt = nil }
    t.check(run.brains.count == 3 && run.brains.last?.compactAt == nil, "auto compact can be switched off mid run")
    world.factory.updateSettings { $0.brain.compactAt = 0.01 }
    t.equal(world.factory.settings.brain.compactAt, Rules.compactRange.lowerBound, "auto compact cannot be set so low that it never ends")
    world.factory.edit(ticket) { $0.title = "Think again" }
    t.equal(run.brains.count, 4, "other edits do not touch the run")

    run.emit(.context(used: 152_000, window: 200_000))
    world.factory.compact(ticket.id)
    t.equal(run.compactions, 1, "compact reaches the run")
    run.emit(.compacting)
    t.check(ticket.context?.isCompacting == true && ticket.statusLine == Rules.compactingLine, "compacting shows")
    world.factory.compact(ticket.id)
    t.equal(run.compactions, 1, "asking twice does nothing")
    run.emit(.compacted(before: 152_000, after: 31_000))
    t.equal(ticket.context, ContextUse(used: 31_000, window: 200_000, compactions: 1), "the ticket shows the new size")
    t.equal(ticket.statusLine, "Planning", "and the old status line")
    t.equal(world.texts(ticket).last, "Compacted 152k to 31k tokens", "and the log says so")

    let review = World()
    let checked = review.add("Check")
    review.factory.edit(review.agent("biscuit")) { $0.brain.model = .haiku }
    review.factory.start(checked.id)
    await review.advance(World.step)
    review.finish(checked)
    await review.advance(World.step * 2)
    t.check(review.run(checked).job.brain.model == .haiku && review.factory.brain(for: checked).model == .haiku, "a review uses the reviewer's model")
}

func observationTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building()
    let count = Counter()
    func watch(_ name: String, _ read: @escaping () -> Void) {
        withObservationTracking(read) { MainActor.assumeIsolated { count.changes.append(name) } }
    }
    for lane in TicketStatus.allCases { watch(lane.rawValue) { _ = world.factory.lane(lane).count } }
    watch("agents") { _ = world.factory.agents.count }
    watch("line") { _ = ticket.statusLine }
    watch("title") { _ = ticket.title }
    world.run(ticket).emit(.stage(.editing, line: "Editing a.ts", progress: 0.3))
    t.equal(count.changes, ["line"], "a status tick changes one line")
    count.changes = []
    _ = world.add("Another")
    t.equal(count.changes, ["todo"], "a new ticket changes one lane")
    count.changes = []
    world.finish(ticket)
    await world.settle()
    t.equal(Set(count.changes), ["working", "review"], "a move changes the two lanes it is about")
    count.changes = []
    let two = World()
    let ready = await two.ready(), other = await two.building("Unrelated")
    watch("need") { _ = two.factory.need(of: ready) }
    watch("other") { _ = two.factory.need(of: other) }
    two.factory.move(ready.id, to: .todo)
    t.check(count.changes.contains("need") && !count.changes.contains("other"), "what a ticket needs is observed per ticket")
}

private final class Counter { var changes: [String] = [] }
