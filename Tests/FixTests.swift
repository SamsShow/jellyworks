import Foundation

// What went wrong once between the engine and the user, and must not again. The git side is in GitSafetyTests, saved boards
// are in OldBoardTests.

func fixTests(_ t: TestRun) async {
    let groups: [(String, (TestRun) async -> Void)] = [
        ("fixes: what the user hears", attentionTests), ("fixes: Claude cannot work", troubleTests), ("fixes: a check that is broken", brokenCheckTests),
        ("fixes: files that start on GitHub", startingFileTests), ("fixes: GitHub wants a person", personTests), ("fixes: closing a ticket", closedTicketTests),
        ("fixes: words to an agent", wordTests), ("fixes: settled notes", settledNoteTests), ("fixes: plan use", planTests), ("fixes: inherited choices", inheritedTests),
        ("fixes: old boards", oldBoardTests), ("fixes: broken records", brokenRecordTests), ("fixes: quitting while something hangs", hangingTests),
        ("fixes: a stopped agent", stoppedAgentTests),
    ]
    for (name, work) in groups { await t.run(name, work) }
}

private func attentionTests(_ t: TestRun) async {
    let world = World()
    let old = await world.ready()
    var log = AttentionLog(world.factory.attention)
    func news() -> [AttentionItem] { log.news(in: world.factory.attention) }
    t.check(world.factory.attention.map(\.ticketID) == [old.id] && news().isEmpty, "what waits when a board opens is no news")
    let ticket = await world.building("Ask me"), run = world.run(ticket)
    t.equal(news(), [], "nor is an agent at work")

    let both = Question(text: "Both?", options: ["Yes", "No"])
    run.emit(.question(both))
    let asked = news()
    t.check(asked.map(\.ticketID) == [ticket.id] && asked.first?.title == "JW-2: Ask me" && asked.first?.words == "Both?", "a question is, with the ticket and the words")
    t.equal(news(), [], "once")
    world.workshop.onGitHub(old.place!.branch) { $0.checks = .running }
    await world.advance(Rules.poll)
    t.check(old.statusLine == "Ready, checks on GitHub are running" && news().isEmpty, "other words for the same reason are not")
    world.factory.answer(ticket.id, "Yes")
    t.equal(news(), [], "nor is an answer")
    run.emit(.question(both))
    t.equal(news().map(\.words), ["Both?"], "the same question later is")
    func permission(_ command: String) -> Question { Question(text: "Run this?", options: [], permission: .init(subject: command)) }
    run.emit(.question(permission("brew install jq")))
    t.equal(news().count, 1, "a permission is")
    run.emit(.question(permission("rm -rf build")))
    t.equal(news().count, 1, "and one for another command, although the words are the same")
    world.factory.answer(ticket.id, isAllowed: false)

    world.factory.updateSettings { $0.running = false }
    world.workshop.onGitHub(old.place!.branch) { $0.isMergeable = false }
    await world.advance(Rules.poll)
    t.equal(news().map(\.words), ["Conflicts with main"], "another reason for the same ticket is")
    world.factory.updateSettings { $0.running = true }

    run.emit(.blocked("Sign in first."))
    let trouble = news()
    t.check(Set(trouble.map(\.ticketID)) == [ticket.id, nil] && trouble.contains { $0.title == "Agents cannot work" && $0.words == "Sign in first." }, "what keeps everybody from working is told too")

    let limit = World()
    let first = await limit.building("One"), second = await limit.building("Two")
    var heard = AttentionLog(limit.factory.attention)
    limit.run(first).emit(.limited(until: limit.clock.now + 600))
    let reached = heard.news(in: limit.factory.attention)
    t.check(reached.count == 1 && reached[0].ticketID == nil && reached[0].title.contains("limit is reached"), "the plan's limit is one piece of news, not one for each ticket")
    limit.run(second).emit(.limited(until: limit.clock.now + 900))
    t.equal(heard.news(in: limit.factory.attention), [], "also when the next one runs into it")
    await limit.advance(900 + World.step)
    t.check(limit.factory.attention.isEmpty && heard.news(in: []).isEmpty, "its end is none")
    limit.run(first).emit(.limited(until: limit.clock.now + 600))
    t.equal(heard.news(in: limit.factory.attention).count, 1, "the next limit is")
}

private func troubleTests(_ t: TestRun) async {
    for words in [ClaudeRunner.signedOut, ClaudeRunner.missing, ClaudeRunner.tooOld("2.0.1")] {
        let name = words.prefix(24)
        let world = World()
        let ticket = await world.building(), other = await world.building("Other"), next = world.add("Next")
        world.factory.updateSettings { $0.autopilot = true }
        world.run(ticket).emit(.blocked(words))
        t.check(world.need(ticket) == .failed(words) && world.factory.waitingForUser.map(\.id) == [ticket.id] && world.factory.trouble == words, "\(name): the user is asked at once")
        world.finish(other)
        await world.advance(3600)
        t.check(world.runner.runs.count == 2 && next.stage == nil && world.agent("grape").status == .idle, "\(name): nobody starts anything new")
        t.check(other.status == .review && other.stage == .checks && other.statusLine == Rules.troubleLine, "\(name): who was at work finishes, and the card says what it waits for")
        t.equal(problems(in: world), [], "\(name): sound")

        world.factory.tryClaudeAgain()
        await world.advance(World.step * 2)
        t.check(world.factory.trouble == nil && ticket.stage == .planning && other.stage == .reviewing && next.stage != nil, "\(name): everybody goes on when the user tries again")
        t.check(world.need(ticket) == nil && world.run(ticket).job.kind == .build, "\(name): with the ticket that was stopped first of all")
    }

    let two = World()
    let built = await two.building(), read = await two.reviewing("Read me")
    for ticket in [built, read] { two.run(ticket).emit(.blocked(ClaudeRunner.signedOut)) }
    t.check(two.factory.waitingForUser.count == 2 && read.status == .review, "a review is stopped by it too")
    two.factory.start(built.id)
    t.check(two.factory.trouble == nil && built.stage == .fetching && two.need(read) != nil, "starting one of them is a try as well")
    await two.advance(World.step)
    two.run(built).emit(.blocked(ClaudeRunner.signedOut))
    t.equal(two.factory.trouble, ClaudeRunner.signedOut, "which can fail again")
    two.factory.tryClaudeAgain()
    await two.advance(World.step)
    t.check(built.stage == .planning && read.stage == .reviewing, "both go on, each where it was")

    // One that began after it gets an answer, so Claude works after all
    let works = World()
    let stopped = await works.building(), busy = await works.building("Busy"), queued = works.add("Queued")
    works.factory.start(queued.id)
    works.run(stopped).emit(.blocked(ClaudeRunner.signedOut))
    await works.advance(60)
    t.check(queued.stage == .queued && queued.statusLine == Rules.troubleLine, "what is queued waits for it")
    works.run(busy).emit(.context(used: 5000, window: 200_000))
    t.equal(works.factory.trouble, nil, "a real answer says that it is over")
    await works.advance(World.step)
    t.check(queued.stage == .planning, "and whoever waits begins, without another event")
    t.check(works.need(stopped) == .failed(ClaudeRunner.signedOut), "what the user was asked stays asked")
}

private func brokenCheckTests(_ t: TestRun) async {
    let broken = CheckResult(passed: false, tail: "no node_modules")
    func stuck() async -> (World, Ticket) {
        let world = World(check: "make"), ticket = await world.building()
        (world.workshop.checks, world.workshop.baseChecks) = ([broken], [broken])
        world.finish(ticket)
        await world.settle()
        return (world, ticket)
    }

    let (first, old) = await stuck()
    t.check(first.need(old) == .checkIsBroken("no node_modules") && old.status == .working && old.stage == nil, "a check that fails without the change too is the user's")
    t.check(first.runner.runs.count == 1 && first.agent("grape").status == .idle, "and costs no agent a run")
    t.check(first.factory.canSkipCheck(old) && first.factory.canStart(old) && !first.factory.canApprove(old), "who has a way out")
    t.equal(problems(in: first), [], "sound")
    let world = await first.reopened(), ticket = world.same(old)
    t.equal(world.need(ticket), .checkIsBroken("no node_modules"), "also after a restart")
    world.factory.skipCheck(ticket.id)
    t.check(ticket.status == .review && world.need(ticket) == nil && world.texts(ticket).last == "Goes on without make", "without the check it goes on to a review")
    await world.advance(World.step * 2)
    t.equal(world.run(ticket).job.kind, .review, "that really happens")
    world.run(ticket).emit(.done("Fine"))
    await world.advance(World.step)
    func warnings() -> [String] { world.factory.mergeRequest(for: ticket.id).map(world.factory.warnings) ?? ["nothing to merge"] }
    t.equal(warnings(), ["You let it go on without make."], "the merge dialog says so")
    t.equal(world.workshop.count(.check), 1, "it was not run again")
    world.factory.skipCheck(ticket.id)
    t.check(world.need(ticket) == .merge && world.workshop.count(.publish) == 1, "where no check fails there is nothing to skip")

    func again(_ size: Int) async {
        world.factory.sendBack(ticket.id, notes: "More")
        await world.advance(World.step)
        world.finish(ticket, DiffSize(files: 2, additions: size, deletions: 4))
        await world.advance(World.step * 2)
        world.run(ticket).emit(.done("Fine"))
        await world.advance(World.step)
    }
    await again(50)
    t.check(world.workshop.count(.check) == 1 && warnings() == ["You let it go on without make."], "it holds for the next round of this ticket")
    var project = world.factory.project
    project.checkCommand = "make test"
    world.factory.updateProject(project)
    await again(60)
    t.check(world.workshop.count(.check) == 2 && warnings() == [], "but not for another command")

    // The user has put it right
    let (right, fixed) = await stuck()
    right.factory.start(fixed.id)
    await right.advance(World.step)
    t.check(fixed.status == .review && right.workshop.count(.check) == 2 && right.runner.runs.count { $0.job.kind == .build } == 1, "trying again runs the check, not the agent")

    // The ticket is about just that
    let (repair, task) = await stuck()
    repair.factory.letAgentFixCheck(task.id)
    await repair.advance(World.step)
    let notes = repair.run(task).job.notes ?? ""
    t.check(repair.runner.runs.count == 2 && notes.contains("make, failed on your change") && notes.contains("no node_modules"), "the agent can be asked to put it right, and hears what failed")
    repair.workshop.checks = [broken, broken]
    repair.finish(task, DiffSize(files: 2, additions: 41, deletions: 4))
    await repair.settle()
    t.check(repair.runner.runs.count == 3 && repair.workshop.count(.base) == 1, "after that a failure is its own, and nobody asks again whose it is")
    repair.finish(task, DiffSize(files: 2, additions: 42, deletions: 4))
    await repair.settle()
    t.check(repair.need(task) == .checkFails("no node_modules") && repair.factory.canSkipCheck(task), "after three times the user is asked, and can go on without it")
    repair.factory.letAgentFixCheck(task.id)
    t.check(repair.need(task) == .checkFails("no node_modules"), "that is no broken check")
    repair.factory.skipCheck(task.id)
    await repair.advance(World.step)
    t.check(task.status == .review && task.stage == .reviewing, "and then it is reviewed")

    // Approved before, and the check breaks with the newest base
    let late = World(check: "make")
    let ready = await late.ready(), runs = late.runner.runs.count
    (late.workshop.checks, late.workshop.baseChecks) = ([broken], [broken])
    late.workshop.onGitHub(ready.place!.branch) { $0.isMergeable = false }
    await late.advance(Rules.poll)
    t.check(late.need(ready) == .checkIsBroken("no node_modules") && ready.status == .review && !late.sayYes(to: ready), "after an update it waits in review, and cannot be merged")
    late.factory.skipCheck(ready.id)
    await late.settle()
    t.check(late.need(ready) == .merge && late.workshop.count(.publish) == 2 && late.runner.runs.count == runs, "what was approved goes straight to its pull request")
    t.check(late.workshop.merged.isEmpty && late.workshop.opened == [ready.place!.branch: 1], "and is not merged")
}

private func startingFileTests(_ t: TestRun) async {
    let first = World(), old = await first.reviewing(), branch = old.place!.branch
    let files = [".github/workflows/ci.yml"], need = Need.startsOnServer(files)
    first.workshop.starting[branch] = StartsOnServer(files: files, mark: "first")
    first.run(old).emit(.done("Fine"))
    await first.advance(3600)
    t.check(first.need(old) == need && first.workshop.opened.isEmpty && old.pullRequest == nil, "nothing goes out before the user has seen the files")
    t.check(first.workshop.count(.publish) == 1 && !first.factory.canStart(old) && !first.factory.canApprove(old) && !first.sayYes(to: old), "and nothing else gets around that")
    t.check(first.texts(old).last?.contains(".github/workflows/ci.yml") == true, "the log names them")
    t.equal(problems(in: first), [], "sound")

    // Something changes between the question and the yes
    let world = await first.reopened(), ticket = world.same(old)
    t.equal(world.need(ticket), need, "a restart does not forget the question")
    world.workshop.starting[branch] = StartsOnServer(files: files, mark: "second")
    world.factory.publishAnyway(ticket.id)
    await world.settle()
    t.check(world.need(ticket) == need && world.workshop.opened.isEmpty && world.workshop.count(.publish) == 2, "a yes to the old content is none to the new")
    world.factory.publishAnyway(ticket.id)
    await world.settle()
    t.check(world.need(ticket) == .merge && world.workshop.opened == [branch: 1] && world.workshop.merged.isEmpty, "with a yes to that the pull request opens, and nothing is merged")
    world.factory.publishAnyway(ticket.id)
    await world.settle()
    t.equal(world.workshop.count(.publish), 3, "without a question a yes does nothing")

    func again(_ size: Int) async {
        world.factory.sendBack(ticket.id, notes: "More")
        await world.advance(World.step)
        world.finish(ticket, DiffSize(files: 2, additions: size, deletions: 4))
        await world.advance(World.step * 2)
        world.run(ticket).emit(.done("Fine"))
        await world.advance(World.step)
    }
    await again(50)
    let known = ticket.pullRequest?.head
    t.check(world.need(ticket) == .merge && known == world.factory.flow(ticket).head, "the same files need no second yes")
    world.workshop.starting[branch] = StartsOnServer(files: files, mark: "third")
    await again(60)
    t.check(world.need(ticket) == need && world.workshop.requests[branch]?.head == known, "changed ones do, and until then GitHub has the old commit")
}

/// From what gh prints to the card and the dialog, with real git and the pretend gh.
private func personTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let clock = FakeClock(), runner = ManualRunner()
    let factory = Factory(project: bench.project, dataFolder: URL(fileURLWithPath: "\(bench.folder)/data"), workshop: bench.shop, runner: runner, clock: clock, seed: World.small)
    func reaches(_ name: String, _ isThere: () -> Bool) async -> Bool {
        for _ in 0..<600 where !isThere() {
            try? await Task.sleep(for: .milliseconds(20))
            clock.advance(0.1)
        }
        t.check(isThere(), name)
        return isThere()
    }
    let ticket = factory.createTicket(title: "Needs a colleague")
    factory.start(ticket.id)
    guard await reaches("a worker begins", { runner.runs.count == 1 }), let place = ticket.place else { return }
    bench.write("\(place.folder.path)/a.txt", "better\n")
    runner.runs[0].emit(.done("Made it better"))
    guard await reaches("a reviewer reads it", { runner.runs.count == 2 }) else { return }
    runner.runs[1].emit(.done("Fine"))
    guard await reaches("it is published", { factory.need(of: ticket) == .merge }) else { return }

    func warnings() -> [String] { factory.mergeRequest(for: ticket.id).map(factory.warnings) ?? ["nothing to merge"] }
    let wants = "GitHub wants a review by a person first."
    t.equal(warnings(), [], "nothing to say yet")
    bench.write("gh/checks", #"[{"state":"SUCCESS"}]"#)
    bench.write("gh/decision", "REVIEW_REQUIRED")
    factory.checkGitHub()
    guard await reaches("the card says that a review is missing", { ticket.statusLine == "Waits for a review on GitHub" }) else { return }
    t.check(factory.need(of: ticket) == .merge && warnings() == [wants], "and so does the dialog")

    // The user tries it all the same
    bench.write("gh/refuse", "GraphQL: At least 1 approving review is required by reviewers with write access. (mergePullRequest)\n")
    if let request = factory.mergeRequest(for: ticket.id) { factory.merge(with: MergeDesk.userSaidYes(to: request, method: .squash)) }
    guard await reaches("a refusal is something of its own", { factory.need(of: ticket)?.isRefusal == true && factory.merging.isEmpty }) else { return }
    let said = warnings()
    t.check(ticket.status == .review && ticket.stage == nil && said.count == 2 && said[0].hasPrefix("It was not merged the last time. ") && said[0].contains("review is required") && said[1] == wants, "with GitHub's reason in the dialog, here \(said)")
    t.check(factory.waitingForUser.map(\.id) == [ticket.id] && bench.read("gh/state") != "MERGED", "it waits for the user, and nothing is merged")
    bench.write("gh/decision", "APPROVED")
    factory.checkGitHub()
    guard await reaches("something new from GitHub ends it", { factory.need(of: ticket) == .merge }) else { return }
    t.check(ticket.statusLine == "Ready to merge" && warnings() == [], "and then it is simply ready")

    // GitHub does not answer any more
    bench.script("bin/gh", "touch \(bench.folder)/asked; exec sleep 30")
    factory.checkGitHub()
    guard await reaches("gh is asked", { bench.has("asked") }) else { return }
    let start = ProcessInfo.processInfo.systemUptime
    await factory.close()
    let seconds = ProcessInfo.processInfo.systemUptime - start
    t.check(seconds < 5, "quitting does not wait for a gh that hangs, here \(seconds.formatted(.number.precision(.fractionLength(1)))) s")
}

private func closedTicketTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building("Fix \"Über\" in hooks/slack.ts")
    let branch = ticket.place!.branch
    world.factory.closeTicket(ticket.id)
    t.check(world.factory.ticket(ticket.id) != nil && !world.run(ticket).isStopped, "a ticket somebody works on cannot be closed")
    world.run(ticket).emit(.session("s"))
    world.run(ticket).emit(.done("The button is blue already."))
    await world.settle()
    t.check(world.need(ticket) == .noChange("The button is blue already.") && world.factory.canClose(ticket), "one without a change can")
    world.factory.closeTicket(ticket.id)
    t.check(world.factory.ticket(ticket.id) == nil && world.factory.waitingForUser.isEmpty && TicketStatus.allCases.allSatisfy { world.factory.lane($0).isEmpty }, "it leaves the board")
    t.check(world.factory.mergedTotal == 0 && world.factory.closedTicket(ticket.id) === ticket, "without counting as merged, and can still be looked at")
    await world.advance(World.step)
    t.check(world.workshop.discarded == [branch] && problems(in: world) == [], "its folder goes")
    _ = world.add("Another about blue")

    let later = await world.reopened()
    t.check(later.titles(.todo) == ["Another about blue"] && later.titles(.working) == [], "it does not come back")
    for text in ["blue already", "HOOKS", "hooks/slack", "\"über\"", "Über", "über", "jw-1"] {
        t.equal(later.factory.closedTickets(matching: text).map(\.id), [ticket.id], "found by \(text)")
    }
    for text in ["nothing like it", "statusLine", "Another"] { t.equal(later.factory.closedTickets(matching: text).map(\.title), [], "not found by \(text)") }
    let found = later.factory.closedTicket(ticket.id)
    t.check(found?.summary == "The button is blue already." && later.texts(ticket).last == "Closed the ticket" && later.texts(ticket).contains("The button is blue already."), "with its answer and its history")
    t.equal(later.add("New").key, "JW-3", "and its number is not used again")

    let closed = World()
    let rejected = await closed.ready()
    t.check(!closed.factory.canClose(rejected), "an open pull request is not closed from here")
    closed.factory.closeTicket(rejected.id)
    t.check(closed.factory.ticket(rejected.id) != nil && closed.need(rejected) == .merge, "so nothing happens")
    closed.workshop.onGitHub(rejected.place!.branch) { $0.state = .closed }
    await closed.advance(Rules.poll)
    t.check(closed.need(rejected) == .closed && closed.factory.canClose(rejected), "once somebody closed it on GitHub the ticket can go")
    closed.factory.closeTicket(rejected.id)
    await closed.advance(Rules.poll * 2)
    t.check(closed.factory.ticket(rejected.id) == nil && closed.workshop.count(.merge) == 0 && closed.factory.lane(.merged).isEmpty, "and is not merged by that")

    let others = World()
    let stopped = await others.reviewing(), broken = await others.building("Broken"), idle = others.add("Idle")
    others.factory.stop(stopped.id)
    others.run(broken).emit(.blocked("No"))
    for one in [stopped, broken, idle] {
        others.factory.closeTicket(one.id)
        t.check(!others.factory.canClose(one) && others.factory.ticket(one.id) != nil, "\(one.title), at \(others.need(one).map { "\($0)" } ?? "nothing"), cannot be closed")
    }
    others.factory.deleteTicket(idle.id)
    t.equal(others.factory.closedTickets(matching: "Idle").count, 0, "what is deleted is gone for good")
}

private func wordTests(_ t: TestRun) async {
    let words = "Never touch billing.ts"
    let ends: [(String, (World, Ticket) async -> World)] = [
        ("fails", { world, ticket in
            world.run(ticket).emit(.failed("Broken pipe"))
            await world.advance(Rules.breaks[0] + World.step)
            return world
        }),
        ("reaches the plan's limit", { world, ticket in
            world.run(ticket).emit(.limited(until: world.clock.now + 600))
            await world.advance(600 + World.step)
            return world
        }),
        ("is stopped and started", { world, ticket in
            world.factory.stop(ticket.id)
            world.factory.start(ticket.id)
            await world.advance(World.step)
            return world
        }),
        ("ends with the app", { world, _ in
            let later = await world.reopened()
            await later.settle()
            return later
        }),
        ("ends in a crash", { world, _ in
            let later = world.crashed()
            await later.settle()
            return later
        }),
    ]
    for (name, end) in ends {
        for isRead in [false, true] {
            let world = World()
            let ticket = await world.building(), run = world.run(ticket)
            run.emit(.session("s"))
            run.isDeaf = !isRead
            world.factory.sendBack(ticket.id, notes: words)
            t.check(run.told == [words] && !run.isStopped, "a run that \(name): it is told")
            let after = await end(world, ticket)
            let next = after.run(after.same(ticket))
            t.check(next !== run && next.job.kind == .build, "a run that \(name): another one follows")
            t.equal(next.job.notes?.contains("The user says: \(words)") ?? false, !isRead, "a run that \(name): the next one hears \(isRead ? "nothing twice" : "what was not read")")
            t.check(after.factory.flow(after.same(ticket)).untold.isEmpty, "a run that \(name): nothing is left over")
        }
    }

    // It says it is done, but the last word was the user's
    let world = World()
    let ticket = await world.building()
    world.run(ticket).isDeaf = true
    world.factory.sendBack(ticket.id, notes: words)
    world.factory.sendBack(ticket.id, notes: "And add a test")
    world.finish(ticket)
    await world.advance(World.step)
    let second = world.run(ticket).job.notes ?? ""
    t.check(world.runner.runs.count == 2 && ticket.status == .working && ticket.stage == .planning, "unread words keep a finished build in Working")
    t.check(second.contains(words) && second.contains("And add a test"), "and its worker hears all of them")
    t.check(world.workshop.messages.isEmpty && world.workshop.count(.publish) == 0, "before anything is saved")
    t.equal(problems(in: world), [], "sound")
    world.finish(ticket, DiffSize(files: 3, additions: 50, deletions: 4))
    await world.advance(World.step * 2)
    t.check(world.runner.runs.count == 3 && ticket.stage == .reviewing && world.factory.flow(ticket).notes == nil, "after that it is reviewed")

    let refused = World()
    let asked = await refused.building()
    refused.run(asked).isDeaf = true
    refused.run(asked).emit(.question(Question(text: "Run this?", options: [], permission: .init(subject: "brew install jq"))))
    refused.factory.answer(asked.id, "Use the version we have")
    refused.run(asked).emit(.failed("Gone"))
    await refused.advance(Rules.breaks[0] + World.step)
    t.check(refused.run(asked).job.notes?.contains("Use the version we have") == true, "words instead of a yes are not lost either")
}

private func settledNoteTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.reviewing()
    world.run(ticket).emit(.changesRequested("Rename it to foo"))
    t.check(world.factory.flow(ticket).notes?.contains("Rename it to foo") == true, "a reviewer wants something")
    // The user does not, and asks for another review
    world.factory.move(ticket.id, to: .review)
    await world.advance(World.step * 2)
    t.equal(world.run(ticket).job.kind, .review, "another one looks at it")
    world.run(ticket).emit(.done("Fine"))
    await world.settle()
    t.check(world.need(ticket) == .merge && world.factory.flow(ticket).notes == nil, "an approval settles it")
    world.factory.sendBack(ticket.id, notes: "Add a test")
    await world.advance(World.step)
    t.equal(world.run(ticket).job.notes, "The user says: Add a test", "so later the worker hears only what is new")
}

private func planTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building()
    var stream = ClaudeStream(worktree: "/w", isReview: false)
    func hear(_ line: String) { for case .event(let event) in stream.read(Data(line.utf8)) { world.run(ticket).emit(event) } }
    func limits(_ fields: String) { hear(#"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1798569600,"rateLimitType":"five_hour",\#(fields)}}"#) }
    t.equal(world.factory.plan, nil, "nobody knows before Claude has said it")
    // As recorded from the CLI
    limits(#""overageStatus":"rejected","isUsingOverage":false,"unifiedWindows":{"five_hour":{"utilization":0.33,"resetsAt":1798569600,"status":"allowed"},"seven_day":{"utilization":0.1,"resetsAt":1799114400,"status":"allowed"}}"#)
    t.equal(world.factory.plan, PlanUse(fraction: 0.33), "the board knows how much is used")
    limits(#""isUsingOverage":true,"unifiedWindows":{"five_hour":{"utilization":0.35},"seven_day":{"utilization":0.92}}"#)
    t.equal(world.factory.plan, PlanUse(fraction: 0.92, isPaidExtra: true), "the fuller window counts, and paying extra is told")
    limits(#""utilization":1.2"#)
    t.equal(world.factory.plan, PlanUse(fraction: 1), "never more than all of it")
    limits(#""isUsingOverage":false"#)
    t.equal(world.factory.plan, PlanUse(fraction: 1), "an event without numbers changes nothing")
    t.check(!world.factory.isLimited && ticket.stage == .planning, "and nobody stops for it")

    let end = #"{"type":"result","is_error":false,"result":"x","usage":{"input_tokens":10,"cache_creation_input_tokens":5,"cache_read_input_tokens":1000,"output_tokens":7}}"#
    hear(end)
    hear(end)
    let flow = world.factory.flow(ticket)
    t.check(flow.tokens == 44 && flow.runs == 1, "a ticket adds up its tokens, without those from the cache")
}

private func inheritedTests(_ t: TestRun) async {
    let fresh = World(seed: Seed.fresh)
    fresh.factory.updateSettings { $0.brain = Brain(model: .haiku, thinking: .low) }
    let ticket = fresh.add("Anyone")
    t.equal(fresh.factory.inherited(by: ticket), Inherited(brain: fresh.factory.settings.brain), "in a new project the app default counts for anyone free")
    for agent in fresh.factory.agents { t.equal(fresh.factory.brain(for: ticket, by: agent), fresh.factory.settings.brain, "and for \(agent.name)") }
    fresh.factory.start(ticket.id)
    await fresh.advance(World.step)
    t.equal(fresh.run(ticket).job.brain, fresh.factory.settings.brain, "what was shown is what runs")

    let world = World()
    world.factory.updateSettings { $0.brain = Brain(model: .haiku, thinking: .low) }
    let open = world.add("Open"), chosen = world.add("Chosen", agentID: "grape")
    world.factory.edit(world.agent("biscuit")) { $0.brain = BrainOverride(model: .fable, thinking: .max) }
    t.check(!world.factory.inherited(by: open).isModelOpen, "a reviewer's choice says nothing about a build")
    world.factory.edit(world.agent("grape")) { $0.brain.model = .opus }
    let some = world.factory.inherited(by: open)
    t.check(some.isModelOpen && some.modelSource == "agent default" && !some.isThinkingOpen && some.thinkingSource == "app default" && some.brain.thinking == .low,
            "when the workers differ in the model it is open, and only that")
    t.equal(world.factory.inherited(by: chosen), Inherited(brain: Brain(model: .opus, thinking: .low), modelSource: "agent default"), "with one chosen it is certain")
    world.factory.edit(world.agent("peach")) { $0.brain.model = .opus }
    t.equal(world.factory.inherited(by: open), Inherited(brain: Brain(model: .opus, thinking: .low), modelSource: "agent default"), "and when all of them agree")
    world.factory.edit(open) { $0.brain.model = .sonnet }
    t.equal(world.factory.inherited(by: open).brain.model, .opus, "the ticket's own choice is not part of what it inherits")
    for id in ["grape", "peach"] { world.factory.deleteAgent(id) }
    t.equal(world.factory.inherited(from: nil), Inherited(brain: world.factory.settings.brain), "without workers only the default is left")
}

private final class Flag { var isSet = false }

/// Closes the board and gives it a moment. Returns whether that was enough.
private func closes(_ world: World) async -> (isQuick: Bool, closing: Task<Void, Never>) {
    let closed = Flag()
    let closing = Task {
        await world.factory.close()
        closed.isSet = true
    }
    for _ in 0..<500 where !closed.isSet { await Task.yield() }
    return (closed.isSet, closing)
}

private func hangingTests(_ t: TestRun) async {
    let setups: [(ScriptedWorkshop.Kind, (World) async -> Void)] = [
        (.refresh, { world in
            _ = await world.ready()
            world.workshop.holding = [.refresh]
            await world.advance(Rules.poll)
        }),
        (.prepare, { world in
            world.workshop.holding = [.prepare]
            world.factory.start(world.add("Slow").id)
            await world.advance(World.step)
        }),
        (.check, { world in
            world.workshop.holding = [.check]
            _ = await world.delivered()
        }),
        (.diff, { world in
            world.workshop.holding = [.diff]
            _ = await world.reviewing()
        }),
    ]
    for (kind, setup) in setups {
        let world = World(check: "make")
        await setup(world)
        t.equal(world.workshop.held, 1, "\(kind) hangs")
        let (isQuick, closing) = await closes(world)
        t.check(isQuick, "quitting does not wait for \(kind)")
        world.workshop.holding = []
        world.workshop.release(kind)
        await closing.value
        t.equal(world.clock.pending, 0, "\(kind) leaves no timer")
        let later = World(folder: world.folder, check: "make", workshop: world.workshop, clock: world.clock)
        await later.advance(World.step)
        t.equal(problems(in: later), [], "\(kind) leaves a sound board")
    }
}

/// While the size of a change was measured, the wait for a stopped agent was forgotten.
private func stoppedAgentTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.building(), run = world.run(ticket)
    world.workshop.work(on: ticket.place!.branch, to: DiffSize(files: 1, additions: 9, deletions: 1))
    world.workshop.holding = [.size]
    run.emit(.touchedFiles)
    await world.advance(Rules.measure)
    t.equal(world.workshop.held, 1, "the size is being measured")
    world.workshop.holding = []
    run.isSlowToGo = true
    world.factory.stop(ticket.id)
    await world.advance(0.5)
    t.check(run.isStopped && world.workshop.held == 0, "that is broken off with the run")
    world.factory.move(ticket.id, to: .review)
    await world.advance(1)
    t.equal(world.workshop.count(.commit), 0, "nothing is saved while the stopped agent may still write")
    run.isSlowToGo = false
    await world.advance(World.step)
    t.check(world.workshop.count(.commit) == 1 && ticket.status == .review, "and then it is")
    t.check(world.workshop.overlaps.isEmpty && problems(in: world) == [], "sound")
}
