import Foundation
import Observation

/// The board of one project: every ticket and agent, and the rules of the floor. Views read it and
/// call it. Agents do their work through `AgentRunner`, git and GitHub are reached through `Workshop`.
///
/// This file holds what the board knows and writes down. The rest is in `Factory+*.swift`, by subject.
@Observable final class Factory {
    private(set) var project: Project
    private(set) var agents: [Agent] = []
    /// Newest last, capped at `Rules.activityLimit`.
    private(set) var activity: [Activity] = []
    private(set) var settings = FactorySettings()
    private(set) var mergedTotal = 0
    /// Tickets the user put back in To do. Autopilot leaves them alone until the user starts them.
    private(set) var parked: Set<String> = []
    /// The plan's limit is reached, and work goes on at this time. nil when there is no limit.
    private(set) var limitedUntil: Date?
    /// Claude cannot work at all until the user has put this right. Nobody starts anything new meanwhile.
    private(set) var trouble: String?
    /// How much of the plan is used, as Claude last said. nil until a run has said so.
    private(set) var plan: PlanUse?
    /// Tickets being merged right now, after the user said yes.
    private(set) var merging: Set<String> = []

    /// Called just before a ticket changes lane, while the old card is still on screen.
    @ObservationIgnored var willMove: ((Ticket, _ to: TicketStatus, _ by: Actor) -> Void)?
    /// Called after any change to tickets or agents that can move a jelly.
    @ObservationIgnored var didChange: (() -> Void)?

    /// The app sets this to false while nobody can see the board. GitHub is then asked less often.
    @ObservationIgnored var isWatched = true { didSet { if isWatched != oldValue { changePollPace() } } }

    // MARK: - The engine's own

    @ObservationIgnored let board = Board()
    @ObservationIgnored let runner: any AgentRunner
    @ObservationIgnored let workshop: any Workshop
    @ObservationIgnored let scheduler: Scheduler
    @ObservationIgnored let clock: any WallClock
    @ObservationIgnored let saver: Saver
    /// By ticket, see `flow(_:)`.
    @ObservationIgnored private var flows: [String: Flow] = [:]

    /// By ticket. At most one agent works on a ticket at a time.
    @ObservationIgnored var runs: [String: Run] = [:]
    /// By agent: done with a card, but still next to it while the carry finishes.
    @ObservationIgnored var leaving: [String: Cancel] = [:]
    /// By ticket: something failed, so nobody picks it up for a while.
    @ObservationIgnored var held: [String: Hold] = [:]
    /// Tickets the user queued. They may go over the parallel limit, work from a review may not.
    @ObservationIgnored var queuedByUser: Set<String> = []
    /// By agent: when it last went home, so work goes round.
    @ObservationIgnored var wentHome: [String: Int] = [:]
    @ObservationIgnored var homeCounter = 0
    /// What the workshop does for each ticket, see `ask`.
    @ObservationIgnored var lines: [String: Line] = [:]
    @ObservationIgnored var errandsUnderWay = 0
    /// By ticket: the diff will be measured soon.
    @ObservationIgnored var measuring: [String: Cancel] = [:]
    @ObservationIgnored var cancelAssign: Cancel?
    @ObservationIgnored var cancelLimit: Cancel?
    @ObservationIgnored var polling = Polling()
    /// Set by `close`. Nothing new begins after that.
    @ObservationIgnored var isClosed = false
    /// How many conversations there were on this board since it was opened, and the last of them that showed the trouble.
    @ObservationIgnored var talks = 0
    @ObservationIgnored var troubledTalk = 0

    @ObservationIgnored private var nextNumber = 1
    @ObservationIgnored private var nextActivityID = 1
    /// Full histories of the tickets someone has looked at.
    @ObservationIgnored private var timelines: [String: Timeline] = [:]
    /// See `closedTickets`.
    @ObservationIgnored private var closed: [String: Ticket] = [:]
    @ObservationIgnored private var depth = 0
    @ObservationIgnored var jelliesMayMove = false

    @Observable fileprivate final class Timeline {
        var entries: [Activity]
        init(_ entries: [Activity]) { self.entries = entries }
    }

    /// Opens the project's board in `dataFolder`, or starts a new one there.
    init(project: Project, dataFolder: URL, workshop: any Workshop, runner: any AgentRunner,
         clock: any WallClock = SystemClock(), seed: @MainActor (Date) -> Seed = Seed.fresh) {
        let (saver, saved) = Saver.open(dataFolder, clock: clock, root: project.root) { Seed.fresh(clock.now) }
        self.project = project
        self.workshop = workshop
        self.runner = runner
        self.clock = clock
        self.saver = saver
        scheduler = Scheduler(clock: clock)

        if let saved { restore(saved) } else { plant(seed(clock.now)) }
        saver.board = { [unowned self] in boardRecord }
        saver.flow = { [unowned self] in flows[$0]?.state }
        saver.onTrouble = { [weak self] in self?.log(nil, .system, .error, $0) }
        for problem in saved?.problems.dropFirst() ?? [] { log(nil, .system, .error, problem) }
        if let problem = saver.problem { log(nil, .system, .error, problem) }
        act { recover() }
    }

    // MARK: - Reading

    /// Observed per lane. Merged is newest first and holds the latest `Rules.mergedLimit`.
    func lane(_ status: TicketStatus) -> [Ticket] { board[status] }

    func ticket(_ id: String) -> Ticket? { board.ticket(id) }

    /// Tickets that left the board: closed without a change, or merged long ago. Only to look at.
    func closedTickets(matching text: String, limit: Int = 4) -> [Ticket] {
        let found = saver.archived(matching: text, limit: limit) { [self] ticket in
            self.ticket(ticket.id) == nil && [ticket.key, ticket.title, ticket.summary ?? ""].contains { $0.localizedCaseInsensitiveContains(text) }
        }
        for ticket in found { closed[ticket.id] = ticket }
        return found
    }

    /// One that `closedTickets` has found, or that was closed just now.
    func closedTicket(_ id: String) -> Ticket? { closed[id] }

    func agent(_ id: String) -> Agent? { agents.first { $0.id == id } }

    /// Why the ticket waits for the user, or nil. An open question is on the ticket itself. Observed per ticket.
    func need(of ticket: Ticket) -> Need? { flow(ticket).need }

    /// Everything that waits for the user, questions first. For "Needs you".
    var waitingForUser: [Ticket] {
        let tickets = [.working, .review].flatMap { board[$0] }
        return tickets.filter { $0.question != nil } + tickets.filter { $0.question == nil && need(of: $0) != nil }
    }

    /// The ticket's whole history, oldest first. Observed per ticket.
    func activity(for ticketID: String) -> [Activity] {
        if let known = timelines[ticketID] { return known.entries }
        let timeline = Timeline(saver.history(of: ticketID) ?? activity.filter { $0.ticketID == ticketID })
        timelines[ticketID] = timeline
        return timeline.entries
    }

    /// Whoever runs the ticket in its lane. In review that is the reviewer.
    func performer(of ticket: Ticket) -> Agent? {
        (ticket.status == .review ? ticket.reviewerID ?? ticket.agentID : ticket.agentID).flatMap(agent)
    }

    /// Ticket over agent over app default.
    func brain(for ticket: Ticket) -> Brain { brain(for: ticket, by: performer(of: ticket)) }

    func brain(for ticket: Ticket, by agent: Agent?) -> Brain {
        ticket.brain.applied(to: agent?.brain.applied(to: settings.brain) ?? settings.brain)
    }

    // MARK: - Agents

    @discardableResult
    func createAgent(name: String, role: AgentRole, cli: AgentCLI = .claude, look: JellyLook,
                     brain: BrainOverride = BrainOverride()) -> Agent {
        act {
            let agent = Agent(name: name, role: role, cli: cli, look: look)
            agent.brain = brain
            agent.activity = role.idleLine
            agents.append(agent)
            saver.touchBoard()
            jelliesMayMove = true
            return agent
        }
    }

    /// Name, role, cli, look and brain. A new role takes a busy agent off its ticket. The last lead stays a lead.
    func edit(_ agent: Agent, _ change: (Agent) -> Void) {
        guard self.agent(agent.id) === agent else { return }
        act {
            let role = agent.role
            change(agent)
            if role == .lead, agent.role != .lead, !agents.contains(where: { $0.role == .lead }) { agent.role = .lead }
            if agent.role != role {
                takeOffFloor(agent)
                agent.activity = agent.role.idleLine
            }
            saver.touchBoard()
            passOnBrains()
        }
    }

    /// Gives up every model and thinking that belongs to an agent alone, so the app's default counts for everybody.
    func useDefaultForEverybody() {
        guard agents.contains(where: { $0.brain != BrainOverride() }) else { return }
        act {
            for agent in agents { agent.brain = BrainOverride() }
            saver.touchBoard()
            passOnBrains()
        }
    }

    /// Returns false for the last lead, because the floor needs one.
    @discardableResult
    func deleteAgent(_ id: String) -> Bool {
        guard let agent = agent(id) else { return false }
        if agent.role == .lead, agents.filter({ $0.role == .lead }).count == 1 { return false }
        act {
            takeOffFloor(agent)
            agents.removeAll { $0 === agent }
            wentHome[id] = nil
            saver.touchBoard()
            jelliesMayMove = true
        }
        return true
    }

    // MARK: - Settings

    /// Pausing hands out nothing new. Whoever is at work finishes the ticket.
    func updateSettings(_ change: (inout FactorySettings) -> Void) {
        act {
            var new = settings
            change(&new)
            // Real work has one speed
            new.speed = 1
            new.maxParallel = max(1, new.maxParallel)
            // Below the size of a fresh summary a run would compact for ever.
            new.brain.compactAt = new.brain.compactAt.map { min(max($0, Rules.compactRange.lowerBound), Rules.compactRange.upperBound) }
            guard new != settings else { return }
            settings = new
            saver.touchBoard()
            passOnBrains()
        }
    }

    /// A new check command, base branch or name. It counts from the next time it is needed.
    func updateProject(_ new: Project) {
        guard new.id == project.id, new != project else { return }
        act {
            let approved = project.approvesCommands
            project = new
            saver.touchBoard()
            if new.approvesCommands != approved { for run in runs.values { run.handle?.approveCommands(new.approvesCommands == true) } }
        }
    }

    /// Writes everything that is not on disk yet and waits for it.
    func flush() { saver.flush() }

    // MARK: - Changing things, for the other files

    /// Every change goes through here: see who can do what next, then report once.
    func act<T>(_ work: () -> T) -> T {
        depth += 1
        let result = work()
        if depth == 1 { dispatch() }
        depth -= 1
        if depth == 0, jelliesMayMove {
            jelliesMayMove = false
            didChange?()
        }
        return result
    }

    func change(_ ticket: Ticket, _ change: (Ticket) -> Void) {
        change(ticket)
        // A late answer may still change a ticket that is deleted, and that must not bring it back
        if self.ticket(ticket.id) === ticket { saver.touch(ticket) }
    }

    /// Where the ticket is in its life. Observed per ticket.
    func flow(_ ticket: Ticket) -> FlowState {
        if let known = flows[ticket.id] { return known.state }
        guard self.ticket(ticket.id) === ticket else { return FlowState() }
        let flow = Flow()
        flows[ticket.id] = flow
        return flow.state
    }

    func note(_ ticket: Ticket, _ change: (inout FlowState) -> Void) {
        guard self.ticket(ticket.id) === ticket else { return }
        var state = flow(ticket)
        change(&state)
        guard state != flows[ticket.id]?.state else { return }
        flows[ticket.id]?.state = state
        saver.touch(ticket)
    }

    func log(_ ticketID: String?, _ actor: Actor, _ kind: Activity.Kind, _ text: String) {
        record(Activity(id: nextActivityID, ticketID: ticketID, actor: actor, kind: kind, text: text, at: clock.now))
        if activity.count > Rules.activityLimit { activity.removeFirst(activity.count - Rules.activityLimit) }
    }

    func newTicket(title: String, details: String, labels: [TicketLabel], priority: Priority) -> Ticket {
        defer { nextNumber += 1 }
        return Ticket(key: "JW-\(nextNumber)", title: title, details: details, labels: labels, priority: priority,
                      createdAt: clock.now)
    }

    /// Takes a ticket out of memory, and with `forGood` out of the database.
    func forget(_ ticket: Ticket, forGood: Bool) {
        timelines[ticket.id] = nil
        flows[ticket.id] = nil
        guard forGood else {
            closed[ticket.id] = ticket
            return saver.archive(ticket)
        }
        activity.removeAll { $0.ticketID == ticket.id }
        saver.remove(ticket.id)
    }

    func countMerged(_ change: Int) { mergedTotal += change }

    func park(_ ticket: Ticket) {
        parked.insert(ticket.id)
        saver.touchBoard()
    }

    func unpark(_ id: String) {
        guard parked.contains(id) else { return }
        parked.remove(id)
        saver.touchBoard()
    }

    func setLimit(_ until: Date?) {
        guard until != limitedUntil else { return }
        limitedUntil = until
        saver.touchBoard()
    }

    func setTrouble(_ words: String?) { if trouble != words { trouble = words } }
    func setPlan(_ use: PlanUse) { if plan != use { plan = use } }

    func setMerging(_ id: String, _ isMerging: Bool) {
        if isMerging { merging.insert(id) } else if merging.contains(id) { merging.remove(id) }
    }

    // MARK: - Records

    private func record(_ entry: Activity) {
        nextActivityID = entry.id + 1
        activity.append(entry)
        if let ticketID = entry.ticketID { timelines[ticketID]?.entries.append(entry) }
        saver.add(entry)
    }

    private func plant(_ seed: Seed) {
        agents = seed.agents
        for agent in agents { agent.activity = agent.role.idleLine }
        settings = seed.settings
        board.replaceAll(seed.lanes)
        flows = seed.flows.mapValues { Flow($0) }
        mergedTotal = board[.merged].count
        nextNumber = max(seed.nextNumber, firstFreeNumber())
        for (index, entry) in seed.history.enumerated() {
            record(Activity(id: index + 1, ticketID: entry.ticketID, actor: entry.actor, kind: entry.kind, text: entry.text, at: entry.at))
        }
        for ticket in TicketStatus.allCases.flatMap({ board[$0] }) { saver.touch(ticket) }
        saver.touchBoard()
    }

    /// A new board in a project that had one before must not run into the old tickets' folders.
    private func firstFreeNumber() -> Int {
        let folder = project.root.appending(path: ".jellyworks/worktrees")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return (names.compactMap { $0.wholeMatch(of: /jw-(\d+)(-\d+)?/).flatMap { Int($0.1) } }.max() ?? 0) + 1
    }

    private func restore(_ saved: SavedFactory) {
        agents = saved.board.agents.map(\.agent)
        for agent in agents { agent.activity = agent.role.idleLine }
        settings = saved.board.settings
        board.replaceAll(saved.lanes)
        flows = saved.flows.mapValues { Flow($0) }
        mergedTotal = saved.board.mergedTotal
        nextNumber = saved.board.nextNumber
        parked = Set(saved.board.parked)
        limitedUntil = saved.board.limitedUntil
        activity = saved.activity
        nextActivityID = (saved.activity.last?.id ?? 0) + 1
        for ticket in saved.mended { saver.touch(ticket) }
        // If the crew could not be read there is another one now, and nobody can wait for somebody who is not in it
        let workers = Set(agents.filter { $0.role == .worker }.map(\.id))
        for ticket in [.todo, .working, .review].flatMap({ board[$0] }) where ticket.agentID.map(workers.contains) == false {
            change(ticket) { $0.agentID = nil }
        }
        if saved.board.root != project.root { followMove(from: saved.board.root) }
    }

    /// The project's folder is somewhere else now, and the tickets' folders moved with it.
    private func followMove(from old: URL) {
        let before = old.standardizedFileURL.path + "/"
        for ticket in TicketStatus.allCases.flatMap({ board[$0] }) {
            guard let path = ticket.place?.folder.standardizedFileURL.path, path.hasPrefix(before) else { continue }
            change(ticket) { $0.place?.folder = project.root.appending(path: path.dropFirst(before.count)) }
        }
        saver.touchBoard()
    }

    private var boardRecord: BoardRecord {
        BoardRecord(settings: settings, agents: agents.map(AgentRecord.init),
                    lanes: Dictionary(uniqueKeysWithValues: TicketStatus.allCases.map { ($0.rawValue, board[$0].map(\.id)) }),
                    nextNumber: nextNumber, mergedTotal: mergedTotal, parked: parked.sorted(), limitedUntil: limitedUntil,
                    root: project.root)
    }
}
