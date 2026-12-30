import Foundation

/// A board that is already busy, for pictures and for the animation trace. It is not part of the app.
enum SampleBoard {
    static func full(_ now: Date, root: URL) -> Seed {
        var seed = Seed(agents: Seed.crew(), nextNumber: 101)
        seed.settings.maxParallel = 5
        let workers = seed.agents.filter { $0.role == .worker }.map(\.id)
        let reviewers = seed.agents.filter { $0.role == .reviewer }.map(\.id)
        let lead = Actor.agent("wobble")

        // Oldest work has the lowest numbers, so Merged comes first and To do last.
        for (index, spec) in Catalog.merged.reversed().enumerated() {
            let age = Catalog.merged.count - 1 - index
            let mergedAt = now - Double(age * 47 + 6) * minute
            let ticket = add(spec, to: .merged, of: &seed, at: mergedAt - 5 * 60 * minute, onTop: true)
            ticket.agentID = workers[(age * 3) % workers.count]
            ticket.reviewerID = reviewers[age % reviewers.count]
            ticket.progress = 1
            ticket.additions = 38 + (age * 61) % 190
            ticket.deletions = 5 + (age * 17) % 48
            ticket.pullRequest = pullRequest(index + 1, "merged-\(index)", .merged)
            ticket.mergedAt = mergedAt
            seed.history.append(Seed.Event(ticketID: ticket.id, actor: lead, kind: .merged, text: "Merged into main", at: mergedAt))
        }
        for (status, specs, runs) in [(TicketStatus.review, Catalog.review, reviewing), (.working, Catalog.working, working)] {
            for (index, (spec, run)) in zip(specs, runs).enumerated() {
                let ticket = add(spec, to: status, of: &seed, at: now - 6 * 60 * minute)
                run.apply(to: ticket, root: root)
                var flow = FlowState(branch: ticket.place?.branch, files: run.additions > 0 ? spec.files.count : 0)
                if status == .review { flow.head = "sample-\(ticket.key)" }
                if run.stage == .approved {
                    flow.need = .merge
                    ticket.pullRequest = pullRequest(40, flow.head!, .open)
                }
                seed.flows[ticket.id] = flow
                seed.history.append(Seed.Event(ticketID: ticket.id, actor: .agent(run.agentID), kind: .started, text: "Started work",
                                               at: now - Double(index + 1) * minute))
            }
        }
        for (index, spec) in Catalog.todo.enumerated() {
            let ticket = add(spec, to: .todo, of: &seed, at: now - Double(Catalog.todo.count - index) * 11 * minute)
            ticket.brain = choices[spec.title] ?? BrainOverride()
        }
        seed.history.sort { $0.at < $1.at }
        return seed
    }

    private static let minute = 60.0

    private static func pullRequest(_ number: Int, _ head: String, _ state: PullRequest.State) -> PullRequest {
        PullRequest(number: number, url: URL(string: "https://example.test/pull/\(number)")!, state: state, checks: .passed, isMergeable: true, head: head)
    }

    private static func add(_ spec: TicketSpec, to status: TicketStatus, of seed: inout Seed, at date: Date, onTop: Bool = false) -> Ticket {
        let ticket = Ticket(key: "JW-\(seed.nextNumber)", title: spec.title, details: spec.details, labels: spec.labels,
                            priority: spec.priority, status: status, createdAt: date)
        seed.nextNumber += 1
        var lane = seed.lanes[status] ?? []
        lane.insert(ticket, at: onTop ? 0 : lane.count)
        seed.lanes[status] = lane
        seed.history.append(Seed.Event(ticketID: ticket.id, actor: .user, kind: .created, text: "Created the ticket", at: date))
        return ticket
    }

    /// Tickets that ask for more, or less, than their agent usually gets.
    private static let choices = [
        "Scan uploads for secrets": BrainOverride(model: .fable, thinking: .high),
        "Fix menu under the keyboard": BrainOverride(model: .haiku, thinking: .low),
        "Load old messages in chunks": BrainOverride(thinking: .xhigh),
    ]

    /// A ticket that is already under way. The factory gives it a live run when it opens.
    private struct MidRun {
        var agentID: String
        var reviewerID: String?
        var stage: Stage
        var line: String
        var progress = 0.0
        var additions = 0
        var deletions = 0
        var used: Int?

        func apply(to ticket: Ticket, root: URL) {
            ticket.agentID = agentID
            ticket.reviewerID = reviewerID
            ticket.stage = stage
            ticket.statusLine = line
            ticket.progress = progress
            ticket.additions = additions
            ticket.deletions = deletions
            ticket.summary = "Done as the ticket asks."
            ticket.context = used.map { ContextUse(used: $0, window: ScriptedRunner.window) }
            ticket.place = Workplace(folder: root.appending(path: ".jellyworks/worktrees/\(ticket.folderName(1))"), branch: ticket.branchName(1), baseCommit: "base")
        }
    }

    private static let working = [
        MidRun(agentID: "pudding", stage: .testing, line: "Running tests", progress: 0.78, additions: 133, deletions: 32, used: 148_000),
        MidRun(agentID: "dollop", stage: .editing, line: "Editing ci/notes.ts", progress: 0.5, additions: 64, deletions: 9, used: 91_000),
        MidRun(agentID: "plop", stage: .planning, line: "Reading media/android.ts", progress: 0.12, used: 27_000),
        MidRun(agentID: "fizz", stage: .editing, line: "Editing roadmap/page.tsx", progress: 0.35, additions: 41, deletions: 6, used: 72_000),
    ]

    private static let reviewing = [
        MidRun(agentID: "tumble", reviewerID: "custard", stage: .reviewing, line: "Custard is reviewing", progress: 0.4, additions: 102, deletions: 41),
        MidRun(agentID: "quiver", reviewerID: "aspic", stage: .reviewing, line: "Aspic is reviewing", progress: 0.1, additions: 86, deletions: 19),
        MidRun(agentID: "squish", reviewerID: "custard", stage: .approved, line: "Ready to merge", progress: 1, additions: 84, deletions: 23),
    ]
}

/// The sample board with agents that play their parts, for `--snapshot` and `--trace`. Nothing real is started or changed.
enum Rehearsal {
    static func project(root: URL) -> Project {
        Project(id: "rehearsal", name: "Sample", root: root, baseBranch: "main", remote: "origin", gitHub: "sample/sample", checkCommand: "pnpm test")
    }

    /// `pace` 4 makes the agents four times as quick. With `mergesByItself` a colleague on GitHub merges what is
    /// ready the first time the board asks, so the trace can call `checkGitHub()` to see cards go to Merged.
    static func factory(dataFolder: URL, pace: Double = 1, mergesByItself: Bool = false, autopilot: Bool = true,
                        random: @escaping Random = { .random(in: 0..<1) }, clock: any WallClock = SystemClock()) -> Factory {
        let workshop = ScriptedWorkshop(), project = project(root: dataFolder.appending(path: "sample", directoryHint: .isDirectory))
        if mergesByItself { workshop.colleagueMergesAfter = 1 }
        let runner = ScriptedRunner(workshop: workshop, scheduler: Scheduler(clock: clock), random: random, pace: pace)
        let factory = Factory(project: project, dataFolder: dataFolder, workshop: workshop, runner: runner, clock: clock) {
            var seed = SampleBoard.full($0, root: project.root)
            seed.settings.autopilot = autopilot
            return seed
        }
        // The engine asks the workshop only after this, because its questions are asynchronous
        for ticket in TicketStatus.allCases.flatMap({ factory.lane($0) }) { workshop.remember(ticket, head: factory.flow(ticket).head) }
        return factory
    }
}
