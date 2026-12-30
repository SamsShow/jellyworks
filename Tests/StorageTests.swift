import Foundation
import SQLite3

func storageTests(_ t: TestRun) async {
    let before = World()
    before.factory.updateSettings { ($0.maxParallel, $0.brain.model) = (3, .haiku) }
    let ready = await before.ready()
    let checked = await before.reviewing("Checked"), fetching = before.add("Fetching")
    before.factory.start(fetching.id)
    _ = await before.building("Busy")
    let queued = before.add("Queued")
    before.factory.start(queued.id)
    let idle = before.factory.createTicket(title: "Idle \u{1F600} \"quoted\"", details: "Two\nlines", labels: [.bug, .infra], priority: .urgent,
                                           brain: BrainOverride(model: .fable))
    let after = await before.reopened()
    let factory = after.factory
    t.equal(problems(in: after), [], "sound after a restart")
    t.check(factory.settings.maxParallel == 3 && factory.settings.brain.model == .haiku, "settings are kept")
    for lane in TicketStatus.allCases { t.equal(factory.lane(lane).map(\.id), before.factory.lane(lane).map(\.id), "\(lane) keeps its order") }
    await after.settle()
    t.check(after.runner.runs.contains { $0.job.ticket.id == checked.id && $0.job.kind == .review }, "a review gets a fresh run")
    t.equal(factory.ticket(queued.id)?.stage, .queued, "the queue is kept")
    let same = factory.ticket(idle.id)!
    t.check(same.title == idle.title && same.details == idle.details && same.labels == idle.labels && same.priority == .urgent
            && same.brain.model == .fable && abs(same.createdAt.timeIntervalSince(idle.createdAt)) < 0.001, "every field comes back")
    let done = factory.ticket(ready.id)!
    t.check(done.place == ready.place && done.pullRequest == ready.pullRequest && done.summary == "Built it" && done.sessionID == ready.sessionID
            && factory.flow(done) == before.factory.flow(ready) && factory.mergeRequest(for: done.id) == before.factory.mergeRequest(for: ready.id),
            "and so do the folder, the pull request and what it waits for")
    t.equal(factory.activity(for: checked.id).map(\.kind), before.factory.activity(for: checked.id).map(\.kind), "history is kept")
    t.equal(after.add("New").key, "JW-7", "numbers go on")
    after.factory.stop(checked.id)
    t.equal(after.factory.activity(for: checked.id).last?.kind, .stopped, "a history that is open stays up to date")

    let lazy = World()
    _ = lazy.add("Saved by itself")
    await lazy.advance(1.1)
    lazy.factory.flush()
    t.equal(lazy.clock.pending, 0, "no timer is left after a save")
    t.equal(World(folder: lazy.folder).titles(.todo), ["Saved by itself"], "changes are saved without being asked")
    lazy.factory.deleteTicket(lazy.factory.lane(.todo)[0].id)
    lazy.factory.flush()
    t.equal(World(folder: lazy.folder).titles(.todo), [], "a deleted ticket stays deleted")

    let one = World(), two = World()
    _ = one.add("In one")
    one.factory.flush()
    t.check(World(folder: two.folder).titles(.todo) == [] && World(folder: one.folder).titles(.todo) == ["In one"], "every project has a board of its own")

    let locked = World()
    locked.factory.flush()
    var other: OpaquePointer?
    sqlite3_open(locked.folder.appending(path: "jellyworks.db").path, &other)
    sqlite3_exec(other, "BEGIN IMMEDIATE", nil, nil, nil)
    _ = locked.add("While locked")
    locked.factory.flush()
    sqlite3_close(other)
    _ = locked.add("After")
    locked.factory.flush()
    t.equal(World(folder: locked.folder).titles(.todo), ["While locked", "After"], "a write that failed is tried again")

    damage(t, "that is not a database") { Data(repeating: 0x5A, count: 40_000) }
    damage(t, "with broken pages") { original in
        var data = original
        for index in stride(from: 5000, to: data.count, by: 7) { data[index] = 0x5A }
        return data
    }

    let blocked = temporaryFolder()
    FileManager.default.createFile(atPath: blocked.path, contents: Data())
    let unsaved = World(folder: blocked)
    t.check(unsaved.factory.activity.first?.kind == .error, "a folder that cannot be used is reported")
    let kept = await unsaved.building()
    t.check(kept.stage == .planning && unsaved.factory.activity(for: kept.id).count == 3, "and the app works without saving")

    speed(t)
}

private func damage(_ t: TestRun, _ name: String, _ breakIt: () -> Data) { damage(t, name) { _ in breakIt() } }

private func damage(_ t: TestRun, _ name: String, _ breakIt: (Data) -> Data) {
    let folder = temporaryFolder(), files = FileManager.default
    // Through a copy, because the first world still has the original open.
    let source = World(seed: { SampleBoard.full($0, root: folder) })
    source.factory.flush()
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "jellyworks.db")
    try? files.copyItem(at: source.folder.appending(path: "jellyworks.db"), to: file)
    let whole = (try? Data(contentsOf: file)) ?? Data()
    let broken = breakIt(whole)
    try? broken.write(to: file)

    let world = World(folder: folder)
    let kept = (try? files.contentsOfDirectory(atPath: folder.path))?.filter { $0.hasPrefix("jellyworks damaged 20") && $0.hasSuffix(".db") } ?? []
    t.equal(kept.count, 1, "a file \(name) is set aside")
    if let name = kept.first { t.equal(try? Data(contentsOf: folder.appending(path: name)), broken, "and not changed") }
    t.check(world.factory.lane(.todo).isEmpty && world.factory.agents.count == 4, "then there is a new board")
    t.check(world.factory.activity.contains { $0.kind == .error && $0.text.contains("jellyworks damaged") }, "and the user is told")
    world.factory.flush()
    t.equal(World(folder: folder).factory.activity.count { $0.kind == .error }, 1, "the new file works")
}

private func speed(_ t: TestRun) {
    let big = World(seed: { now in
        var seed = SampleBoard.full(now, root: testFolder)
        let extra = (0..<450).map { index in
            let spec = Catalog.todo[index % Catalog.todo.count]
            return Ticket(key: "JW-\(1000 + index)", title: spec.title, details: spec.details, labels: spec.labels, priority: spec.priority)
        }
        seed.lanes[.todo]! += extra
        seed.history += extra.flatMap { ticket in
            (0..<10).map { Seed.Event(ticketID: ticket.id, actor: .user, kind: .note, text: "Entry \($0)", at: now) }
        }
        return seed
    })
    big.factory.flush()
    var times: [Double] = []
    for _ in 0..<5 {
        let start = ProcessInfo.processInfo.systemUptime
        let world = World(folder: big.folder)
        times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        t.check(world.factory.lane(.todo).count == 472, "every ticket is back")
    }
    let median = times.sorted()[2]
    print("       opening 501 tickets took \(times.map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: ", ")) ms")
    t.check(median < 50, "500 tickets open in under 50 ms, here \(Int(median))")
}
