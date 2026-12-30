import Foundation

// The user's own review, and tickets that have to catch up with their base.

func approveTests(_ t: TestRun) async {
    let situations: [(String, (World) async -> Ticket)] = [
        ("after three rounds", { world in
            let ticket = await world.reviewing()
            for round in 1...3 {
                world.run(ticket).emit(.changesRequested("Point \(round)"))
                guard round < 3 else { break }
                await world.advance(World.step * 2)
                world.finish(ticket, DiffSize(files: 2, additions: 40 + round, deletions: 4))
                await world.advance(World.step * 2)
            }
            return ticket
        }),
        ("without a reviewer", { world in
            world.factory.deleteAgent("biscuit")
            return await world.reviewing()
        }),
        ("while the reviewer is on its way", { world in
            let ticket = await world.delivered()
            await world.advance(World.step)
            return ticket
        }),
        ("while the reviewer reads", { await $0.reviewing() }),
        ("while the reviewer asks something", { world in
            let ticket = await world.reviewing()
            world.run(ticket).emit(.question(Question(text: "Ok?", options: ["Yes"])))
            return ticket
        }),
        ("after a stopped review", { world in
            let ticket = await world.reviewing()
            world.factory.stop(ticket.id)
            return ticket
        }),
        ("after reviews that failed", { world in
            let ticket = await world.reviewing()
            for pause in Rules.breaks + [0] {
                world.run(ticket).emit(.failed("Crashed"))
                await world.advance(pause + World.step)
            }
            return ticket
        }),
        ("while the plan's limit is reached", { world in
            let ticket = await world.reviewing()
            world.run(ticket).emit(.limited(until: nil))
            return ticket
        }),
        ("while the floor is paused", { world in
            let ticket = await world.building()
            world.factory.updateSettings { $0.running = false }
            world.finish(ticket)
            await world.advance(World.step * 2)
            return ticket
        }),
    ]
    for (name, setup) in situations {
        for gitHub in ["sample/sample", nil] {
            let world = World(gitHub: gitHub)
            let ticket = await setup(world), label = "\(name), \(gitHub == nil ? "no GitHub" : "GitHub")"
            let runs = world.runner.runs.count
            t.check(ticket.status == .review && world.factory.canApprove(ticket) && world.factory.mergeRequest(for: ticket.id) == nil, "\(label): the user can approve it")
            world.factory.approve(ticket.id)
            t.equal(problems(in: world), [], "\(label): sound")
            await world.advance(World.step)
            t.check(world.need(ticket) == .merge && ticket.stage == .approved && ticket.question == nil && ticket.reviewerID == nil, "\(label): then it is ready")
            t.equal(world.workshop.count(.publish), gitHub == nil ? 0 : 1, "\(label): published once, if there is GitHub")
            t.equal(ticket.pullRequest?.head, gitHub == nil ? nil : world.factory.flow(ticket).head, "\(label): with the newest commit")
            t.check(world.factory.agent("biscuit").map { $0.status == .idle } ?? true, "\(label): the reviewer is free")
            t.check(!world.factory.canApprove(ticket) && world.factory.flow(ticket).notes == nil, "\(label): once is enough")
            world.factory.approve(ticket.id)
            world.factory.updateSettings { ($0.running, $0.autopilot) = (true, true) }
            let later = await world.reopened()
            await later.advance(3600)
            t.check(later.workshop.count(.merge) == 0 && later.workshop.merged.isEmpty && later.same(ticket).status == .review, "\(label): approving never merges")
            t.equal(world.runner.runs.count, runs, "\(label): and nobody reviews it again")
        }
    }

    // Not before there is something saved and checked
    let early = World(check: "make")
    let ticket = early.add("Early")
    t.check(!early.factory.canApprove(ticket), "nothing to approve in To do")
    early.factory.start(ticket.id)
    await early.advance(World.step)
    t.check(!early.factory.canApprove(ticket), "nor while it is worked on")
    early.finish(ticket)
    early.workshop.holding = [.check]
    early.factory.move(ticket.id, to: .review)
    await early.settle()
    t.check(ticket.status == .review && !early.factory.canApprove(ticket), "nor before the check is through")
    early.factory.approve(ticket.id)
    early.workshop.holding = []
    early.workshop.release(.check)
    await early.settle()
    t.check(early.workshop.count(.publish) == 0 && ticket.stage != .approved, "asking too soon does nothing")
    early.factory.approve("nothing")

    // An approval is for what was read, not for what comes later
    for isDragged in [false, true] {
        for gitHub in ["sample/sample", nil] {
            let again = World(gitHub: gitHub), label = "sent back and \(isDragged ? "dragged to In review" : "finished"), \(gitHub == nil ? "no GitHub" : "GitHub")"
            let sent = await again.ready()
            again.factory.sendBack(sent.id, notes: "More")
            await again.advance(World.step)
            again.workshop.work(on: sent.place!.branch, to: DiffSize(files: 2, additions: 60, deletions: 4))
            if isDragged { again.factory.move(sent.id, to: .review) } else { again.finish(sent, DiffSize(files: 2, additions: 60, deletions: 4)) }
            await again.advance(World.step * 2)
            t.check(sent.stage == .reviewing && again.need(sent) == nil && again.factory.canApprove(sent), "\(label): it needs a new review")
            t.check(again.workshop.count(.publish) == (gitHub == nil ? 0 : 1) && again.factory.mergeRequest(for: sent.id) == nil, "\(label): and is not pushed or merged before that")
        }
    }
}

func updateTests(_ t: TestRun) async {
    // Without conflicts: by itself when GitHub reports one, checked and published again, and ready
    let world = World(check: "make")
    let ticket = await world.ready()
    let branch = ticket.place!.branch
    world.workshop.holding = [.update]
    world.workshop.onGitHub(branch) { $0.isMergeable = false }
    await world.advance(Rules.poll)
    t.check(ticket.stage == .checks && ticket.statusLine == "Bringing it up to date with main" && world.need(ticket) == nil, "a conflict on GitHub is worked on at once")
    t.equal(world.factory.mergeRefusal(for: ticket.id), "It is being brought up to date with main.", "and it cannot be merged meanwhile")
    t.check(!world.factory.canBringUpToDate(ticket) && !world.factory.canApprove(ticket), "nor asked for again")
    world.workshop.holding = [.check]
    world.workshop.release(.update)
    await world.settle()
    t.equal(ticket.statusLine, "Running make", "then the check runs again")
    world.workshop.holding = [.publish]
    world.workshop.release(.check)
    await world.settle()
    t.equal(world.factory.mergeRefusal(for: ticket.id), "Its pull request is being updated.", "then it is pushed")
    world.workshop.holding = []
    world.workshop.release(.publish)
    await world.settle()
    t.check(world.need(ticket) == .merge && ticket.place?.baseCommit == "base-1", "ready again, measured against the newer base")
    t.check(ticket.pullRequest?.head == "commit-2" && world.factory.mergeRequest(for: ticket.id)?.head == "commit-2", "with the new commit in the dialog")
    t.check(world.workshop.opened == [branch: 1] && world.runner.runs.count == 2, "in the same pull request, without an agent")
    t.equal(problems(in: world), [], "sound")

    // GitHub can be slow to notice. The app does not go round in circles
    world.workshop.onGitHub(branch) { $0.isMergeable = false }
    await world.advance(3600)
    t.check(world.workshop.count(.update) == 1 && world.need(ticket) == .conflict, "a conflict that stays is the user's")
    t.check(world.factory.canBringUpToDate(ticket), "who can try again")
    world.workshop.onGitHub(branch) { $0.isMergeable = true }
    await world.advance(Rules.poll)
    world.workshop.onGitHub(branch) { $0.isMergeable = false }
    await world.advance(Rules.poll)
    t.check(world.workshop.count(.update) == 2 && world.need(ticket) == .merge, "a new conflict later is worked on again")

    // The user asks, and there are conflicts
    let clash = World(check: "make")
    let hard = await clash.ready()
    clash.workshop.conflicts = [["a.ts", "b.ts"]]
    clash.moves = []
    clash.factory.bringUpToDate(hard.id)
    await clash.settle()
    t.check(hard.status == .working && hard.agentID == "grape" && clash.moves.contains(.willMove(hard.id, .working, .system)), "with conflicts it goes back to its worker")
    await clash.advance(World.step)
    let notes = clash.run(hard).job.notes ?? ""
    t.check(notes.contains("- a.ts\n- b.ts") && notes.hasPrefix("main has moved on"), "who hears which files")
    // Not left to the refusal of the next commit, which only knows files with markers in them
    t.check(clash.workshop.count(.commit) == 1 && clash.factory.flow(hard).checkFailures == 0, "before anybody tries to commit them")
    t.check(clash.run(hard).job.kind == .build && clash.run(hard).job.ticket.sessionID == "session-of-JW-1" && clash.run(hard).job.place.baseCommit == "base-1", "in the same conversation")
    clash.workshop.sloppiness = 1
    clash.finish(hard, DiffSize(files: 2, additions: 41, deletions: 4))
    await clash.settle()
    t.check(hard.status == .working && hard.stage == .planning && clash.run(hard).job.notes!.contains("still conflict markers"), "with markers left it goes straight back")
    t.equal(clash.workshop.messages.count, 1, "and nothing is committed")
    clash.finish(hard, DiffSize(files: 2, additions: 42, deletions: 4))
    await clash.settle()
    t.check(hard.status == .review && hard.stage == .checks && clash.workshop.count(.check) == 2, "put right, it is checked")
    await clash.advance(World.step * 2)
    t.check(clash.run(hard).job.kind == .review && clash.workshop.count(.publish) == 1, "and reviewed again before anything is pushed")
    clash.run(hard).emit(.done("Fine"))
    await clash.settle()
    t.check(clash.need(hard) == .merge && clash.workshop.opened == [hard.place!.branch: 1], "then it is ready, in the same pull request")

    // A worker that never gets it right
    let sloppy = World()
    let messy = await sloppy.ready()
    sloppy.workshop.conflicts = [["a.ts"]]
    sloppy.workshop.sloppiness = 9
    sloppy.factory.bringUpToDate(messy.id)
    await sloppy.advance(World.step)
    for _ in 0..<3 {
        sloppy.finish(messy)
        await sloppy.settle()
    }
    t.check(sloppy.need(messy) == .failed("Still has conflicts with main in a.ts.") && messy.status == .working, "after three times the user is asked")
    sloppy.factory.move(messy.id, to: .review)
    await sloppy.settle()
    t.check(messy.status == .working && sloppy.workshop.count(.publish) == 1, "a drag to In review does not get around it")
    t.equal(problems(in: sloppy), [], "sound")

    // A check that fails after a clean merge
    let broken = World(check: "make")
    let fits = await broken.ready()
    broken.workshop.checks = [CheckResult(passed: false, tail: "does not fit")]
    broken.factory.bringUpToDate(fits.id)
    await broken.advance(World.step)
    t.check(broken.run(fits).job.kind == .build && broken.run(fits).job.notes!.contains("after the newest main was merged") && broken.run(fits).job.notes!.contains("does not fit"), "a failed check goes to the worker")
    broken.finish(fits, DiffSize(files: 3, additions: 50, deletions: 4))
    await broken.advance(World.step * 2)
    t.equal(broken.run(fits).job.kind, .review, "and what it changes is reviewed")

    // Without GitHub, and when it goes wrong
    let local = World(gitHub: nil)
    let here = await local.ready()
    local.workshop.failures[.update] = ["No network"]
    local.factory.bringUpToDate(here.id)
    await local.settle()
    t.equal(here.statusLine, "Could not bring it up to date: No network. Tries again soon.", "a failure is tried again")
    t.equal(problems(in: local), [], "sound meanwhile")
    await local.advance(Rules.breaks[0])
    t.check(local.need(here) == .merge && local.factory.mergeRequest(for: here.id)?.head == "commit-2" && local.runner.runs.count == 2, "and then it is ready, without a pull request")

    // When it makes no sense
    let none = World()
    let busy = await none.reviewing()
    none.factory.bringUpToDate(busy.id)
    await none.settle()
    t.check(!none.factory.canBringUpToDate(busy) && none.workshop.count(.update) == 0, "not before it is ready")
    none.run(busy).emit(.done("Fine"))
    await none.settle()
    none.workshop.strangers = [busy.place!.branch]
    none.workshop.onGitHub(busy.place!.branch) { ($0.head, $0.isMergeable) = ("somebody-else", false) }
    await none.advance(Rules.poll)
    t.check(none.workshop.count(.update) == 1 && busy.status == .review && none.need(busy) == nil && !none.factory.flow(busy).isApproved,
            "what somebody else pushed is merged into it, and then reviewed")
    await none.advance(World.step * 2)
    none.run(busy).emit(.done("Fine too"))
    await none.advance(World.step)
    t.check(none.need(busy) == .merge && none.workshop.opened == [busy.place!.branch: 1], "after that it is ready again, with the same pull request")
    let paused = World()
    let still = await paused.ready()
    paused.factory.updateSettings { $0.running = false }
    paused.workshop.onGitHub(still.place!.branch) { $0.isMergeable = false }
    await paused.advance(Rules.poll)
    t.check(paused.need(still) == .conflict && paused.workshop.count(.update) == 0, "a pause begins nothing by itself")
    paused.factory.updateSettings { $0.running = true }
    await paused.settle()
    t.equal(paused.need(still), .merge, "until it is over")

    // Late answers, a quit and a crash
    let changes: [(String, (World, Ticket) -> Void)] = [
        ("deleted", { $0.factory.deleteTicket($1.id) }),
        ("dragged to To do", { $0.factory.move($1.id, to: .todo) }),
        ("stopped", { $0.factory.stop($1.id) }),
        ("sent back", { $0.factory.sendBack($1.id, notes: "Different") }),
        ("merged on GitHub", { world, ticket in
            world.workshop.onGitHub(ticket.place!.branch) { $0.state = .merged }
            world.factory.checkGitHub()
        }),
    ]
    for (name, change) in changes {
        for conflicts in [[], ["a.ts"]] {
            let late = World(), label = "\(name) meanwhile, \(conflicts.isEmpty ? "no conflicts" : "conflicts")"
            let ticket = await late.ready()
            late.workshop.conflicts = [conflicts]
            late.workshop.holding = [.update]
            late.factory.bringUpToDate(ticket.id)
            await late.settle()
            change(late, ticket)
            for _ in 0..<50 { await Task.yield() }
            let (status, need) = (ticket.status, late.need(ticket)), pushes = late.workshop.count(.publish)
            late.workshop.holding = []
            late.workshop.release(.update)
            await late.settle()
            t.check(ticket.status == status && late.need(ticket) == need && late.workshop.count(.publish) == pushes, "\(label): the answer changes nothing")
            await late.advance(World.step * 4)
            t.equal(problems(in: late), [], "\(label): sound")
            t.check(late.workshop.merged.isEmpty && (name != "merged on GitHub" || ticket.status == .merged), "\(label): and the app merges nothing")
        }
    }
    for conflicts in [[], ["a.ts"]] {
        for isCrash in [false, true] {
            let before = World(), label = "\(isCrash ? "a crash" : "a quit") meanwhile, \(conflicts.isEmpty ? "no conflicts" : "conflicts")"
            let old = await before.ready()
            before.workshop.conflicts = [conflicts]
            before.workshop.holding = [.update]
            before.factory.bringUpToDate(old.id)
            await before.settle()
            before.factory.flush()
            if isCrash { before.factory.isClosed = true }
            async let closing: Void = before.factory.close()
            await Task.yield()
            before.workshop.holding = []
            before.workshop.release(.update)
            await closing
            // After a real crash nothing of it goes on
            await before.settle()
            let after = World(folder: before.folder, workshop: before.workshop, clock: before.clock)
            let ticket = after.same(old)
            await after.advance(World.step)
            if conflicts.isEmpty {
                t.check(after.need(ticket) == .merge && after.runner.runs.isEmpty, "\(label): it is ready the next time")
            } else {
                t.check(ticket.status == .working && after.run(ticket).job.notes!.contains("- a.ts"), "\(label): the worker hears about them the next time")
            }
            t.equal(problems(in: after), [], "\(label): sound")
            t.check(after.workshop.opened == [ticket.place!.branch: 1] && after.workshop.merged.isEmpty, "\(label): one pull request, nothing merged")
        }
    }
}
