import Foundation

// What the database holds, as JSON. Where an agent is and what it is doing is left out,
// because no run survives a restart.

struct AgentRecord: Codable {
    var id: String
    var name: String
    var role: AgentRole
    var cli: AgentCLI
    var brain: BrainOverride
    var look: JellyLook

    init(_ agent: Agent) {
        id = agent.id
        name = agent.name
        role = agent.role
        cli = agent.cli
        brain = agent.brain
        look = agent.look
    }

    var agent: Agent {
        let agent = Agent(id: id, name: name, role: role, cli: cli, look: look)
        agent.brain = brain
        return agent
    }
}

struct TicketRecord: Codable {
    var id: String
    var key: String
    var createdAt: Date
    var title: String
    var details: String
    var labels: [TicketLabel]
    var priority: Priority
    var brain: BrainOverride
    var status: TicketStatus
    var agentID: String?
    var reviewerID: String?
    var stage: Stage?
    var statusLine: String?
    var progress: Double
    var additions: Int
    var deletions: Int
    var place: Workplace?
    var pullRequest: PullRequest?
    var summary: String?
    var flow: FlowState?
    var sessionID: String?
    var context: ContextUse?
    var question: Question?
    var mergedAt: Date?

    init(_ ticket: Ticket, _ flow: FlowState?) {
        id = ticket.id
        key = ticket.key
        createdAt = ticket.createdAt
        title = ticket.title
        details = ticket.details
        labels = ticket.labels
        priority = ticket.priority
        brain = ticket.brain
        status = ticket.status
        agentID = ticket.agentID
        reviewerID = ticket.reviewerID
        stage = ticket.stage
        statusLine = ticket.statusLine
        progress = ticket.progress
        additions = ticket.additions
        deletions = ticket.deletions
        place = ticket.place
        pullRequest = ticket.pullRequest
        summary = ticket.summary
        self.flow = flow
        sessionID = ticket.sessionID
        context = ticket.context
        question = ticket.question
        mergedAt = ticket.mergedAt
    }

    var ticket: Ticket {
        let ticket = Ticket(id: id, key: key, title: title, details: details, labels: labels, priority: priority,
                            status: status, createdAt: createdAt)
        ticket.brain = brain
        ticket.agentID = agentID
        ticket.reviewerID = reviewerID
        ticket.stage = stage
        ticket.statusLine = statusLine
        ticket.progress = progress
        ticket.additions = additions
        ticket.deletions = deletions
        ticket.place = place
        ticket.pullRequest = pullRequest
        ticket.summary = summary
        ticket.sessionID = sessionID
        ticket.context = context
        // The run that was compacting is gone.
        ticket.context?.isCompacting = false
        ticket.question = question
        ticket.mergedAt = mergedAt
        return ticket
    }
}

/// Everything that is not a ticket or its history. Small, so it is written as one piece.
struct BoardRecord: Codable {
    /// Goes up when a record changes in a way that an older app would get wrong.
    static let newest = 2
    var version: Int? = newest
    var settings: FactorySettings
    var agents: [AgentRecord]
    /// Ticket ids in order, by lane.
    var lanes: [String: [String]]
    var nextNumber: Int
    var mergedTotal: Int
    var parked: [String]
    /// The plan's limit is reached until then.
    var limitedUntil: Date?
    /// Where the project was, to notice that it has moved since.
    var root: URL
}

struct SavedFactory {
    var board: BoardRecord
    var lanes: [TicketStatus: [Ticket]]
    /// By ticket.
    var flows: [String: FlowState]
    var activity: [Activity]
    /// Tickets that were not saved the way this version does it.
    var mended: [Ticket] = []
    /// What the user should know about it.
    var problems: [String] = []

    /// nil for a database nobody has written to yet. Whatever can be read is read, one ticket at a time if it has to be.
    /// `fresh` and `root` are for what is missing.
    init?(_ contents: Storage.Contents, fresh: () -> Seed, root: URL) {
        guard contents.board != nil || !contents.tickets.isEmpty else { return nil }
        let json = JSONDecoder.records, records: [TicketRecord]
        if let fine = try? json.decode([TicketRecord].self, from: Self.list(contents.tickets)) {
            records = fine
        } else {
            let usual = TicketRecord(Ticket(id: "", key: "", title: "Untitled"), FlowState())
            var lost = 0, known: [TicketRecord] = []
            for row in contents.tickets {
                if let record = Mending.read(row, usual: usual), !record.id.isEmpty, !record.key.isEmpty { known.append(record) } else { lost += 1 }
            }
            records = known
            if lost > 0 { problems.append("\(lost.of("ticket")) could not be read, so \(lost == 1 ? "it is" : "they are") not on the board. The rest is as it was, and nothing was deleted.") }
        }
        let tickets = records.map(\.ticket)
        flows = Dictionary(records.compactMap { record in record.flow.map { (record.id, $0) } }) { $1 }
        // Written once more, so that the next start is quick again
        if (try? json.decode([TicketRecord].self, from: Self.list(contents.tickets))) == nil { mended = tickets }

        activity = (try? json.decode([Activity].self, from: Self.list(contents.activity))) ?? contents.activity.compactMap { try? json.decode(Activity.self, from: $0) }
        board = Self.board(contents.board ?? Data("{}".utf8), fresh, root)
        // The first version gave some agents a model of their own, and the user never chose that
        if contents.board != nil, board.version == nil { board.agents = board.agents.map(Self.withoutOldChoice) }
        let numbers = tickets.compactMap { $0.key.split(separator: "-").last.flatMap { Int($0) } }
        board.nextNumber = max(board.nextNumber, (numbers.max() ?? 0) + 1)
        if let version = board.version, version > BoardRecord.newest {
            problems.append("A newer Jellyworks wrote this board. What this one does not know was left out. Update it to be safe.")
        }
        board.version = BoardRecord.newest

        let places = board.lanes.mapValues { Dictionary($0.enumerated().map { ($1, $0) }) { first, _ in first } }
        lanes = Dictionary(grouping: tickets, by: \.status).mapValues { lane in
            let place = places[lane[0].status.rawValue] ?? [:]
            return lane.sorted { place[$0.id, default: .max] < place[$1.id, default: .max] }
        }
    }

    private static let oldChoices: [String: BrainOverride] = [
        "dollop": BrainOverride(model: .opus, thinking: .high), "pudding": BrainOverride(model: .sonnet), "fizz": BrainOverride(thinking: .xhigh),
        "plop": BrainOverride(model: .sonnet, thinking: .medium), "quiver": BrainOverride(model: .haiku), "custard": BrainOverride(model: .opus, thinking: .high),
        "aspic": BrainOverride(model: .sonnet),
    ]

    private static func withoutOldChoice(_ agent: AgentRecord) -> AgentRecord {
        var agent = agent
        if let old = oldChoices[agent.id], agent.brain == old { agent.brain = BrainOverride() }
        return agent
    }

    private static func board(_ data: Data, _ fresh: () -> Seed, _ root: URL) -> BoardRecord {
        if let fine = try? JSONDecoder.records.decode(BoardRecord.self, from: data) { return fine }
        let seed = fresh()
        let usual = BoardRecord(settings: seed.settings, agents: seed.agents.map(AgentRecord.init), lanes: [:], nextNumber: 1, mergedTotal: 0, parked: [], root: root)
        // An agent with something new about it, such as a hat, keeps its name and its work
        var fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let agents = fields["agents"] as? [Any] {
            let plain = AgentRecord(Agent(id: "", name: "Agent", role: .worker, look: JellyLook(color: .mint, shape: .bun, accessory: .none)))
            let known = agents.compactMap { try? JSONSerialization.data(withJSONObject: $0) }.compactMap { Mending.read($0, usual: plain) }.filter { !$0.id.isEmpty }
            let all = known.contains { $0.role == .lead } ? known : usual.agents.filter { $0.role == .lead } + known
            fields["agents"] = (try? JSONSerialization.jsonObject(with: JSONEncoder.records.encode(all))) ?? agents
        }
        return (try? JSONSerialization.data(withJSONObject: fields)).flatMap { Mending.read($0, usual: usual) } ?? usual
    }

    /// Rows as one JSON array, because decoding once is much faster than decoding every row.
    private static func list(_ rows: [Data]) -> Data {
        var json = Data("[".utf8)
        for row in rows {
            if json.count > 1 { json.append(UInt8(ascii: ",")) }
            json.append(row)
        }
        json.append(UInt8(ascii: "]"))
        return json
    }
}

private nonisolated let recordDate = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

extension JSONEncoder {
    static let records: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(recordDate))
        }
        return encoder
    }()
}

extension JSONDecoder {
    static let records: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try Date(decoder.singleValueContainer().decode(String.self), strategy: recordDate)
        }
        return decoder
    }()
}
