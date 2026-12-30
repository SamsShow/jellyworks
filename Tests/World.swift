import Foundation

/// Time that only moves when a test says so.
final class FakeClock: WallClock {
    private(set) var now = Date(timeIntervalSince1970: 1_800_000_000)
    private(set) var uptime = 0.0
    private var timers: [Int: (at: Double, work: @MainActor () -> Void)] = [:]
    private var nextID = 0

    var pending: Int { timers.count }

    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Cancel {
        let id = nextID
        nextID += 1
        timers[id] = (uptime + seconds, work)
        return { [weak self] in self?.timers[id] = nil }
    }

    func advance(_ seconds: Double) {
        let end = uptime + seconds
        while step(until: end) {}
    }

    /// Goes to the next timer and runs it, or to `end` when there is none before that. Returns whether there may be more.
    func step(until end: Double) -> Bool {
        guard let next = timers.filter({ $0.value.at <= end }).min(by: { ($0.value.at, $0.key) < ($1.value.at, $1.key) }) else {
            set(end)
            return false
        }
        timers[next.key] = nil
        set(max(uptime, next.value.at))
        next.value.work()
        return true
    }

    /// Time goes on, but no timer does.
    func sleep(_ seconds: Double) { now += seconds }

    private func set(_ time: Double) {
        now += time - uptime
        uptime = time
    }
}

/// The same numbers every time for the same seed (splitmix64).
func seeded(_ seed: UInt64) -> Random {
    var state = seed
    return {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((mixed ^ (mixed >> 31)) >> 11) / Double(1 << 53)
    }
}

/// A runner the test drives by hand.
final class ManualRunner: AgentRunner {
    final class Run: RunHandle {
        let job: RunJob
        let emit: (RunEvent) -> Void
        var answers: [Answer] = []
        var told: [String] = []
        var brains: [Brain] = []
        var approvals: [Bool] = []
        var compactions = 0
        var isStopped = false
        /// It ends before it reads what the user says.
        var isDeaf = false
        /// A real agent needs a moment to go after it was stopped.
        var isSlowToGo = false

        init(_ job: RunJob, _ emit: @escaping (RunEvent) -> Void) {
            self.job = job
            self.emit = emit
        }

        func answer(_ answer: Answer) { answers.append(answer) }
        func approveCommands(_ isOn: Bool) { approvals.append(isOn) }
        func tell(_ text: String) {
            told.append(text)
            if !isDeaf { emit(.heard(text)) }
        }
        func compact() { compactions += 1 }
        func use(_ brain: Brain) { brains.append(brain) }
        func stop() { isStopped = true }
        func ended() async { while isSlowToGo { await Task.yield() } }
    }

    private(set) var runs: [Run] = []

    func start(_ job: RunJob, emit: @escaping (RunEvent) -> Void) -> any RunHandle {
        let run = Run(job, emit)
        runs.append(run)
        return run
    }
}

/// Holds every folder of this test run. The test program takes it away at the end.
let testFolder = FileManager.default.temporaryDirectory.appending(path: "jellyworks-tests-\(UUID().uuidString)")

func temporaryFolder() -> URL { testFolder.appending(path: UUID().uuidString) }

/// One board with its own clock, folder and scripted workshop. It is kept alive so late timers always find it.
final class World {
    enum Move: Equatable { case willMove(String, TicketStatus, Actor), didChange }

    /// A flight or a carry, and a little more because timers are rounded up.
    static let step = Rules.fetch + 0.1
    static let look = JellyLook(color: .mint, shape: .bun, accessory: .none)

    let folder: URL
    let clock: FakeClock
    let runner = ManualRunner()
    let workshop: ScriptedWorkshop
    let factory: Factory
    var moves: [Move] = []

    /// With a random source the scripted runner plays. Without one the test drives the runs.
    init(folder: URL = temporaryFolder(), random: Random? = nil, gitHub: String? = "sample/sample", check: String? = nil,
         workshop: ScriptedWorkshop = ScriptedWorkshop(), clock: FakeClock = FakeClock(), root: URL? = nil,
         seed: @escaping @MainActor (Date) -> Seed = World.small) {
        self.folder = folder
        self.workshop = workshop
        self.clock = clock
        let project = Project(id: "test", name: "Test", root: root ?? folder.appending(path: "project"), baseBranch: "main",
                              remote: gitHub == nil ? nil : "origin", gitHub: gitHub, checkCommand: check)
        let scripted = random.map { ScriptedRunner(workshop: workshop, scheduler: Scheduler(clock: clock), random: $0) }
        factory = Factory(project: project, dataFolder: folder, workshop: workshop, runner: scripted ?? runner, clock: clock, seed: seed)
        factory.willMove = { [unowned self] in moves.append(.willMove($0.id, $1, $2)) }
        factory.didChange = { [unowned self] in moves.append(.didChange) }
    }

    /// The same board after a quit. GitHub and the worktrees are still as they were.
    func reopened(random: Random? = nil) async -> World {
        await factory.close()
        return again(random: random)
    }

    /// The same after a crash: nobody closed anything, only what was on disk counts.
    func crashed() -> World {
        factory.flush()
        return again(random: nil)
    }

    private func again(random: Random?) -> World {
        World(folder: folder, random: random, gitHub: factory.project.gitHub, check: factory.project.checkCommand, workshop: workshop, clock: clock)
    }

    /// One lead, two workers, one reviewer, an empty board and autopilot off.
    static func small(_ now: Date) -> Seed {
        let crew: [(String, AgentRole)] = [("mint", .lead), ("grape", .worker), ("peach", .worker), ("biscuit", .reviewer)]
        var seed = Seed(agents: crew.map { Agent(id: $0, name: $0.capitalized, role: $1, look: look) })
        (seed.settings.autopilot, seed.settings.maxParallel) = (false, 5)
        return seed
    }

    // MARK: Time

    /// Lets everything finish that the workshop was asked for and does not hold back.
    func settle() async {
        var quiet = 0, last = -1
        while quiet < 12, factory.errandsUnderWay > 0 || quiet < 2 {
            await Task.yield()
            let now = factory.errandsUnderWay + ScriptedWorkshop.Kind.allCases.reduce(0) { $0 + workshop.count($1) } * 1000
            quiet = now == last ? quiet + 1 : 0
            last = now
        }
    }

    func advance(_ seconds: Double) async {
        let end = clock.uptime + seconds
        await settle()
        while clock.step(until: end) { await settle() }
        await settle()
    }

    /// Steps in tenths until the check passes. Returns how long that took, or nil if it never did.
    func until(limit: Double = 300, _ check: () -> Bool) async -> Double? {
        let start = clock.uptime
        while !check() {
            if clock.uptime - start >= limit { return nil }
            await advance(0.1)
        }
        return clock.uptime - start
    }

    // MARK: Looking

    func agent(_ id: String) -> Agent { factory.agent(id)! }
    func add(_ title: String, priority: Priority = .medium, agentID: String? = nil) -> Ticket {
        factory.createTicket(title: title, priority: priority, agentID: agentID)
    }
    func titles(_ status: TicketStatus) -> [String] { factory.lane(status).map(\.title) }
    func texts(_ ticket: Ticket) -> [String] { factory.activity(for: ticket.id).map(\.text) }
    func need(_ ticket: Ticket) -> Need? { factory.need(of: ticket) }
    /// The same ticket on this board, after another one was closed.
    func same(_ ticket: Ticket) -> Ticket { factory.ticket(ticket.id)! }

    /// The newest run on a ticket.
    func run(_ ticket: Ticket) -> ManualRunner.Run { runner.runs.last { $0.job.ticket.id == ticket.id }! }

    // MARK: A ticket brought to each point of its life

    func building(_ title: String = "Build me") async -> Ticket {
        let ticket = add(title)
        factory.start(ticket.id)
        await advance(Self.step)
        return ticket
    }

    /// The worker changed something and says it is done. Nothing the app does after that has begun yet.
    func finish(_ ticket: Ticket, _ size: DiffSize = DiffSize(files: 2, additions: 40, deletions: 4)) {
        workshop.work(on: ticket.place!.branch, to: size)
        run(ticket).emit(.session("session-of-\(ticket.key)"))
        run(ticket).emit(.done("Built it"))
    }

    func delivered(_ title: String = "Build me") async -> Ticket {
        let ticket = await building(title)
        finish(ticket)
        await settle()
        return ticket
    }

    func reviewing(_ title: String = "Build me") async -> Ticket {
        let ticket = await delivered(title)
        await advance(Self.step * 2)
        return ticket
    }

    /// Reviewed, published and waiting for the user.
    func ready() async -> Ticket {
        let ticket = await reviewing()
        run(ticket).emit(.done("Fine"))
        await advance(Self.step)
        return ticket
    }

    /// The user looks at the dialog and says yes. Tests may do that, the rest of the app may not.
    @discardableResult
    func sayYes(to ticket: Ticket) -> Bool {
        guard let request = factory.mergeRequest(for: ticket.id) else { return false }
        factory.merge(with: MergeDesk.userSaidYes(to: request, method: .squash))
        return true
    }

    func merged() async -> Ticket {
        let ticket = await ready()
        sayYes(to: ticket)
        await advance(Self.step * 3)
        return ticket
    }
}

extension Workshop {
    func publish(_ project: Project, _ place: Workplace, title: String, body: String, reviewed: String? = nil, allowing: String? = nil) async throws -> PullRequest {
        try await publish(project, place, title: title, body: body, reviewed: reviewed, allowing: allowing, knowsOpenBase: false)
    }
    /// As after a worker that was told about every conflict.
    func commit(_ place: Workplace, message: String) async throws -> String? { try await commit(place, message: message, settled: true) }
    func bringUpToDate(_ project: Project, _ place: Workplace) async throws -> UpToDate { try await bringUpToDate(project, place, reviewed: nil) }
}

/// What must be true after every single step, whatever the user does.
func problems(in world: World) -> [String] {
    let factory = world.factory
    var problems: [String] = world.workshop.overlaps.map { "Two things at once in a worktree: \($0)" }
    let tickets = TicketStatus.allCases.flatMap { factory.lane($0) }
    if Set(tickets.map(\.id)).count != tickets.count { problems.append("A ticket is in two places") }

    var taken: Set<String> = []
    for agent in factory.agents {
        if (agent.ticketID == nil) != (agent.status == .idle) { problems.append("\(agent.name) is \(agent.status) at \(agent.ticketID ?? "home")") }
        guard let id = agent.ticketID else { continue }
        if factory.ticket(id) == nil { problems.append("\(agent.name) is at a ticket that is gone") }
        if !taken.insert(id).inserted { problems.append("Two agents are at \(id)") }
    }
    if !factory.agents.contains(where: { $0.role == .lead }) { problems.append("There is no lead") }

    let allowed: [TicketStatus: [Stage?]] = [
        .todo: [nil, .fetching],
        .working: [.queued, .fetching, .planning, .editing, .testing, .waiting],
        .review: [.checks, .reviewing, .waiting, .openingPR, .approved],
        .merged: [nil],
    ]
    for lane in TicketStatus.allCases {
        for ticket in factory.lane(lane) {
            let flow = factory.flow(ticket), run = factory.runs[ticket.id]
            let at = "\(ticket.key) (\(ticket.status), \(ticket.stage.map(\.rawValue) ?? "no stage"), \(flow.need.map { "\($0)" } ?? "no need"), \(flow.step?.rawValue ?? "no step"))"
            let on = factory.agents.first { $0.ticketID == ticket.id }
            if ticket.status != lane { problems.append("\(at) is in the wrong lane") }
            if factory.ticket(ticket.id) !== ticket { problems.append("\(at) cannot be found") }
            if (ticket.question != nil) != (ticket.stage == .waiting) { problems.append("\(at) and its question disagree") }
            if (ticket.mergedAt != nil) != (lane == .merged) { problems.append("\(at) and its merge date disagree") }
            if lane != .merged, let id = ticket.agentID, factory.agent(id)?.role != .worker { problems.append("\(at) names someone who cannot build") }
            if lane == .merged, !flow.isMerged, !ticket.title.hasPrefix("Seeded") { problems.append("\(at) is in Merged without being merged") }
            if flow.isMerged, lane != .merged {
                if ticket.stage != .approved { problems.append("\(at) is merged but does not show it") }
                if run != nil, run?.kind != .carry { problems.append("\(at) is merged but somebody works on it") }
                continue
            }
            if run?.kind == .carry { problems.append("\(at) is carried to Merged without being merged") }
            if ticket.stage == nil, lane == .working || lane == .review {
                if flow.need == nil { problems.append("\(at) stands still without a reason") }
            } else if !allowed[lane]!.contains(ticket.stage) {
                problems.append("\(at) has the wrong stage")
            }
            if let need = flow.need {
                if run != nil { problems.append("\(at) waits for the user and somebody works on it") }
                if lane == .todo || lane == .merged { problems.append("\(at) waits for the user in the wrong lane") }
                if ticket.stage != ([.merge, .conflict].contains(need) ? .approved : nil) { problems.append("\(at) does not show that it waits") }
            }
            if ticket.stage == .approved, flow.need == nil { problems.append("\(at) is approved but asks nobody") }
            let isBuilding = lane == .working ? ticket.stage != .queued && ticket.stage != nil : ticket.stage == .fetching
            if isBuilding, on?.role != .worker || on?.id != ticket.agentID || run?.kind != .build { problems.append("\(at) has no worker") }
            if ticket.stage == .reviewing, on?.role != .reviewer || on?.id != ticket.reviewerID { problems.append("\(at) has no reviewer") }
            if ticket.stage == .waiting, on?.status != .waiting { problems.append("\(at) waits but its agent does not") }
            if ticket.context?.isCompacting == true, !isBuilding, ![.reviewing, .waiting].contains(ticket.stage) { problems.append("\(at) compacts without a run") }
        }
    }
    return problems
}
