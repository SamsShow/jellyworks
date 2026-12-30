import Foundation

/// Returns a number from 0 up to, but not including, 1.
typealias Random = () -> Double

/// Plays believable runs on timers, for tests, pictures and the animation trace. It is not part of the app.
/// The chosen model and thinking set the pace and how fast the simulated context fills up.
final class ScriptedRunner: AgentRunner {
    static let window = 200_000
    static let questionChance = 1.0 / 7
    static let changesChance = 1.0 / 6

    private let workshop: ScriptedWorkshop
    private let scheduler: Scheduler
    private let pace: Double
    private let random: Random
    /// Tokens used so far, by session, so a worker that comes back finds its conversation as it left it.
    private var conversations: [String: Int] = [:]

    init(workshop: ScriptedWorkshop, scheduler: Scheduler, random: @escaping Random, pace: Double = 1) {
        self.workshop = workshop
        self.scheduler = scheduler
        self.random = random
        self.pace = pace
    }

    func start(_ job: RunJob, emit: @escaping (RunEvent) -> Void) -> any RunHandle {
        let branch = job.place.branch
        let run = ScriptedRun(scheduler: scheduler, pace: pace, brain: job.brain, script: script(for: job), emit: emit) { [workshop] in
            workshop.work(on: branch, to: $0)
        }
        switch job.kind {
        case .review:
            run.begin(used: 14_000 + min(job.ticket.additions * 40, 12_000))
        case .build:
            let session = job.ticket.sessionID ?? UUID().uuidString.lowercased()
            let used = conversations[session] ?? job.ticket.context?.used ?? Int(between(16_000, 24_000))
            run.onContext = { [weak self] in self?.conversations[session] = $0 }
            emit(.session(session))
            run.begin(used: used)
        }
        return run
    }

    // MARK: - Scripts

    private func script(for job: RunJob) -> Script {
        let ticket = job.ticket
        if job.kind == .review {
            return Script(beats: reviewBeats(job), seconds: 5...9, roll: random(), growth: between(18_000, 42_000))
        }
        // Lines that exist were written before a review, a failed check or the user sent the ticket back.
        if ticket.additions > 0 {
            return Script(beats: reworkBeats(ticket), seconds: 7...12, roll: random(), growth: between(18_000, 40_000))
        }
        var script = Script(beats: buildBeats(ticket), seconds: 10...22, roll: random(), growth: between(60_000, 110_000))
        if random() < Self.questionChance { script.question = pick(Self.questions[ticket.labels.first ?? .feature]!) }
        return script
    }

    private func buildBeats(_ ticket: Ticket) -> [Script.Beat] {
        let files = Catalog.files(for: ticket)
        let second = files.count > 1 ? files[1] : files[0]
        var beats: [Script.Beat] = [
            .init(1.2, [.stage(.planning, line: "Planning", progress: 0.04)]),
            .init(1.4, [.stage(.planning, line: "Reading \(files[0])", progress: 0.12), .log(.note, "Read \(files[0]) and the code around it")]),
            .init(1, [.stage(.planning, line: "Reading \(second)", progress: 0.18), .log(.command, "git log --oneline -5")]),
        ]

        // Two passes over the files, with the diff growing in small steps along the way.
        let goal = (additions: between(24, 210), deletions: between(3, 52))
        let (additions, deletions) = (ticket.additions, ticket.deletions)
        let edits = files + [files[0]]
        for (index, file) in edits.enumerated() {
            for half in 1...2 {
                let share = Double(index * 2 + half) / Double(edits.count * 2)
                var events: [RunEvent] = [
                    .stage(.editing, line: "Editing \(file)", progress: 0.22 + 0.48 * share),
                    .touchedFiles,
                ]
                if half == 2 { events.append(.log(.edit, "Edited \(file)")) }
                beats.append(.init(half == 1 ? 1 : 0.8, events, size: DiffSize(
                    files: min(files.count, index + 1), additions: additions + Int((goal.additions * share).rounded()),
                    deletions: deletions + Int((goal.deletions * share).rounded()))))
            }
        }

        beats.append(.init(1.6, [.stage(.testing, line: "Running tests", progress: 0.76), .log(.command, "pnpm test")]))
        if random() < 0.25 {
            beats += [
                .init(1.2, [.stage(.editing, line: "Fixing \(files.last!)", progress: 0.8), .log(.note, "One test failed, fixing it")]),
                .init(1.2, [.stage(.testing, line: "Running tests again", progress: 0.86), .log(.command, "pnpm test")]),
            ]
        }
        return beats + [
            .init(0.8, [.stage(.testing, line: "Checking types", progress: 0.9), .log(.command, "pnpm typecheck")]),
            .init(1.4, [.stage(.testing, line: "Going over the change", progress: 0.9)]),
            .init(0, [.done("Changed \(files.count) files as the ticket asks. The tests pass.")]),
        ]
    }

    private func reworkBeats(_ ticket: Ticket) -> [Script.Beat] {
        let files = Catalog.files(for: ticket), file = files[0]
        let (added, removed) = (Int(between(4, 28)), Int(between(1, 9)))
        let (additions, deletions) = (ticket.additions, ticket.deletions)
        return [
            .init(1, [.stage(.planning, line: "Going over the changes so far", progress: 0.1)]),
            .init(1.5, [.stage(.editing, line: "Editing \(file)", progress: 0.35), .touchedFiles],
                  size: DiffSize(files: files.count, additions: additions + added / 2, deletions: deletions + removed / 2)),
            .init(1.2, [.stage(.editing, line: "Editing \(file)", progress: 0.55), .touchedFiles, .log(.edit, "Edited \(file)")],
                  size: DiffSize(files: files.count, additions: additions + added, deletions: deletions + removed)),
            .init(1.5, [.stage(.testing, line: "Running tests", progress: 0.78), .log(.command, "pnpm test")]),
            .init(0, [.done("Made the changes that were asked for")]),
        ]
    }

    private func reviewBeats(_ job: RunJob) -> [Script.Beat] {
        let checks = Catalog.files(for: job.ticket).prefix(2).enumerated().map { index, file in
            Script.Beat(1.2, [.stage(.reviewing, line: "Checking \(file)", progress: 0.35 + Double(index) * 0.22)])
        }
        let verdict: RunEvent = random() < Self.changesChance ? .changesRequested(pick(Self.complaints)) : .done(pick(Self.approvals))
        return [.init(1, [.stage(.reviewing, line: "\(job.agent.name) is reviewing", progress: 0.12)])] + checks + [
            .init(1, [.stage(.reviewing, line: "Trying it out", progress: 0.82), .log(.command, "pnpm test")]),
            .init(0, [verdict]),
        ]
    }

    private func between(_ low: Double, _ high: Double) -> Double { low + random() * (high - low) }

    private func pick<T>(_ items: [T]) -> T { items[Int(random() * Double(items.count))] }

    // MARK: - Things agents say

    private static let questions: [TicketLabel: [Question]] = [
        .bug: [
            Question(text: "Two tests expect the old behaviour. Should I change them?", options: ["Update the tests", "Keep them and add a flag"]),
            Question(text: "The same bug is in a second place. Fix both here?", options: ["Fix both", "Only this one", "File a ticket for the other"]),
            Question(text: "I can patch this quickly or clean up the cause. Which one?", options: ["Clean up the cause", "Quick patch for now"]),
        ],
        .feature: [
            Question(text: "Should this be on for everyone right away?", options: ["Yes, for everyone", "Behind a flag", "Only for admins"]),
            Question(text: "There is no empty state in the ticket. What should it show?", options: ["A short hint and a button", "Just a line of text"]),
            Question(text: "Does this need to work on phones in the first version?", options: ["Yes", "Desktop first"]),
        ],
        .infra: [
            Question(text: "This needs a new environment variable. Is that fine?", options: ["Yes, add it", "Use the config file"]),
            Question(text: "Can this run with a minute of downtime?", options: ["No, do it without downtime", "Yes, at night"]),
            Question(text: "I want to run a command that needs your permission.", options: [], permission: .init(subject: "brew install jq")),
            Question(text: "Should old data be moved over too?", options: ["Move it now", "Only new data", "Move it in a later ticket"]),
        ],
    ]

    private static let complaints = [
        "The error case is not covered by a test yet.",
        "One name is hard to follow, and an edge case is missing.",
        "This works, but it repeats a helper we already have.",
        "It breaks when the list is empty.",
        "Please add a line on why this order matters.",
    ]

    private static let approvals = [
        "Looks good. Small, clear and tested.",
        "Tried it locally and it does what the ticket asks.",
        "Checked the edge cases. Nothing to add.",
        "Clean change. The tests cover it well.",
    ]
}

struct Script {
    /// One moment in a run: what it reports, and its share of the time before the next one.
    struct Beat {
        let weight: Double
        let events: [RunEvent]
        /// How big the change is from here on.
        let size: DiffSize?

        init(_ weight: Double, _ events: [RunEvent], size: DiffSize? = nil) {
            self.weight = weight
            self.events = events
            self.size = size
        }
    }

    let beats: [Beat]
    let seconds: ClosedRange<Double>
    /// Where chance puts this run between the shortest and the longest.
    let roll: Double
    /// Tokens the whole run adds at ordinary thinking.
    let growth: Double
    var question: Question?
    /// The beat that waits for the answer.
    let questionBeat = 2
    let totalWeight: Double

    init(beats: [Beat], seconds: ClosedRange<Double>, roll: Double, growth: Double) {
        self.beats = beats
        self.seconds = seconds
        self.roll = roll
        self.growth = growth
        totalWeight = beats.reduce(0) { $0 + $1.weight }
    }
}

private final class ScriptedRun: RunHandle {
    private static let compactingTime = 2.0

    var onContext: ((Int) -> Void)?

    private let scheduler: Scheduler
    private let pace: Double
    private let script: Script
    private let emit: (RunEvent) -> Void
    private let work: (DiffSize) -> Void
    private var brain: Brain
    private var question: Question?
    private var used = 0
    private var index = 0
    private var isStopped = false
    private var isAsking = false
    private var isCompacting = false
    /// The next beat came due while the conversation was being compacted.
    private var isOverdue = false
    private var cancelNext: Cancel = {}
    private var cancelCompacting: Cancel = {}

    init(scheduler: Scheduler, pace: Double, brain: Brain, script: Script, emit: @escaping (RunEvent) -> Void,
         work: @escaping (DiffSize) -> Void) {
        self.scheduler = scheduler
        self.pace = pace
        self.brain = brain
        self.script = script
        self.emit = emit
        self.work = work
        question = script.question
    }

    func begin(used: Int) {
        emit(.log(.note, "Started with \(brain.spoken)"))
        emit(.plan(PlanUse(fraction: 0.34)))
        setContext(used)
        next()
    }

    func answer(_ answer: Answer) {
        guard isAsking, !isStopped else { return }
        isAsking = false
        cancelNext = scheduler.after(1.2 / pace) { [weak self] in self?.next() }
    }

    func tell(_ text: String) {
        guard !isStopped else { return }
        emit(.log(.note, "Read your note"))
        emit(.heard(text))
    }

    func compact() {
        guard !isStopped, !isCompacting else { return }
        isCompacting = true
        emit(.compacting)
        cancelCompacting = scheduler.after(Self.compactingTime / pace) { [weak self] in self?.finishCompacting() }
    }

    func use(_ new: Brain) {
        let isSwitch = new.model != brain.model || new.thinking != brain.thinking
        brain = new
        if isSwitch { emit(.log(.note, "Switched to \(brain.spoken)")) }
        compactIfFull()
    }

    func stop() {
        isStopped = true
        cancelNext()
        cancelCompacting()
    }

    private func next() {
        guard !isCompacting else {
            isOverdue = true
            return
        }
        if index == script.questionBeat, let asked = question {
            question = nil
            ask(asked)
            return
        }
        let beat = script.beats[index]
        let share = beat.weight / script.totalWeight
        index += 1
        let isLast = index == script.beats.count
        if !isLast {
            cancelNext = scheduler.after(share * brain.seconds(in: script.seconds, roll: script.roll) / pace) { [weak self] in self?.next() }
        }
        if let size = beat.size { work(size) }
        if isLast { emit(.spent(used)) }
        for event in beat.events where !isStopped { emit(event) }
        if !isLast, !isStopped {
            setContext(min(ScriptedRunner.window, used + Int(share * script.growth * brain.thinking.appetite)))
            compactIfFull()
        }
    }

    /// It waits for as long as it takes.
    private func ask(_ asked: Question) {
        isAsking = true
        emit(.question(asked))
    }

    private func compactIfFull() {
        guard let limit = brain.compactAt, Double(used) >= limit * Double(ScriptedRunner.window) else { return }
        compact()
    }

    private func finishCompacting() {
        isCompacting = false
        let before = used
        used = min(before, 12_000 + before / 8)
        onContext?(used)
        emit(.compacted(before: before, after: used))
        if isOverdue, !isStopped {
            isOverdue = false
            next()
        }
    }

    private func setContext(_ tokens: Int) {
        used = tokens
        onContext?(tokens)
        emit(.context(used: tokens, window: ScriptedRunner.window))
    }
}

// MARK: - What a choice of model and thinking does to a run

extension Brain {
    /// Half chance, half choice, and always inside the range.
    fileprivate func seconds(in range: ClosedRange<Double>, roll: Double) -> Double {
        range.lowerBound + (range.upperBound - range.lowerBound) * (roll + (model.slowness + thinking.slowness) / 2) / 2
    }
}

private extension ClaudeModel {
    /// 0 is the quickest, 1 the slowest.
    var slowness: Double {
        switch self {
        case .fable: 1
        case .opus: 0.7
        case .sonnet: 0.35
        case .haiku: 0
        }
    }
}

private extension Thinking {
    var slowness: Double {
        switch self {
        case .low: 0
        case .auto, .medium: 0.4
        case .high: 0.65
        case .xhigh: 0.85
        case .max: 1
        }
    }

    /// How much faster than usual the context fills up.
    var appetite: Double {
        switch self {
        case .low: 0.7
        case .auto, .medium: 1
        case .high: 1.3
        case .xhigh: 1.6
        case .max: 2
        }
    }
}
