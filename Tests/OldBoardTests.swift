import Foundation

// Boards that another version of the app saved, and records that are broken. Nobody may lose a board over that.

private let home = URL(fileURLWithPath: "/tmp/jellyworks-old-app", isDirectory: true)

/// The records as commit b84c116 wrote them, before there was a version, words that were not read, or a skipped check.
private enum Old {
    static func agent(_ id: String, _ role: String, accessory: String = "none") -> String {
        #"{"id":"\#(id)","name":"\#(id.capitalized)","role":"\#(role)","cli":"claude","brain":{},"look":{"color":"mint","shape":"bun","accessory":"\#(accessory)"}}"#
    }
    static func board(_ agents: [String] = [agent("mint", "lead"), agent("grape", "worker"), agent("biscuit", "reviewer")]) -> String {
        #"""
        {"settings":{"running":true,"speed":1,"autopilot":false,"maxParallel":2,"brain":{"model":"haiku","thinking":"low","compactAt":0.7}},
         "agents":[\#(agents.joined(separator: ","))],"lanes":{"todo":["d","c"],"working":["b"],"review":["a"],"merged":[]},
         "nextNumber":12,"mergedTotal":3,"parked":["c"],"root":"file:///tmp/jellyworks-old-app/"}
        """#
    }
    static func flow(_ fields: String = "", approved: Bool = false) -> String {
        #"{\#(fields)"files":2,"rounds":1,"checkFailures":0,"failures":0,"isApproved":\#(approved),"hasUpdated":false,"isMerged":false,"generation":1}"#
    }
    static func ticket(_ id: String, _ number: Int, _ title: String, _ status: String, _ fields: String = "", flow: String = flow()) -> String {
        #"""
        {"id":"\#(id)","key":"JW-\#(number)","createdAt":"2026-12-29T10:00:00.000Z","title":"\#(title)","details":"","labels":["bug"],"priority":2,"brain":{},
         "status":"\#(status)","progress":0,"additions":40,"deletions":4,\#(fields)"flow":\#(flow)}
        """#
    }
    static let ready = ticket("a", 9, "Ready one", "review", #"""
        "agentID":"grape","stage":"approved","statusLine":"Ready to merge","summary":"Built it","sessionID":"s9",
        "place":{"folder":"file:///tmp/jellyworks-old-app/.jellyworks/worktrees/jw-9","branch":"jellyworks/jw-9-ready-one","baseCommit":"abc"},
        "pullRequest":{"number":7,"url":"https://github.com/acme/shop/pull/7","state":"open","checks":"passed","isDraft":false,"isMergeable":true,"head":"def"},
        """#, flow: flow(#""need":{"merge":{}},"branch":"jellyworks/jw-9-ready-one","briefed":"Ready one\n\n","head":"def","#, approved: true))
    static let queued = ticket("b", 10, "Queued one", "working", #""agentID":"grape","stage":"queued","statusLine":"Waiting for Grape","sessionID":"s10","#,
                               flow: flow(#""notes":"Use the old name","branch":"jellyworks/jw-10-queued-one","#))
    static let tickets = [ready, queued, ticket("c", 11, "Second", "todo"), ticket("d", 8, "First", "todo")]
    static let activity = [#"{"id":1,"ticketID":"a","actor":{"user":{}},"kind":"created","text":"Created the ticket","at":"2026-12-29T10:00:00.000Z"}"#,
                           #"{"id":2,"ticketID":"a","actor":{"agent":{"_0":"grape"}},"kind":"note","text":"Built it","at":"2026-12-29T10:05:00.000Z"}"#]
}

private func file(_ folder: URL) -> URL { folder.appending(path: "jellyworks.db") }

/// Puts the rows of the tickets a, b, c and d into a new database, as they are.
private func save(_ board: String?, _ tickets: [String]) throws -> URL {
    let folder = temporaryFolder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let storage = try Storage(file: file(folder))
    var batch = Storage.Batch(board: board.map { Data($0.utf8) })
    batch.tickets = zip(["a", "b", "c", "d"], tickets).map { ($0, false, Data($1.utf8)) }
    batch.activity = Old.activity.enumerated().map { ($0 + 1, "a", Data($1.utf8)) }
    storage.write(batch) { print("    not written: \($0)") }
    storage.finish()
    storage.close()
    return folder
}

private func rows(in folder: URL) -> Storage.Contents? {
    guard let storage = try? Storage(file: file(folder)) else { return nil }
    defer { storage.close() }
    return try? storage.read(activityLimit: 100)
}

private func errors(_ world: World) -> [String] { world.factory.activity.filter { $0.kind == .error }.map(\.text) }
private func files(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains("damaged") } }

func oldBoardTests(_ t: TestRun) async {
    t.check((try? JSONDecoder.records.decode(TicketRecord.self, from: Data(Old.ready.utf8))) == nil, "the old format really is another one")
    guard let folder = try? save(Old.board(), Old.tickets) else { return t.check(false, "an old board") }
    let world = World(folder: folder, root: home), factory = world.factory
    t.check(errors(world) == [] && files(folder) == [], "an old board opens without a word")
    t.check(world.titles(.todo) == ["First", "Second"] && world.titles(.working) == ["Queued one"] && world.titles(.review) == ["Ready one"], "with every ticket where it was")
    t.check(factory.settings.maxParallel == 2 && factory.settings.brain == Brain(model: .haiku, thinking: .low, compactAt: 0.7) && !factory.settings.autopilot, "with its settings")
    t.check(factory.agents.map(\.id) == ["mint", "grape", "biscuit"] && factory.mergedTotal == 3 && factory.parked == ["c"], "its crew and its numbers")
    guard let ready = factory.ticket("a"), let queued = factory.ticket("b") else { return t.check(false, "the tickets are there") }
    t.check(world.need(ready) == .merge && factory.mergeRequest(for: "a")?.head == "def" && ready.pullRequest?.number == 7 && ready.labels == [.bug] && ready.priority == .high, "what was ready still is")
    t.equal(factory.flow(ready).rounds, 1, "and what was known about it")
    t.equal(world.texts(ready), ["Created the ticket", "Built it"], "the history is there")
    await world.advance(World.step)
    t.check(queued.stage == .planning && world.run(queued).job.notes == "Use the old name" && world.run(queued).job.ticket.sessionID == "s10", "what was queued goes on with its notes")
    t.equal(world.add("New").key, "JW-12", "numbers go on")
    t.equal(problems(in: world), [], "sound")

    await factory.close()
    let written = rows(in: folder)
    t.check(written?.tickets.count == 5 && written?.tickets.allSatisfy { (try? JSONDecoder.records.decode(TicketRecord.self, from: $0)) != nil } == true, "from then on every ticket is saved in the new way")

    // One that a newer version saved
    let newer = Old.board().replacingOccurrences(of: #""nextNumber""#, with: #""version":99,"weather":"sunny","nextNumber""#)
    guard let ahead = try? save(newer, Old.tickets) else { return t.check(false, "a newer board") }
    let later = World(folder: ahead, root: home)
    t.check(later.titles(.todo) == ["First", "Second"] && errors(later).count == 1 && errors(later)[0].contains("newer Jellyworks"), "a board of a newer version opens, and says so")
}

func brokenRecordTests(_ t: TestRun) async {
    // Cut off in the middle, between good ones
    var tickets = Old.tickets
    tickets[2] = String(tickets[2].prefix(80))
    guard let folder = try? save(Old.board(), tickets) else { return t.check(false, "a board") }
    let world = World(folder: folder, root: home)
    t.check(world.titles(.todo) == ["First"] && world.titles(.working) == ["Queued one"] && world.titles(.review) == ["Ready one"], "only the broken ticket is missing")
    t.check(errors(world).count == 1 && errors(world)[0].hasPrefix("1 ticket could not be read"), "and the user is told, here \(errors(world))")
    t.check(world.factory.settings.maxParallel == 2 && files(folder) == [], "the board itself stays")
    await world.factory.close()
    t.check(rows(in: folder)?.tickets.contains(Data(tickets[2].utf8)) == true, "what could not be read is not deleted")

    // Words this version does not know
    let odd = Old.ticket("c", 11, "Second", "todo", #""stage":"dreaming","summary":7,"#).replacingOccurrences(of: #"["bug"]"#, with: #"["bug","secret"]"#)
        .replacingOccurrences(of: #""priority":2"#, with: #""priority":9"#)
    let crew = [Old.agent("mint", "lead"), Old.agent("grape", "worker", accessory: "monocle"), Old.agent("biscuit", "reviewer")]
    guard let strange = try? save(Old.board(crew), [Old.ready, Old.queued, odd, Old.tickets[3]]) else { return t.check(false, "a board") }
    let mended = World(folder: strange, root: home), ticket = mended.factory.ticket("c")
    t.check(ticket?.title == "Second" && ticket?.labels == [.bug] && ticket?.priority == .medium && ticket?.stage == nil && ticket?.summary == nil, "unknown words cost a ticket only those words")
    t.check(mended.factory.agent("grape")?.look == JellyLook(color: .mint, shape: .bun, accessory: .none) && mended.factory.agents.count == 3, "and an agent only its hat")
    t.check(mended.titles(.todo) == ["First", "Second"] && errors(mended) == [], "nothing else changes")

    // Without the piece that holds it all together
    for (name, board) in [("no board", nil), ("a broken board", #"{"settings":"#)] as [(String, String?)] {
        guard let folder = try? save(board, Old.tickets) else { return t.check(false, name) }
        let world = World(folder: folder, root: home)
        let all = TicketStatus.allCases.flatMap { world.factory.lane($0) }
        t.check(all.count == 4 && world.factory.agents.contains { $0.role == .lead } && world.factory.agents.contains { $0.role == .worker }, "with \(name) the tickets are there, and a crew")
        t.equal(world.add("New").key, "JW-12", "with \(name) no number is used twice")
        await world.advance(World.step)
        t.equal(world.factory.ticket("b")?.stage, .planning, "with \(name) nobody waits for somebody who is not there")
        t.equal(problems(in: world), [], "with \(name) the board is sound")
    }
}
