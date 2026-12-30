import Foundation

// What happens to a ticket between and after its runs.

func questionTests(_ t: TestRun) async {
    let world = World()
    let asked = await world.building()
    let run = world.run(asked)
    run.emit(.stage(.editing, line: "Editing a.ts", progress: 0.3))
    run.emit(.question(Question(text: "Both?", options: ["Yes", "No"])))
    t.check(asked.stage == .waiting && world.agent("grape").status == .waiting, "a question makes it wait")
    t.equal(world.factory.waitingForUser.map(\.id), [asked.id], "and it is listed for the user")
    await world.advance(24 * 3600)
    t.check(asked.stage == .waiting && run.answers.isEmpty, "for as long as it takes")
    world.factory.answer(asked.id, isAllowed: true)
    t.check(run.answers.isEmpty && asked.stage == .waiting, "allowing makes no sense for an ordinary question")
    world.factory.answer(asked.id, "Yes")
    t.equal(run.answers, [.text("Yes")], "the answer reaches the run")
    t.check(asked.stage == .editing && asked.question == nil && world.agent("grape").status == .working, "and it carries on")
    world.factory.answer(asked.id, "Again")
    t.equal(run.answers.count, 1, "an answer without a question is ignored")

    let permission = Question(text: "Run this?", options: [], permission: .init(subject: "brew install jq"))
    run.emit(.question(permission))
    t.check(world.texts(asked).last!.contains("brew install jq"), "the log has the exact command")
    world.factory.answer(asked.id, isAllowed: true)
    run.emit(.question(permission))
    world.factory.answer(asked.id, isAllowed: false)
    run.emit(.question(permission))
    world.factory.answer(asked.id, "yes, but use the version we have")
    t.equal(run.answers, [.text("Yes"), .allow, .deny, .deny], "typing something is never a yes to a permission")
    t.equal(run.told, ["yes, but use the version we have"], "but the agent hears it")

    let review = World()
    let checked = await review.reviewing()
    review.run(checked).emit(.question(permission))
    t.equal(problems(in: review), [], "a reviewer can ask too")
    review.factory.answer(checked.id, isAllowed: false)
    t.equal(checked.stage, .reviewing, "and goes on reviewing")

    // Notes from the user, in every situation
    world.factory.sendBack(asked.id, notes: "Keep the old name")
    t.check(run.told.last == "Keep the old name" && !run.isStopped, "an agent at work hears notes without being stopped")

    review.factory.sendBack(checked.id, notes: "Also cover the empty list")
    t.check(checked.status == .working && checked.stage == .fetching && review.run(checked).isStopped, "during a review the ticket goes back to a worker")
    await review.advance(World.step)
    let second = review.run(checked)
    t.check(second.job.kind == .build && second.job.notes == "The user says: Also cover the empty list", "who gets the notes")
    t.equal(second.job.ticket.sessionID, "session-of-JW-1", "in the same conversation")

    let ready = World()
    let done = await ready.ready()
    ready.factory.sendBack(done.id, notes: "One more thing")
    await ready.advance(World.step)
    ready.run(done).emit(.failed("Broken pipe"))
    await ready.advance(Rules.breaks[0] + World.step)
    t.check(ready.run(done).job.notes!.contains("One more thing"), "notes are not lost when the run fails")
    ready.finish(done, DiffSize(files: 2, additions: 44, deletions: 4))
    await ready.advance(World.step * 2)
    ready.run(done).emit(.done("Fine now"))
    await ready.advance(World.step)
    t.check(ready.workshop.opened == [done.place!.branch: 1] && ready.workshop.count(.publish) == 2, "the pull request that is there gets the new work")
    t.check(done.stage == .approved && done.pullRequest?.head == "commit-2" && ready.factory.mergeRequest(for: done.id)?.head == "commit-2", "and is ready again")
    let merged = World()
    let over = await merged.merged()
    merged.factory.sendBack(over.id, notes: "Too late")
    t.equal(over.status, .merged, "what is merged cannot be sent back")

    let edited = World()
    let changed = await edited.reviewing()
    edited.factory.edit(changed) { $0.details = "It should be blue." }
    edited.run(changed).emit(.changesRequested("Not blue"))
    await edited.advance(World.step * 2)
    let notes = edited.run(changed).job.notes ?? ""
    t.check(notes.contains("The ticket was changed") && notes.contains("It should be blue.") && notes.contains("Not blue"), "a worker who comes back hears that the ticket was changed")
}

func stepTests(_ t: TestRun) async {
    let world = World(check: "pnpm test")
    let ticket = await world.building()
    world.workshop.checks = [CheckResult(passed: false, tail: "1 test failed: scroll")]
    world.workshop.holding = [.commit, .check]
    world.finish(ticket)
    await world.settle()
    t.check(ticket.statusLine == Rules.savingLine && world.agent("grape").activity == Rules.savingLine, "first the work is saved")
    world.workshop.release(.commit)
    await world.settle()
    t.check(ticket.stage == .testing && ticket.statusLine == "Running pnpm test" && ticket.status == .working, "then the check runs, with the worker still there")
    world.workshop.holding = []
    world.workshop.release(.check)
    await world.settle()
    t.check(ticket.status == .working && ticket.stage == .planning && world.agent("grape").ticketID == ticket.id, "a failed check goes straight back to the worker")
    let again = world.run(ticket)
    t.check(again.job.notes!.contains("1 test failed: scroll") && again.job.ticket.sessionID == "session-of-JW-1", "with the output, in the same conversation")
    world.finish(ticket, DiffSize(files: 2, additions: 41, deletions: 4))
    await world.settle()
    t.check(ticket.status == .review && world.texts(ticket).contains("pnpm test passed"), "a good one goes on to review")
    t.equal(world.workshop.messages, ["Build me", "Build me: more changes"], "each round is a commit")

    let stubborn = World(check: "make")
    let bad = await stubborn.building()
    stubborn.workshop.checks = Array(repeating: CheckResult(passed: false, tail: "no rule"), count: 3)
    for _ in 0..<3 {
        stubborn.finish(bad)
        await stubborn.settle()
    }
    t.check(stubborn.need(bad) == .checkFails("no rule") && bad.status == .working && bad.stage == nil, "after three failed checks the user is asked")
    t.check(stubborn.agent("grape").status == .idle && stubborn.runner.runs.count == 3, "and nobody works on it")
    t.equal(problems(in: stubborn), [], "in a sound state")
    stubborn.factory.start(bad.id)
    await stubborn.advance(World.step)
    t.check(stubborn.run(bad).job.notes!.contains("no rule"), "started again, the worker still knows what failed")

    let blank = World(check: "  ")
    let unchecked = await blank.delivered()
    t.check(unchecked.status == .review && blank.workshop.count(.check) == 0, "an empty check command runs nothing")

    let none = World()
    let same = await none.building()
    none.run(same).emit(.session("s"))
    none.run(same).emit(.done("The button is blue already."))
    await none.settle()
    t.check(same.status == .working && same.stage == nil && none.need(same) == .noChange("The button is blue already."), "without a change the ticket waits with the agent's words")
    t.check(none.agent("grape").status == .idle && none.workshop.count(.publish) == 0, "and nothing is published")
    none.factory.sendBack(same.id, notes: "On the other page")
    await none.advance(World.step)
    t.check(none.run(same).job.notes == "The user says: On the other page" && none.need(same) == nil, "until the user says more")

    let rounds = World()
    let argued = await rounds.reviewing()
    for round in 1...3 {
        rounds.run(argued).emit(.changesRequested("Point \(round)"))
        if round == 1 {
            t.check(argued.status == .working && argued.stage == .queued && argued.agentID == "grape", "changes go back to the same worker")
            t.check(rounds.moves.contains(.willMove(argued.id, .working, .agent("biscuit"))), "the reviewer carried it back")
        }
        guard round < 3 else { break }
        await rounds.advance(World.step * 2)
        t.check(rounds.run(argued).job.kind == .build && rounds.run(argued).job.notes!.contains("Point \(round)"), "with the notes of round \(round)")
        rounds.finish(argued, DiffSize(files: 2, additions: 40 + round, deletions: 4))
        await rounds.advance(World.step * 2)
    }
    t.check(argued.status == .review && argued.stage == nil && rounds.need(argued) == .rounds("Point 3"), "after three rounds the user is asked")
    await rounds.advance(3600)
    t.check(rounds.workshop.count(.publish) == 0 && argued.stage == nil, "and nothing goes on without an answer")
    rounds.factory.start(argued.id)
    await rounds.advance(World.step)
    t.check(argued.status == .working && rounds.run(argued).job.notes!.contains("Point 3"), "the user can let them have another go")

    let busy = World()
    let measured = await busy.building()
    for second in 1...20 {
        busy.workshop.work(on: measured.place!.branch, to: DiffSize(files: 1, additions: second, deletions: 0))
        for _ in 0..<30 { busy.run(measured).emit(.touchedFiles) }
        await busy.advance(0.5)
    }
    t.check((4...5).contains(busy.workshop.count(.size)), "600 touched files in ten seconds are measured every two seconds, here \(busy.workshop.count(.size)) times")
    await busy.advance(Rules.measure)
    t.equal(measured.additions, 20, "and the last one counts")
}

func failureTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building()
    world.run(ticket).emit(.session("s"))
    world.run(ticket).emit(.failed("The CLI exited with code 1"))
    t.check(ticket.status == .working && ticket.stage == .queued && world.agent("grape").status == .idle, "a failed run waits in Working")
    t.equal(ticket.statusLine, "The run failed: The CLI exited with code 1. Tries again soon.", "and says why")
    await world.advance(Rules.breaks[0] - 1)
    t.equal(ticket.stage, .queued, "with a break before the next try")
    await world.advance(1 + World.step)
    t.check(ticket.stage == .planning && world.run(ticket).job.notes == Rules.carryOn, "then it carries on in the same conversation")
    world.run(ticket).emit(.failed("Again"))
    await world.advance(Rules.breaks[1] + World.step)
    world.run(ticket).emit(.failed("And again"))
    t.check(world.need(ticket) == .failed("The run failed: And again") && ticket.stage == nil, "after three in a row the user is asked")
    await world.advance(3600)
    t.equal(world.runner.runs.count, 3, "and it is not tried again")
    world.factory.start(ticket.id)
    await world.advance(World.step)
    world.run(ticket).emit(.failed("Once more"))
    t.check(world.need(ticket) == nil && ticket.stage == .queued, "after the user had a look the count starts over")

    // Every step of the app itself: two failures are tried again, a third asks the user, and Start goes on with that step
    for kind in [ScriptedWorkshop.Kind.prepare, .commit, .check, .diff, .publish] {
        let world = World(check: "make")
        world.workshop.failures[kind] = ["No network"]
        let ticket = world.add("Unlucky")
        world.factory.start(ticket.id)
        func onward(_ limit: Double) async -> Bool {
            await world.until(limit: limit) {
                if let run = world.factory.runs[ticket.id], let handle = run.handle as? ManualRunner.Run, run.isTalking {
                    if run.kind == .build { world.finish(ticket) } else { handle.emit(.done("Fine")) }
                }
                return world.need(ticket) != nil
            } != nil
        }
        t.check(await onward(100) && world.need(ticket) == .merge, "\(kind) that fails once is tried again and gets there")
        t.equal(problems(in: world), [], "\(kind) once")

        let bad = World(check: "make")
        bad.workshop.failures[kind] = Array(repeating: "No network", count: 3)
        let stuck = bad.add("Stuck")
        bad.factory.start(stuck.id)
        func push() async -> Bool {
            await bad.until(limit: 500) {
                if let run = bad.factory.runs[stuck.id], let handle = run.handle as? ManualRunner.Run, run.isTalking {
                    if run.kind == .build { bad.finish(stuck) } else { handle.emit(.done("Fine")) }
                }
                return bad.need(stuck) != nil
            } != nil
        }
        t.check(await push(), "\(kind) three times")
        if case .failed(let why) = bad.need(stuck) { t.check(why.contains("No network"), "\(kind) says why") } else { t.check(false, "\(kind) asks for help") }
        t.equal(problems(in: bad), [], "\(kind) three times leaves a sound board")
        t.equal(bad.workshop.count(kind), 3, "\(kind) is not tried for ever")
        let builds = bad.runner.runs.count { $0.job.kind == .build }
        bad.factory.start(stuck.id)
        t.check(await push() && bad.need(stuck) == .merge, "\(kind) goes on after Start")
        t.equal(bad.runner.runs.count { $0.job.kind == .build }, kind == .prepare ? 1 : builds, "\(kind) does not build again what is built")
        t.equal(bad.workshop.opened.values.reduce(0, +), 1, "\(kind) ends with one pull request")
    }

    let review = World()
    let checked = await review.reviewing()
    review.run(checked).emit(.failed("Crashed"))
    t.check(checked.status == .review && checked.stage == .checks && checked.statusLine!.hasPrefix("The review failed: Crashed."), "a failed review stays in review")
    await review.advance(Rules.breaks[0])
    t.equal(checked.stage, .reviewing, "and is tried again")
}

func limitTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building(), other = await world.building("Other"), next = world.add("Next")
    world.factory.updateSettings { $0.autopilot = true }
    world.run(ticket).emit(.session("s"))
    let end = world.clock.now + 2 * 3600
    world.run(ticket).emit(.limited(until: end))
    t.check(ticket.status == .working && ticket.stage == .queued && world.agent("grape").status == .idle, "the ticket waits in Working")
    t.check(ticket.statusLine!.hasPrefix("Plan limit reached, goes on at ") && world.factory.limitedUntil == end, "and says when it goes on")
    world.run(other).emit(.limited(until: end))
    await world.advance(2 * 3600 - 10)
    t.check(world.runner.runs.count == 2 && next.stage == nil, "nobody starts anything until then")
    await world.advance(12)
    t.check(ticket.stage == .planning && other.stage == .planning && world.factory.limitedUntil == nil, "then work carries on by itself")
    t.equal(world.run(ticket).job.ticket.sessionID, "s", "in the same conversation")
    t.equal(world.factory.flow(ticket).failures, 0, "a limit is not a failure")

    let review = World()
    let checked = await review.reviewing()
    review.run(checked).emit(.limited(until: nil))
    t.check(checked.stage == .checks && review.factory.limitedUntil == review.clock.now + Rules.unknownLimit, "a review waits too, half an hour if nobody knows how long")
    let later = await review.reopened()
    t.check(later.same(checked).stage == .checks && later.factory.isLimited, "a restart does not forget the limit")
    await later.advance(Rules.unknownLimit)
    t.equal(later.same(checked).stage, .reviewing, "and then it is reviewed")

    let asleep = World()
    let slept = await asleep.building()
    asleep.run(slept).emit(.limited(until: asleep.clock.now + 5 * 3600))
    asleep.clock.sleep(6 * 3600)
    await asleep.advance(61)
    t.check(slept.stage == .fetching || slept.stage == .planning, "time while the Mac sleeps counts")

    let eager = World()
    let mine = await eager.building()
    eager.run(mine).emit(.limited(until: eager.clock.now + 3600))
    eager.factory.start(mine.id)
    t.check(mine.stage == .fetching && eager.factory.limitedUntil == nil, "the user can try sooner")
}

func pauseTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building(), waiting = world.add("Waiting")
    world.factory.updateSettings { ($0.running, $0.autopilot) = (false, true) }
    t.check(!world.run(ticket).isStopped, "a pause does not stop an agent at work")
    world.finish(ticket)
    await world.advance(600)
    t.check(ticket.status == .review && ticket.stage == .checks && world.need(ticket) == nil, "its work is saved and handed over")
    t.check(waiting.stage == nil && world.runner.runs.count == 1, "but nothing new begins")
    world.factory.updateSettings { $0.running = true }
    await world.advance(World.step)
    t.check(ticket.stage == .reviewing && waiting.stage != nil, "until the floor goes on")

    world.factory.updateSettings { $0.running = false }
    world.run(ticket).emit(.done("Fine"))
    await world.advance(World.step)
    t.check(world.need(ticket) == .merge, "what is approved is still published")
    world.sayYes(to: ticket)
    await world.advance(World.step * 2)
    t.equal(ticket.status, .merged, "and a yes from the user counts")
    let paused = await world.reopened()
    let before = world.runner.runs.count
    await paused.advance(600)
    t.check(paused.runner.runs.isEmpty && before > 0 && problems(in: paused) == [], "opened again while paused, nobody starts to work")
    paused.factory.updateSettings { $0.running = true }
    await paused.advance(World.step * 2)
    t.equal(paused.runner.runs.count, 1, "until the pause is over")
}

/// The workshop takes its time, and the world changes meanwhile.
func lateTests(_ t: TestRun) async {
    typealias Setup = (ScriptedWorkshop.Kind, (World) async -> Ticket)
    let setups: [Setup] = [
        (.prepare, { world in
            let ticket = world.add("Slow")
            world.factory.start(ticket.id)
            await world.advance(World.step)
            return ticket
        }),
        (.commit, { world in
            let ticket = await world.building()
            world.finish(ticket)
            await world.settle()
            return ticket
        }),
        (.check, { world in
            let ticket = await world.building()
            world.finish(ticket)
            await world.settle()
            return ticket
        }),
        (.diff, { await $0.reviewing() }),
        (.publish, { world in
            let ticket = await world.reviewing()
            world.run(ticket).emit(.done("Fine"))
            await world.settle()
            return ticket
        }),
    ]
    let changes: [(String, (World, Ticket) -> Void)] = [
        ("deleted", { $0.factory.deleteTicket($1.id) }),
        ("dragged to To do", { $0.factory.move($1.id, to: .todo) }),
        ("dragged to Working", { $0.factory.move($1.id, to: .working) }),
        ("stopped", { $0.factory.stop($1.id) }),
        ("stopped and started", { $0.factory.stop($1.id); $0.factory.start($1.id) }),
        ("sent back", { $0.factory.sendBack($1.id, notes: "Different") }),
        ("without its agent", { world, _ in for id in ["grape", "biscuit"] { world.factory.deleteAgent(id) } }),
    ]
    for (kind, setup) in setups {
        for (name, change) in changes {
            for fails in [false, true] {
                let world = World(check: "make"), label = "\(kind) while the ticket is \(name)\(fails ? ", then fails" : "")"
                world.workshop.holding = [kind]
                let ticket = await setup(world)
                t.equal(world.workshop.held, 1, "\(label): it is under way")
                change(world, ticket)
                let (status, stage, need) = (ticket.status, ticket.stage, world.need(ticket))
                await world.settle()
                if fails { world.workshop.failures[kind] = ["Too late"] }
                world.workshop.holding = []
                world.workshop.release(kind)
                await world.settle()
                // Dropped in the lane it is in, it was not taken away. Started again, the same thing was asked for again.
                let isStillWanted = (name == "dragged to Working" && [.prepare, .commit, .check].contains(kind))
                    || (["stopped and started", "sent back"].contains(name) && kind == .prepare) || (name == "stopped and started" && [.diff, .publish].contains(kind)) || (name == "without its agent" && kind == .publish)
                if !isStillWanted {
                    t.check(ticket.status == status && ticket.stage == stage && world.need(ticket) == need, "\(label): the answer changes nothing")
                }
                t.equal(problems(in: world), [], "\(label): sound")
                await world.advance(World.step * 6)
                t.equal(problems(in: world), [], "\(label): sound later")
                t.check(world.workshop.opened.values.allSatisfy { $0 == 1 } && world.workshop.merged.isEmpty, "\(label): nothing twice, nothing merged")
                if name == "deleted" {
                    let later = await world.reopened()
                    t.check(later.factory.ticket(ticket.id) == nil, "\(label): it does not come back")
                }
            }
        }
    }

    let twice = World(check: "make")
    twice.workshop.holding = [.check]
    let checked = await twice.building()
    twice.finish(checked)
    await twice.settle()
    twice.factory.stop(checked.id)
    await twice.settle()
    t.equal(twice.workshop.held, 0, "a check that nobody waits for is broken off")
    let pushed = World()
    pushed.workshop.holding = [.publish]
    let ticket = await pushed.reviewing()
    pushed.run(ticket).emit(.done("Fine"))
    await pushed.settle()
    pushed.factory.move(ticket.id, to: .working)
    await pushed.advance(World.step * 2)
    t.check(pushed.workshop.held == 1 && pushed.runner.runs.count == 2, "a push is not, and nobody works in the folder until it is done")
    pushed.workshop.release(.publish)
    await pushed.settle()
    t.check(ticket.pullRequest?.number == 41 && pushed.runner.runs.count == 3, "the pull request is known, and then the worker begins")
}

func restartTests(_ t: TestRun) async {
    // Closed in every stage, by a quit and by a crash. It always gets to the same end with one pull request.
    let stages: [(String, Set<ScriptedWorkshop.Kind>, (World) async -> Ticket)] = [
        ("fetching", [], { world in
            let ticket = world.add("Restart")
            world.factory.start(ticket.id)
            return ticket
        }),
        ("preparing", [.prepare], { world in
            let ticket = world.add("Restart")
            world.factory.start(ticket.id)
            await world.advance(World.step)
            return ticket
        }),
        ("building", [], { await $0.building() }),
        ("asking", [], { world in
            let ticket = await world.building()
            world.run(ticket).emit(.question(Question(text: "Ok?", options: ["Yes"])))
            return ticket
        }),
        ("committing", [.commit], { await $0.delivered() }),
        ("checking", [.check], { await $0.delivered() }),
        ("handing over", [], { await $0.delivered() }),
        ("fetching the diff", [.diff], { await $0.reviewing() }),
        ("reviewing", [], { await $0.reviewing() }),
        ("publishing", [.publish], { world in
            let ticket = await world.reviewing()
            world.run(ticket).emit(.done("Fine"))
            await world.settle()
            return ticket
        }),
        ("ready", [], { await $0.ready() }),
    ]
    for (name, holding, setup) in stages {
        for isCrash in [false, true] {
            let label = "\(isCrash ? "a crash" : "a quit") while \(name)"
            let before = World(check: "make")
            before.workshop.holding = holding
            let old = await setup(before)
            let after: World
            if isCrash {
                before.factory.flush()
                // The process is gone, but what it had begun may still have happened
                before.factory.isClosed = true
                before.workshop.holding = []
                for kind in holding { before.workshop.release(kind) }
                await before.settle()
                after = World(folder: before.folder, check: "make", workshop: before.workshop, clock: before.clock)
            } else {
                async let closing: Void = before.factory.close()
                await Task.yield()
                before.workshop.holding = []
                for kind in holding { before.workshop.release(kind) }
                await closing
                after = World(folder: before.folder, check: "make", workshop: before.workshop, clock: before.clock)
            }
            let ticket = after.same(old)
            t.equal(problems(in: after), [], "\(label): sound")
            let done = await after.until(limit: 200) {
                if let run = after.factory.runs[ticket.id], let handle = run.handle as? ManualRunner.Run, run.isTalking {
                    if run.kind == .build { after.finish(ticket) } else { handle.emit(.done("Fine")) }
                }
                return after.need(ticket) != nil
            }
            t.check(done != nil && after.need(ticket) == .merge && ticket.pullRequest != nil, "\(label): it gets there")
            t.equal(after.workshop.opened.values.reduce(0, +), 1, "\(label): one pull request")
            t.equal(after.workshop.merged.count, 0, "\(label): nothing is merged")
            if ["committing", "checking", "handing over", "fetching the diff", "reviewing", "publishing", "ready"].contains(name) {
                t.equal(after.runner.runs.count { $0.job.kind == .build }, 0, "\(label): finished work is not built again")
            }
            if name == "building" {
                t.check(after.runner.runs[0].job.place == old.place, "\(label): in the same folder")
            }
        }
    }

    let asking = World()
    let asked = await asking.building()
    asking.run(asked).emit(.session("s"))
    asking.run(asked).emit(.question(Question(text: "Ok?", options: ["Yes"])))
    let later = await asking.reopened()
    await later.settle()
    t.check(later.same(asked).stage == .planning && later.same(asked).question == nil, "an open question is dropped")
    t.check(later.texts(asked).contains { $0.contains("question was lost") }, "and the log says so")
    t.equal(later.run(asked).job.notes, Rules.carryOnAfterQuit, "the agent hears that the app was closed, so it can ask again")

    let waiting = World()
    let argued = await waiting.reviewing()
    waiting.factory.stop(argued.id)
    let still = await waiting.reopened()
    await still.advance(600)
    t.check(still.need(still.same(argued)) == .stopped && still.runner.runs.isEmpty, "what waits for the user still does")

    // Moved to another folder
    let moved = World()
    let ticket = await moved.building()
    await moved.factory.close()
    let elsewhere = temporaryFolder()
    let there = World(folder: moved.folder, workshop: moved.workshop, clock: moved.clock, root: elsewhere)
    t.equal(there.same(ticket).place?.folder.path, elsewhere.appending(path: ".jellyworks/worktrees/jw-1").path, "a project that moved finds its folders again")
}

func closeTests(_ t: TestRun) async {
    let world = World()
    t.equal(world.factory.agentsAtWork, 0, "nobody is at work on an empty board")
    let one = await world.building(), two = await world.reviewing("Two")
    t.equal(world.factory.agentsAtWork, 2, "a worker and a reviewer are")
    await world.factory.close()
    t.check(world.run(one).isStopped && world.run(two).isStopped, "closing ends every run")
    t.check(one.stage == .planning && two.stage == .reviewing, "and remembers where they were")
    let (runs, activity) = (world.runner.runs.count, world.factory.activity.count)
    world.factory.move(one.id, to: .todo)
    world.factory.start(two.id)
    world.factory.stop(two.id)
    world.factory.deleteTicket(two.id)
    world.run(one).emit(.done("Late"))
    await world.advance(3600)
    t.check(world.runner.runs.count == runs && world.factory.activity.count == activity && one.status == .working, "nothing happens after that")
    t.equal(world.clock.pending, 0, "no timer is left")

    let pushing = World()
    let ticket = await pushing.reviewing()
    pushing.workshop.holding = [.publish]
    pushing.run(ticket).emit(.done("Fine"))
    await pushing.settle()
    let closed = Flag()
    let closing = Task {
        await pushing.factory.close()
        closed.isSet = true
    }
    for _ in 0..<50 { await Task.yield() }
    t.check(!closed.isSet, "closing waits for a push that has begun")
    pushing.workshop.release(.publish)
    await closing.value
    let after = World(folder: pushing.folder, workshop: pushing.workshop, clock: pushing.clock)
    t.equal(after.same(ticket).pullRequest?.number, 41, "and saves what came of it")
}

private final class Flag { var isSet = false }
