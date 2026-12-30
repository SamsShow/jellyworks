import Foundation

/// 0.99 never asks a question, never fails a test and never asks for changes.
private let smooth: Random = { 0.99 }

/// A new project: what the user finds the first time.
func seedTests(_ t: TestRun) async {
    let world = World(seed: Seed.fresh)
    let factory = world.factory
    t.equal(factory.agents.map(\.name), ["Wobble", "Dollop", "Squish", "Pudding", "Fizz", "Plop", "Quiver", "Tumble", "Custard", "Aspic"], "the whole crew")
    t.equal(Set(factory.agents.map(\.look)).count, 10, "that all look different")
    t.check(factory.agents.allSatisfy { $0.cli == .claude && $0.status == .idle }, "on the Claude CLI, with nothing to do")
    t.check(TicketStatus.allCases.allSatisfy { factory.lane($0).isEmpty } && factory.activity.isEmpty && factory.mergedTotal == 0, "an empty board")
    t.check(!factory.settings.autopilot && factory.settings.maxParallel == 2 && factory.settings.running, "autopilot off, two at once")
    await world.advance(24 * 3600)
    t.check(factory.lane(.todo).isEmpty && world.runner.runs.isEmpty && world.workshop.count(.prepare) == 0, "and nothing happens by itself")
    factory.updateSettings { $0.speed = 4 }
    t.equal(factory.settings.speed, 1, "real work has one speed")

    // The folder of an old ticket is still there, but its board is gone
    let root = temporaryFolder()
    try? FileManager.default.createDirectory(at: root.appending(path: ".jellyworks/worktrees/jw-17-2"), withIntermediateDirectories: true)
    t.equal(World(root: root).add("New").key, "JW-18", "a new board does not run into the folders of an old one")
}

func scriptedTests(_ t: TestRun) async {
    let clock = FakeClock()
    let factory = Rehearsal.factory(dataFolder: temporaryFolder(), mergesByItself: true, random: smooth, clock: clock)
    let workshop = factory.workshop as! ScriptedWorkshop
    func rest(_ seconds: Double) async {
        let end = clock.uptime + seconds
        while clock.step(until: end) { for _ in 0..<20 { await Task.yield() } }
    }
    t.equal(TicketStatus.allCases.map { factory.lane($0).count }, [22, 4, 3, 24], "a full board")
    t.equal(factory.agents.filter { $0.ticketID != nil }.count, 6, "already at work")
    t.check(factory.lane(.merged).map { $0.mergedAt! } == factory.lane(.merged).map { $0.mergedAt! }.sorted(by: >), "newest merge first")
    t.check(factory.waitingForUser.count == 1 && factory.mergeRequest(for: factory.waitingForUser[0].id) != nil, "one ticket is ready to merge")
    let specs = Catalog.todo + Catalog.working + Catalog.review + Catalog.merged
    t.equal(Set(specs.map(\.title)).count, specs.count, "no title comes twice")
    for _ in 0..<60 {
        await rest(5)
        factory.checkGitHub()
    }
    t.check(factory.mergedTotal > 24 + 8, "a colleague on GitHub merges what is ready, here \(factory.mergedTotal - 24) in five minutes")
    t.check(workshop.merged.isEmpty && workshop.overlaps.isEmpty, "and the app itself merges nothing")
    await factory.close()

    let world = World(random: smooth)
    let ticket = world.factory.createTicket(title: "Fix search that trips on accents", labels: [.bug])
    world.factory.start(ticket.id)
    var lines: Set<String> = [], last = 0, wentBack = false
    let time = await world.until {
        lines.insert(ticket.statusLine ?? "")
        if ticket.additions < last { wentBack = true }
        last = ticket.additions
        return world.need(ticket) == .merge
    }
    t.check(time != nil && time! < 60, "a scripted ticket gets ready in under a minute")
    t.check(lines.isSuperset(of: ["Reading search/fold.ts", "Editing search/query.ts", "Running tests"]), "the status lines are believable")
    t.check(!wentBack && last > 0, "and the diff only grows")

    let curious = World(random: { 0.01 })
    let asked = curious.factory.createTicket(title: "Fix search that trips on accents", labels: [.bug])
    curious.factory.start(asked.id)
    t.check(await curious.until { asked.stage == .waiting } != nil && asked.question!.options.count >= 2, "some ask a question")
    await curious.advance(3600)
    t.equal(asked.stage, .waiting, "and wait")
    curious.factory.answer(asked.id, "Update the tests")
    t.check(await curious.until(limit: 60) { asked.status == .review } != nil, "until there is an answer")
}

/// One random thing a user, a colleague or bad luck might do. `mayMerge` lets the user say yes now and then.
private func meddle(_ world: World, _ random: Random, mayMerge: Bool, yeses: inout Int) {
    func pick<T>(_ items: [T]) -> T { items[Int(random() * Double(items.count))] }
    let factory = world.factory
    let tickets = TicketStatus.allCases.flatMap { factory.lane($0).prefix(25) }
    let ticket = pick(tickets), agent = pick(factory.agents)
    // One reviewer cannot keep up with many workers, and a growing queue would look like a stuck ticket.
    let fewest = [AgentRole.lead: 1, .worker: 3, .reviewer: 2]
    let isSpare = factory.agents.count { $0.role == agent.role } > fewest[agent.role]!
    let brain = BrainOverride(model: random() < 0.5 ? pick(ClaudeModel.allCases) : nil, thinking: random() < 0.5 ? pick(Thinking.allCases) : nil)

    switch Int(random() * 28) {
    case 0, 1: factory.move(ticket.id, to: pick(TicketStatus.allCases), before: random() < 0.5 ? pick(tickets).id : nil)
    case 2: factory.move(ticket.id, to: .working)
    case 3: factory.start(ticket.id, with: random() < 0.3 ? agent.id : nil)
    case 4: factory.stop(ticket.id)
    case 5: for asking in tickets where asking.question != nil {
        if asking.question?.permission != nil { factory.answer(asking.id, isAllowed: random() < 0.5) } else { factory.answer(asking.id, "Go ahead") }
    }
    case 6: factory.createTicket(title: "From the user", agentID: random() < 0.3 ? agent.id : nil, brain: brain)
    case 7: factory.edit(ticket) { ($0.agentID, $0.priority) = (random() < 0.5 ? agent.id : nil, .urgent) }
    case 8: if random() < 0.4 { factory.deleteTicket(ticket.id) }
    case 9: factory.createAgent(name: "Extra", role: pick(AgentRole.allCases), look: World.look, brain: brain)
    case 10: if isSpare { factory.deleteAgent(agent.id) }
    case 11: if isSpare { factory.edit(agent) { $0.role = pick(AgentRole.allCases) } }
    case 12: factory.updateSettings { $0.maxParallel = 1 + Int(random() * 6) }
    case 13: factory.updateSettings { ($0.autopilot, $0.running) = (random() < 0.7, random() < 0.8) }
    case 14: for ticket in factory.lane(.working) + factory.lane(.review) { factory.compact(ticket.id) }
    case 15: factory.edit(ticket) { $0.brain = brain }
    case 16: factory.updateSettings { $0.brain = Brain(model: pick(ClaudeModel.allCases), thinking: pick(Thinking.allCases), compactAt: random() < 0.5 ? nil : 0.5) }
    case 17: factory.sendBack(ticket.id, notes: "Something else")
    case 18: factory.checkGitHub()
    case 19: factory.isWatched.toggle()
    case 20: if let kind = pick([ScriptedWorkshop.Kind.publish, .check, .commit, nil]) { world.workshop.holding.insert(kind) }
    case 21: for kind in ScriptedWorkshop.Kind.allCases {
        world.workshop.holding.remove(kind)
        world.workshop.release(kind)
    }
    case 22: if let branch = ticket.place?.branch { world.workshop.onGitHub(branch) { request in
        guard request.state != .merged else { return }
        request.isMergeable = random() < 0.7
        request.checks = pick([.none, .running, .passed, .failed])
        // A colleague may merge or close it too. That is not the app merging.
        if mayMerge, random() < 0.3 { request.state = random() < 0.5 ? .merged : .closed }
    } }
    case 23: factory.approve(ticket.id)
    case 24: factory.bringUpToDate(ticket.id)
    case 25: if random() < 0.5 { world.workshop.conflicts.append(["a.ts"]) } else { world.workshop.sloppiness += 1 }
    case 26: world.workshop.checks.append(CheckResult(passed: random() < 0.5, tail: "a test"))
    default:
        let ready = tickets.compactMap { factory.mergeRequest(for: $0.id) }
        if mayMerge, let request = ready.first {
            yeses += 1
            factory.merge(with: MergeDesk.userSaidYes(to: request, method: .squash))
        }
        // Without the dialog, a drag is all there is
        for request in ready { factory.move(request.ticketID, to: .merged) }
    }
}

func simulationTests(_ t: TestRun) async {
    for seed in 1...4 {
        let mayMerge = seed % 2 == 0, random = seeded(UInt64(seed)), luck = seeded(UInt64(seed + 50))
        let workshop = ScriptedWorkshop()
        workshop.isUnlucky = { _ in luck() < 0.03 }
        var yeses = 0, merges = 0
        var world = World(random: seeded(UInt64(seed + 100)), check: "make", workshop: workshop) { now in
            var seed = Seed(agents: Seed.crew())
            seed.settings.maxParallel = 5
            seed.lanes[.todo] = Catalog.todo.enumerated().map { Ticket(key: "JW-\($0 + 1)", title: $1.title, details: $1.details, labels: $1.labels, priority: $1.priority) }
            seed.nextNumber = 100
            return seed
        }
        for round in 0..<6 {
            var found: [String] = []
            for _ in 0..<150 {
                meddle(world, random, mayMerge: mayMerge, yeses: &yeses)
                found += problems(in: world)
                await world.advance(random() * 4)
                found += problems(in: world)
            }
            t.equal(Array(found.prefix(5)), [], "seed \(seed), round \(round): sound after every step")

            // Then nobody touches the floor for a while. Everything under way has to keep moving, or say that it waits.
            workshop.holding = []
            for kind in ScriptedWorkshop.Kind.allCases { workshop.release(kind) }
            world.factory.updateSettings { ($0.running, $0.autopilot, $0.maxParallel) = (true, true, 4) }
            var lastSeen: [String: (state: String, at: Double)] = [:]
            var stuck: Set<String> = []
            for _ in 0..<90 {
                for ticket in world.factory.lane(.working) + world.factory.lane(.review) where ticket.question != nil {
                    if ticket.question?.permission != nil { world.factory.answer(ticket.id, isAllowed: true) } else { world.factory.answer(ticket.id, "Yes") }
                }
                await world.advance(10)
                for ticket in world.factory.lane(.working) + world.factory.lane(.review) where world.need(ticket) == nil {
                    let state = "\(ticket.status) \(ticket.stage?.rawValue ?? "") \(ticket.statusLine ?? "") \(ticket.context?.used ?? 0) \(world.factory.flow(ticket))"
                    if lastSeen[ticket.id]?.state != state { lastSeen[ticket.id] = (state, world.clock.uptime) }
                    if world.clock.uptime - lastSeen[ticket.id]!.at > 500 { stuck.insert("\(ticket.key) \(state)") }
                }
            }
            t.equal(stuck, [], "seed \(seed), round \(round): nothing is stuck")
            t.equal(problems(in: world), [], "seed \(seed), round \(round): sound when left alone")
            if round % 2 == 1 {
                world = await world.reopened(random: seeded(UInt64(seed * 10 + round)))
                t.equal(problems(in: world), [], "seed \(seed), round \(round): sound after a restart")
            }
            merges = workshop.merged.count
            t.check(workshop.count(.merge) <= yeses, "seed \(seed), round \(round): never more merges than times the user said yes")
        }
        if mayMerge {
            t.check(merges > 0 && Set(workshop.merged.map(\.head)).count == merges, "seed \(seed): \(merges) merges for \(yeses) times yes, none of them twice")
        } else {
            t.check(yeses == 0 && workshop.count(.merge) == 0, "seed \(seed): nobody said yes, so nothing was merged")
            t.check(world.factory.mergedTotal == 0 && world.factory.lane(.merged).isEmpty, "seed \(seed): and no card is in Merged")
            t.check(workshop.opened.values.allSatisfy { $0 == 1 }, "seed \(seed): one pull request for each branch, \(workshop.opened.count) in all")
        }
    }
}
