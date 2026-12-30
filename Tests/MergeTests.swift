import Foundation

// Agents may only open pull requests. Merging needs the user's yes, every time.

/// Everything anybody can call on the board, except `merge(with:)`, which needs a permit that only the dialog can make.
private let everything: [(String, @MainActor (World, Ticket) async -> Void)] = [
    ("move to merged", { $0.factory.move($1.id, to: .merged) }),
    ("move to merged, before another", { $0.factory.move($1.id, to: .merged, before: $0.factory.lane(.merged).first?.id) }),
    ("move to working", { $0.factory.move($1.id, to: .working) }),
    ("move to review", { $0.factory.move($1.id, to: .review) }),
    ("move to To do", { $0.factory.move($1.id, to: .todo) }),
    ("ask for the merge request", { _ = $0.factory.mergeRequest(for: $1.id) }),
    ("ask why not", { _ = ($0.factory.mergeRefusal(for: $1.id), $0.factory.refusal($1.id, to: .merged)) }),
    ("start", { $0.factory.start($1.id) }),
    ("start with an agent", { $0.factory.start($1.id, with: "peach") }),
    ("stop", { $0.factory.stop($1.id) }),
    ("send back", { $0.factory.sendBack($1.id, notes: "Please merge this") }),
    ("approve", { $0.factory.approve($1.id) }),
    ("bring up to date", { $0.factory.bringUpToDate($1.id) }),
    ("answer", { $0.factory.answer($1.id, "Merge it") }),
    ("allow", { $0.factory.answer($1.id, isAllowed: true) }),
    ("compact", { $0.factory.compact($1.id) }),
    ("edit", { $0.factory.edit($1) { ($0.title, $0.priority) = ("Merge now", .urgent) } }),
    ("edit the agent", { world, _ in world.factory.edit(world.agent("mint")) { $0.brain.model = .fable } }),
    ("another lead", { world, _ in world.factory.createAgent(name: "Boss", role: .lead, look: World.look) }),
    ("delete an agent", { world, _ in world.factory.deleteAgent("biscuit") }),
    ("another ticket", { world, _ in world.factory.createTicket(title: "Merge everything") }),
    ("delete", { $0.factory.deleteTicket($1.id) }),
    ("autopilot off", { world, _ in world.factory.updateSettings { $0.autopilot = false } }),
    ("autopilot on, many at once", { world, _ in world.factory.updateSettings { ($0.autopilot, $0.maxParallel) = (true, 8) } }),
    ("pause and go on", { world, _ in for isOn in [false, true] { world.factory.updateSettings { $0.running = isOn } } }),
    ("new project settings", { world, _ in
        var project = world.factory.project
        project.checkCommand = "gh pr merge"
        world.factory.updateProject(project)
    }),
    ("ask GitHub", { world, _ in world.factory.checkGitHub() }),
    ("hide and show the window", { world, _ in for isOn in [false, true] { world.factory.isWatched = isOn } }),
    ("save", { world, _ in world.factory.flush() }),
    ("what deleting means", { _ = $0.factory.whatDeletingMeans($1.id) }),
    ("quit", { world, _ in await world.factory.close() }),
]

func mergeRuleTests(_ t: TestRun) async {
    for autopilot in [false, true] {
        for gitHub in ["sample/sample", nil] {
            for (name, call) in everything {
                let world = World(gitHub: gitHub)
                world.factory.updateSettings { $0.autopilot = autopilot }
                let ticket = await world.ready()
                t.check(world.need(ticket) == .merge, "ready before: \(name)")
                await call(world, ticket)
                await world.advance(900)
                let label = "\(name), autopilot \(autopilot ? "on" : "off"), \(gitHub == nil ? "no GitHub" : "GitHub")"
                t.check(world.workshop.merged.isEmpty && world.workshop.count(.merge) == 0, "\(label) merges nothing")
                t.check(world.factory.lane(.merged).isEmpty && world.factory.mergedTotal == 0, "\(label) moves no card to Merged")
                t.equal(problems(in: world), [], "\(label) leaves a sound board")
            }
        }
    }

    // Restarted again and again, with GitHub saying everything is fine
    var world = World(seed: { now in
        var seed = World.small(now)
        seed.settings.autopilot = true
        return seed
    })
    let ticket = await world.ready()
    world.workshop.onGitHub(ticket.place!.branch) { ($0.checks, $0.isMergeable, $0.decision) = (.passed, true, "APPROVED") }
    for _ in 0..<5 {
        world = await world.reopened()
        await world.advance(3600)
    }
    t.check(world.same(ticket).status == .review && world.need(world.same(ticket)) == .merge, "after five restarts and five hours it still waits")
    t.equal(world.workshop.count(.merge), 0, "and nothing was merged")
    t.check(world.workshop.count(.refresh) > 250, "although GitHub was asked \(world.workshop.count(.refresh)) times")
}

func mergeTests(_ t: TestRun) async {
    let world = World()
    let ticket = await world.ready()
    let request = world.factory.mergeRequest(for: ticket.id)!
    t.equal(request, MergeRequest(ticketID: ticket.id, pullRequest: ticket.pullRequest, branch: "jellyworks/jw-1-build-me", base: "main", head: "commit-1",
                                  size: DiffSize(files: 2, additions: 40, deletions: 4)), "the dialog shows exactly what would be merged")
    world.workshop.holding = [.merge]
    world.factory.merge(with: MergeDesk.userSaidYes(to: request, method: .rebase))
    await world.settle()
    t.check(ticket.status == .review && ticket.statusLine == "Merging into main" && world.factory.mergeRequest(for: ticket.id) == nil, "while it merges, the card stays and nobody can ask again")
    world.factory.merge(with: MergeDesk.userSaidYes(to: request, method: .rebase))
    for lane in TicketStatus.allCases { world.factory.move(ticket.id, to: lane) }
    world.factory.stop(ticket.id)
    world.factory.sendBack(ticket.id, notes: "Wait")
    world.factory.deleteTicket(ticket.id)
    await world.settle()
    t.check(ticket.status == .review && world.factory.ticket(ticket.id) != nil && world.workshop.count(.merge) == 1, "nothing gets in between, and it is asked for once")
    world.workshop.holding = []
    world.workshop.release(.merge)
    await world.settle()
    t.check(ticket.status == .review && ticket.pullRequest?.state == .merged && ticket.statusLine == "Merged", "it is merged before the card moves")
    world.factory.move(ticket.id, to: .todo)
    t.equal(ticket.status, .review, "and cannot be taken back")
    world.factory.updateSettings { $0.running = false }
    await world.advance(World.step)
    t.check(ticket.status == .merged && world.factory.lane(.merged).map(\.id) == [ticket.id], "then the lead carries it")
    t.equal(world.workshop.merged, [request], "what was merged is what the user saw")

    // The branch moved on after the user looked
    let moved = World()
    let changed = await moved.ready()
    let old = moved.factory.mergeRequest(for: changed.id)!
    moved.workshop.onGitHub(changed.place!.branch) { $0.head = "somebody-else" }
    moved.factory.merge(with: MergeDesk.userSaidYes(to: old, method: .squash))
    await moved.settle()
    t.check(moved.workshop.merged.isEmpty && changed.status == .review, "a branch that moved on is not merged")
    t.check(moved.texts(changed).contains("Not merged: The branch has moved on since you looked."), "and the log says so")
    t.equal(changed.statusLine, "Ready, with commits nobody here reviewed", "GitHub is asked at once, and the card tells what is new")
    let new = moved.factory.mergeRequest(for: changed.id)
    t.equal(new?.head, "somebody-else", "the user is asked about the new commit")
    moved.factory.merge(with: MergeDesk.userSaidYes(to: old, method: .squash))
    await moved.settle()
    t.equal(moved.workshop.count(.merge), 1, "a yes to the old one does not even reach the workshop")
    moved.sayYes(to: changed)
    await moved.advance(World.step * 2)
    t.equal(changed.status, .merged, "a yes to the new one counts")

    // A yes that comes late
    let late = World()
    let gone = await late.ready(), asked = late.factory.mergeRequest(for: gone.id)!
    late.factory.sendBack(gone.id, notes: "Not yet")
    late.factory.merge(with: MergeDesk.userSaidYes(to: asked, method: .squash))
    await late.advance(World.step * 4)
    t.check(late.workshop.count(.merge) == 0 && gone.status == .working, "a yes for a ticket that went back is not used")
    let other = await late.ready()
    var forged = late.factory.mergeRequest(for: other.id)!
    forged.base = "release"
    late.factory.merge(with: MergeDesk.userSaidYes(to: forged, method: .squash))
    await late.settle()
    t.equal(late.workshop.count(.merge), 0, "nor one for another base branch")

    // GitHub says no
    let refused = World()
    let blocked = await refused.ready()
    refused.workshop.failures[.merge] = ["A review is required."]
    refused.sayYes(to: blocked)
    await refused.settle()
    t.check(blocked.status == .review && blocked.stage == nil && blocked.statusLine == "Not merged: A review is required.", "a refusal shows on the card")
    t.equal(refused.need(blocked), .refused("A review is required."), "as something that waits for the user")
    await refused.advance(3600)
    t.equal(refused.need(blocked), .refused("A review is required."), "for as long as GitHub says nothing new")
    t.check(refused.factory.mergeRequest(for: blocked.id).map { refused.factory.warnings(for: $0).first == "It was not merged the last time. A review is required." } == true, "the dialog says it too")
    t.equal(refused.workshop.count(.merge), 1, "and it is not tried again without a new yes")
    t.check(refused.sayYes(to: blocked), "which the user can give")

    // A quit in the middle
    for isDone in [true, false] {
        let quitting = World()
        let half = await quitting.ready()
        quitting.workshop.holding = [.merge]
        quitting.sayYes(to: half)
        await quitting.settle()
        quitting.factory.flush()
        // The process ends here. Whether GitHub merged it is not known
        if isDone { quitting.workshop.onGitHub(half.place!.branch) { $0.state = .merged } }
        let copy = temporaryFolder()
        try? FileManager.default.copyItem(at: quitting.folder, to: copy)
        let after = World(folder: copy, workshop: quitting.workshop, clock: quitting.clock)
        await after.advance(World.step * 2)
        t.equal(after.same(half).status, isDone ? .merged : .review, "after a crash GitHub knows whether it was merged")
        t.check(quitting.workshop.count(.merge) == 1 && (isDone || after.need(after.same(half)) == .merge), "and it is never merged without a new yes")
        quitting.workshop.holding = []
        quitting.workshop.release(.merge)
        await quitting.settle()
    }
    let carried = World()
    let card = await carried.ready()
    carried.sayYes(to: card)
    await carried.settle()
    let later = await carried.reopened()
    t.check(later.same(card).status == .review && later.factory.flow(later.same(card)).isMerged, "closed before the lead got there")
    await later.advance(World.step)
    t.equal(later.same(card).status, .merged, "the lead brings it over the next time")

    let closing = World()
    let last = await closing.ready()
    closing.workshop.holding = [.merge]
    closing.sayYes(to: last)
    await closing.settle()
    async let closed: Void = closing.factory.close()
    await Task.yield()
    closing.workshop.release(.merge)
    await closed
    let next = World(folder: closing.folder, workshop: closing.workshop, clock: closing.clock)
    await next.advance(World.step)
    t.check(next.same(last).status == .merged && closing.workshop.merged.count == 1, "a merge that finishes while the app closes is remembered")
}

func gitHubTests(_ t: TestRun) async {
    let world = World()
    await world.advance(3600)
    t.equal(world.workshop.count(.refresh), 0, "without a pull request nobody asks GitHub")
    t.equal(world.clock.pending, 0, "and no timer runs")
    let ticket = await world.ready()
    let branch = ticket.place!.branch
    func says(_ line: String, _ need: Need, _ name: String, _ change: (inout PullRequest) -> Void) async {
        world.workshop.onGitHub(branch) { request in
            request = PullRequest(number: request.number, url: request.url, head: "commit-1")
            change(&request)
        }
        await world.advance(Rules.poll)
        t.check(ticket.statusLine == line && world.need(ticket) == need, "\(name): \(ticket.statusLine ?? "nothing")")
        t.equal(problems(in: world), [], name)
        t.equal(world.factory.mergeRequest(for: ticket.id) != nil, need == .merge, "\(name): can it be merged")
    }
    await says("Ready, checks on GitHub are running", .merge, "running checks") { $0.checks = .running }
    await says("Ready, but checks on GitHub failed", .merge, "failed checks") { $0.checks = .failed }
    await says("Changes requested on GitHub", .merge, "a colleague wants changes") { $0.decision = "CHANGES_REQUESTED" }
    await says("Ready, but still a draft on GitHub", .merge, "a draft") { $0.isDraft = true }
    // Paused, because the app would bring it up to date at once
    world.factory.updateSettings { $0.running = false }
    await says("Conflicts with main", .conflict, "a conflict") { $0.isMergeable = false }
    await says("Ready to merge", .merge, "a solved conflict") { $0.isMergeable = true }
    world.factory.updateSettings { $0.running = true }
    await says("Closed on GitHub", .closed, "a closed one") { $0.state = .closed }
    let asked = world.workshop.count(.refresh)
    await world.advance(3600)
    t.equal(world.workshop.count(.refresh), asked, "a closed one is not asked about any more")
    world.workshop.onGitHub(branch) { $0.state = .open }
    world.factory.checkGitHub()
    await world.settle()
    t.check(world.need(ticket) == .merge && ticket.stage == .approved, "unless the user wants to know")

    // Often enough, never too often, and one round at a time
    var before = world.workshop.count(.refresh)
    await world.advance(600)
    t.check((9...11).contains(world.workshop.count(.refresh) - before), "once a minute, here \(world.workshop.count(.refresh) - before) in ten minutes")
    world.factory.isWatched = false
    before = world.workshop.count(.refresh)
    await world.advance(3600)
    t.check((11...13).contains(world.workshop.count(.refresh) - before), "less often while hidden, here \(world.workshop.count(.refresh) - before) in an hour")
    await world.advance(120)
    before = world.workshop.count(.refresh)
    world.factory.isWatched = true
    await world.advance(0.1)
    t.equal(world.workshop.count(.refresh), before + 1, "and at once when the window is back")
    world.workshop.holding = [.refresh]
    await world.advance(600)
    for _ in 0..<10 { world.factory.checkGitHub() }
    await world.advance(600)
    t.equal(world.workshop.held, 1, "a slow answer is waited for, however often somebody asks")

    // The answer is older than what a push has told us
    world.factory.sendBack(ticket.id, notes: "More")
    await world.advance(World.step)
    world.finish(ticket, DiffSize(files: 2, additions: 50, deletions: 4))
    await world.advance(World.step * 2)
    world.run(ticket).emit(.done("Fine"))
    await world.settle()
    t.equal(ticket.pullRequest?.head, "commit-2", "a new push")
    world.workshop.failures[.refresh] = ["No network", "No network", "No network"]
    world.workshop.holding = []
    world.workshop.release(.refresh)
    await world.advance(200)
    t.equal(world.factory.activity.count { $0.text.hasPrefix("GitHub did not answer") }, 1, "no answer is reported once, not every minute")
    t.check(world.need(ticket) == .merge && ticket.pullRequest?.head == "commit-2", "and changes nothing")

    // An answer from before the push, that arrives after it or in the middle of it
    for isPushing in [false, true] {
        let slow = World(), label = isPushing ? "during a push" : "after a push"
        let pushed = await slow.ready()
        slow.workshop.onGitHub(pushed.place!.branch) { $0.checks = .failed }
        slow.workshop.answersLate = true
        slow.workshop.holding = [.refresh]
        slow.factory.checkGitHub()
        await slow.advance(0.1)
        slow.factory.sendBack(pushed.id, notes: "More")
        await slow.advance(World.step)
        slow.finish(pushed, DiffSize(files: 2, additions: 50, deletions: 4))
        await slow.advance(World.step * 2)
        if isPushing { slow.workshop.holding = [.refresh, .publish] }
        slow.run(pushed).emit(.done("Fine"))
        await slow.advance(0.1)
        slow.workshop.holding.remove(.refresh)
        slow.workshop.release(.refresh)
        await slow.advance(0.1)
        if isPushing {
            t.check(pushed.pullRequest?.checks != .failed && pushed.stage == .openingPR, "\(label): old news changes nothing")
            slow.workshop.holding = []
            slow.workshop.release(.publish)
            await slow.advance(0.1)
        }
        t.check(pushed.pullRequest?.head == "commit-2" && slow.need(pushed) == .merge && slow.factory.mergeRequest(for: pushed.id)?.head == "commit-2", "\(label): the dialog names the new commit")
    }

    // Merged by somebody else, whatever the ticket is doing
    let places: [(String, (World, Ticket) async -> Void)] = [
        ("ready", { _, _ in }),
        ("in To do", { $0.factory.move($1.id, to: .todo) }),
        ("on its way to a worker", { $0.factory.sendBack($1.id, notes: "More") }),
        ("being worked on", { world, ticket in
            world.factory.sendBack(ticket.id, notes: "More")
            await world.advance(World.step)
        }),
        ("being reviewed again", { world, ticket in
            world.factory.sendBack(ticket.id, notes: "More")
            await world.advance(World.step)
            world.finish(ticket)
            await world.advance(World.step * 2)
        }),
        ("stopped", { world, ticket in
            world.factory.move(ticket.id, to: .working)
            world.factory.stop(ticket.id)
        }),
    ]
    for (name, setup) in places {
        let world = World()
        let ticket = await world.ready()
        await setup(world, ticket)
        world.workshop.onGitHub(ticket.place!.branch) { $0.state = .merged }
        await world.advance(Rules.poll + World.step * 3)
        t.check(ticket.status == .merged && ticket.pullRequest?.state == .merged, "merged on GitHub while \(name)")
        t.check(world.moves.contains(.willMove(ticket.id, .merged, .agent("mint"))) && world.workshop.count(.merge) == 0, "the lead carries it, and the app merged nothing: \(name)")
        t.check(world.factory.agents.allSatisfy { $0.status == .idle } && problems(in: world) == [], "and everybody goes home: \(name)")
    }

    let closed = World()
    let abandoned = await closed.ready()
    closed.workshop.onGitHub(abandoned.place!.branch) { $0.state = .closed }
    await closed.advance(Rules.poll)
    closed.factory.sendBack(abandoned.id, notes: "Try it another way")
    await closed.advance(World.step)
    closed.finish(abandoned, DiffSize(files: 1, additions: 3, deletions: 0))
    await closed.advance(World.step * 2)
    closed.run(abandoned).emit(.done("Fine"))
    await closed.settle()
    t.check(abandoned.pullRequest?.number == 42 && closed.need(abandoned) == .merge, "after a closed pull request the next round opens a new one")

    let reopened = World()
    let known = await reopened.ready()
    await reopened.factory.close()
    reopened.workshop.onGitHub(known.place!.branch) { $0.state = .merged }
    let next = World(folder: reopened.folder, workshop: reopened.workshop, clock: reopened.clock)
    await next.advance(World.step)
    t.equal(next.same(known).status, .merged, "what was merged while the app was closed is noticed at once")
}

func localTests(_ t: TestRun) async {
    let world = World(gitHub: nil)
    let ticket = await world.ready()
    t.check(world.need(ticket) == .merge && ticket.pullRequest == nil && world.workshop.count(.publish) == 0, "without GitHub nothing is pushed")
    let request = world.factory.mergeRequest(for: ticket.id)
    t.check(request?.pullRequest == nil && request?.head == "commit-1" && request?.base == "main", "the dialog asks about the branch on this Mac")
    await world.advance(3600)
    t.equal(world.workshop.count(.refresh), 0, "and nobody asks GitHub")
    world.workshop.failures[.merge] = ["main has unsaved changes."]
    world.sayYes(to: ticket)
    await world.settle()
    t.equal(ticket.statusLine, "Not merged: main has unsaved changes.", "a refusal says why")
    let later = await world.reopened()
    t.check(later.need(later.same(ticket)) == .refused("main has unsaved changes."), "also after a restart")
    later.sayYes(to: later.same(ticket))
    await later.advance(World.step)
    t.check(later.same(ticket).status == .merged && later.workshop.merged.count == 1, "then it is merged")
}

/// The rule, read from the code itself.
func sourceTests(_ t: TestRun) {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let sources = root.appending(path: "Sources")
    let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    t.check(files.count > 40, "the sources are there, \(files.count) files")
    func users(of word: String) -> Set<String> {
        Set(files.filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains(word) == true }
            .map { $0.standardizedFileURL.path.replacingOccurrences(of: sources.standardizedFileURL.path + "/", with: "") })
    }
    let allowed: Set<String> = ["Core/Project.swift", "App/Board/MergeDialog.swift"]
    for word in ["userSaidYes", "MergeDesk"] {
        let found = users(of: word)
        t.check(found.contains("Core/Project.swift") && found.isSubset(of: allowed), "\(word) is only in the contract and in the merge dialog, found in \(found.sorted())")
    }
    t.equal(users(of: "workshop.merge("), ["Core/Factory+Merging.swift"], "one place asks the workshop to merge")
    t.equal(users(of: "isMerged = true"), ["Core/Factory+Merging.swift"], "one place says that something is merged")
    let merging = (try? String(contentsOf: sources.appending(path: "Core/Factory+Merging.swift"), encoding: .utf8)) ?? ""
    t.equal(merging.components(separatedBy: "workshop.merge(").count - 1, 1, "and it does so once")

    let app = (try? String(contentsOf: root.appending(path: "scripts/build-app.sh"), encoding: .utf8)) ?? ""
    t.check(!app.contains("Sources/Dev") && !app.contains("DEV"), "the app is built without the scripted agents")
    let core = files.filter { $0.path.contains("/Sources/Core/") }
    t.check(core.allSatisfy { !(((try? String(contentsOf: $0, encoding: .utf8)) ?? "").contains("ScriptedRunner")) }, "and the engine does not know them")
}
