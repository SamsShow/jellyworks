import CoreGraphics
import Foundation

func stageTests(_ t: TestRun) {
    let checks = Checks(run: t)
    pathTests(checks)
    poseTests(checks)
    directorTests(checks)
}

/// Puts the name of the test in front of every note.
private final class Checks {
    private let run: TestRun
    private var name = ""

    init(run: TestRun) { self.run = run }

    func test(_ name: String, _ work: () -> Void) {
        self.name = name
        work()
    }

    func expect(_ condition: Bool, _ note: String) { run.check(condition, "\(name): \(note)") }
}

// MARK: - Paths and springs

private let ceiling = 30.0
private let low = Vec(60, 700)
private let high = Vec(900, 300)

private func velocity(_ path: FlightPath, to end: Vec, at time: Double) -> Vec {
    let h = 0.0005
    return (path.point(at: time + h, to: end) - path.point(at: time - h, to: end)) / (2 * h)
}

private func pathTests(_ t: Checks) {
    t.test("a jump starts and ends exactly at its two places") {
        let path = FlightPath.jump(from: low, to: high, ceiling: ceiling)
        t.expect(path.point(at: 0, to: high) == low, "start")
        t.expect(path.point(at: path.duration, to: high) == high, "end")
        t.expect(path.point(at: path.duration * 3, to: high) == high, "long after the end")
    }

    t.test("a jump is a parabola: even speed across and a peak above the straight line") {
        let path = FlightPath.jump(from: low, to: high, ceiling: ceiling)
        let middle = path.point(at: path.duration / 2, to: high)
        let height = FlightPath.arcHeight(from: low, to: high, ceiling: ceiling)
        t.expect(abs(middle.x - 480) < 0.001, "even speed across, got \(middle.x)")
        t.expect(abs(middle.y - (500 - height)) < 0.001, "peak, got \(middle.y)")
        t.expect(height > FlightPath.arcHeight(from: low, to: low + Vec(80, 0), ceiling: ceiling), "longer jumps go higher")
    }

    t.test("a jump never leaves the window at the top") {
        let pairs = [(Vec(0, 60), Vec(900, 70)), (Vec(0, 700), Vec(900, 45)), (Vec(500, 31), Vec(500, 31)), (low, high)]
        for (from, to) in pairs {
            let path = FlightPath.jump(from: from, to: to, ceiling: ceiling)
            let peak = stride(from: 0, through: path.duration, by: 0.005).map { path.point(at: $0, to: to).y }.min()!
            t.expect(peak >= ceiling - 0.01, "from \(from) to \(to) peaks at \(peak)")
        }
    }

    t.test("a flight takes 1000 to 1350 ms, longer for longer ways") {
        let times = [0.0, 200, 600, 3000].map { distance in
            FlightPath.jump(from: low, to: low + Vec(distance, 0), ceiling: ceiling).duration + Flyer.crouchTime + Flyer.landTime
        }
        t.expect(times == times.sorted(), "\(times)")
        t.expect(times.first! >= 0.999 && times.last! <= 1.351, "\(times)")
    }

    t.test("bending in mid-air keeps position and velocity") {
        let first = FlightPath.jump(from: low, to: high, ceiling: ceiling)
        let next = Vec(300, 640)
        for time in [0.05, 0.2, 0.5] {
            let position = first.point(at: time, to: high)
            let before = velocity(first, to: high, at: time)
            let second = FlightPath.bend(from: position, velocity: before, to: next, ceiling: ceiling)
            let after = (second.point(at: 0.0001, to: next) - second.point(at: 0, to: next)) / 0.0001
            t.expect(second.point(at: 0, to: next) == position, "position at \(time)")
            t.expect((after - before).length < before.length * 0.01 + 1, "velocity at \(time): \(before) then \(after)")
            t.expect(second.point(at: second.duration, to: next) == next, "arrives")
        }
    }

    t.test("a carried card starts and stops gently") {
        let path = FlightPath.haul(from: low, velocity: .zero, to: high, ceiling: ceiling)
        t.expect(velocity(path, to: high, at: 0.001).length < 30, "start")
        t.expect(velocity(path, to: high, at: path.duration - 0.001).length < 30, "stop")
    }

    t.test("a destination that jumps is followed smoothly and still reached") {
        var chase = Chase()
        let before = chase.aim(at: Vec(100, 100), progress: 0.2, dt: 0.016)
        let after = chase.aim(at: Vec(100, 180), progress: 0.22, dt: 0.016)
        t.expect(after.y - before.y < 40, "spread out")
        t.expect(chase.aim(at: Vec(100, 180), progress: 1, dt: 0.016) == Vec(100, 180), "exact at the end")
    }

    t.test("springs overshoot, settle, and do not depend on the frame rate") {
        let tuning = Wobble.Tuning(stiffness: 540, damping: 17)
        var spring = Wobble(value: 0)
        var peak = 0.0
        for _ in 0..<120 {
            spring.step(to: 1, tuning, dt: 1 / 60)
            peak = max(peak, spring.value)
        }
        t.expect(peak > 1.1, "overshoots, peak \(peak)")
        t.expect(abs(spring.value - 1) < 0.001 && abs(spring.velocity) < 0.01, "settles at \(spring)")

        var slow = Wobble(value: 0), fast = Wobble(value: 0)
        for _ in 0..<4 { slow.step(to: 1, tuning, dt: 0.048) }
        for _ in 0..<24 { fast.step(to: 1, tuning, dt: 0.008) }
        t.expect(abs(slow.value - fast.value) < 0.00001, "\(slow.value) and \(fast.value)")
        let still = slow
        slow.step(to: 1, tuning, dt: 0)
        t.expect(slow == still, "a frame of no length changes nothing")
    }
}

// MARK: - Poses

private func poseTests(_ t: Checks) {
    t.test("squash, stretch and lean keep the volume") {
        for squash in [0.56, 0.74, 1, 1.36] {
            for stretch in [1, 1.1, 1.26] {
                let pose = FlightPose(center: high, size: 50, lean: 0.2, squash: squash, stretch: stretch, heading: 0.9)
                let m = pose.transform(from: 40)
                let area = m.a * m.d - m.b * m.c
                t.expect(abs(area - 1.5625) < 0.0001, "squash \(squash), stretch \(stretch): \(area)")
            }
        }
    }

    t.test("a squashed jelly keeps its feet on the ground") {
        let feet = CGPoint(x: 0, y: 0.43 * 56)
        for squash in [0.6, 0.8, 1.2] {
            let pose = FlightPose(center: high, size: 56, squash: squash)
            t.expect(abs(feet.applying(pose.transform(from: 56)).y - (high.y + feet.y)) < 0.0001, "squash \(squash)")
        }
    }

    t.test("a landing ends exactly in the resting pose") {
        let agent = makeAgent("a")
        let goal = Perch(center: high, size: 56)
        let flyer = Flyer(agent: agent, origin: .home, from: Perch(center: low, size: 44), heading: .rest(.seat("x")), since: 0)
        var time = 0.0
        while !flyer.hasSettled, time < 3 {
            _ = flyer.step(to: goal, ceiling: ceiling, dt: 1 / 120)
            time += 1 / 120
        }
        let m = flyer.pose.transform(from: 56)
        t.expect(m == CGAffineTransform(translationX: high.x, y: high.y), "\(m)")
        t.expect(flyer.pose.opacity > 0.99, "opaque")
        t.expect(time > 0.95 && time < 1.4, "took \(time) s")
    }

    t.test("a turn in mid-air has no jump between frames") {
        let flyer = Flyer(agent: makeAgent("a"), origin: .home, from: Perch(center: low, size: 44), heading: .rest(.home), since: 0)
        let dt = 1.0 / 120
        for _ in 0..<50 { _ = flyer.step(to: Perch(center: high, size: 56), ceiling: ceiling, dt: dt) }
        let (center, velocity) = (flyer.center, flyer.velocity)
        flyer.aim(at: .rest(.seat("x")))
        _ = flyer.step(to: Perch(center: Vec(200, 650), size: 56), ceiling: ceiling, dt: dt)
        t.expect(((flyer.center - center) / dt - velocity).length < 150, "velocity went from \(velocity) to \(flyer.velocity)")
    }

    t.test("places outside their area move to its nearest edge") {
        let area = CGRect(x: 0, y: 100, width: 200, height: 400)
        let inside = Perch(center: Vec(50, 120), size: 40)
        t.expect(inside.clamped(to: area) == inside, "inside")
        t.expect(Perch(center: Vec(50, 900), size: 40).clamped(to: area) == Perch(center: Vec(50, 500), size: 40, isHidden: true), "below")
    }
}

// MARK: - The director

private func makeAgent(_ id: String) -> Agent {
    Agent(id: id, name: id, role: .worker, look: JellyLook(color: .mint, shape: .bun, accessory: .none))
}

/// A factory and a screen without any UI: fixed places, and a clock that the test moves by hand.
private final class FakeWorld: StageFacts, StageScene {
    var agents = ["lead", "w1", "w2", "w3", "r1"].map { makeAgent($0) }
    var tickets = ["a", "b", "c", "d", "e", "f"].map { Ticket(id: $0, key: $0, title: $0) }
    var settings = FactorySettings()
    func ticket(_ id: String) -> Ticket? { tickets.first { $0.id == id } }

    var canAnimate = true
    var now = 0.0
    var bounds = CGRect(x: 0, y: 0, width: 1400, height: 900)
    var wantsFrames = false
    var hasBoard = true
    var mayPlay = false
    /// Ledges that are scrolled away or covered.
    var lost: Set<Ledge> = []
    /// The lanes move when the window changes its size.
    var shift = 0.0

    // What the board and the overlay show
    var places: [String: Rest] = [:]
    var carried: Set<String> = []
    var landings: [String: Int] = [:]
    var jellies: Set<String> = []
    var cards: Set<String> = []
    var frames = 0
    var bursts = 0
    var players: Set<String> = []
        private var nextPlay = 0.0

    let seed: UInt64
    init(seed: UInt64 = 1) { self.seed = seed }

    private(set) lazy var director = StageDirector(facts: self, scene: self, seed: seed)

    // Changes the way the factory makes them
    func send(_ agentID: String, to ticketID: String?) {
        agents.first { $0.id == agentID }?.ticketID = ticketID
        director.didChange()
    }

    func move(_ ticketID: String, to lane: TicketStatus, by actor: Actor) {
        guard let ticket = ticket(ticketID), ticket.status != lane else { return }
        director.willMove(ticket, to: lane, by: actor)
        ticket.status = lane
        director.didChange()
    }

    func run(_ seconds: Double) {
        let end = now + seconds
        while now < end {
            now += 1.0 / 60
            if now >= nextPlay {
                nextPlay = now + 0.25
                director.play()
            }
            guard wantsFrames else { continue }
            frames += 1
            director.step(at: now)
        }
    }

    private static let columns: [TicketStatus: Double] = [.todo: 300, .working: 560, .review: 820, .merged: 1080]
    private func row(_ id: String) -> Double { 120 + Double(id.utf8.first! % 6) * 110 }

    func home(of agent: Agent) -> Perch? {
        hasBoard ? Perch(center: Vec(40, 200 + Double(agent.id.utf8.last! % 7) * 50), size: 44) : nil
    }
    func seat(on ticket: Ticket, for agent: Agent) -> Perch? {
        guard hasBoard else { return nil }
        return Perch(center: Vec(Self.columns[ticket.status]! + 200, row(ticket.id) + 60), size: 56, isHidden: row(ticket.id) > 600)
    }
    func card(_ ticketID: String, in lane: TicketStatus) -> CardSight? {
        guard hasBoard else { return nil }
        return CardSight(rect: CGRect(x: Self.columns[lane]!, y: row(ticketID), width: 240, height: lane == .todo ? 90 : 130))
    }

    private static let rims = TicketStatus.allCases.flatMap { status in (0..<3).map { Ledge.rim(status, $0) } }

    func ledges() -> [Ledge: Vec] {
        let all = Self.rims + tickets.map { Ledge.card($0.id) }
        return Dictionary(uniqueKeysWithValues: all.compactMap { ledge in perch(on: ledge).map { (ledge, $0.center) } })
    }
    func perch(on ledge: Ledge) -> Perch? {
        guard hasBoard, !lost.contains(ledge) else { return nil }
        switch ledge {
        case .rim(let status, let slot): return Perch(center: Vec(Self.columns[status]! + shift + 100 + Double(slot) * 56, 60), size: 52)
        case .card(let id):
            guard let ticket = ticket(id), !carried.contains(id) else { return nil }
            return Perch(center: Vec(Self.columns[ticket.status]! + shift + 120, row(id) - 20), size: 52)
        case .bar: return nil
        }
    }

    func publish(_ agentID: String, at place: Rest?) { places[agentID] = place }
    func forget(_ agentID: String) { places[agentID] = nil }
    func setCarried(_ ticketID: String, _ isCarried: Bool) {
        if isCarried { carried.insert(ticketID) } else { carried.remove(ticketID) }
    }
    func cardLanded(_ ticketID: String) { landings[ticketID, default: 0] += 1 }

    func playersChanged(_ agentIDs: Set<String>) { players = agentIDs }
    func setSpirits(_ spirits: Spirits, of agentID: String) {}
    func setCurtain(_ edge: Double?, for agentID: String) {}
    func showJelly(_ flyer: Flyer) { jellies.insert(flyer.agent.id) }
    func headingChanged(_ flyer: Flyer) {}
    func touchedDown(_ flyer: Flyer) {}
    func draw(_ pose: FlightPose, for agentID: String) {}
    func hideJelly(_ agentID: String) { jellies.remove(agentID) }
    func liftCard(_ ticket: Ticket) -> CardSight? {
        guard let sight = card(ticket.id, in: ticket.status) else { return nil }
        cards.insert(ticket.id)
        return sight
    }
    func renewCard(_ ticket: Ticket, width: Double) {}
    func draw(_ pose: CardPose, for ticketID: String) {}
    func hideCard(_ ticketID: String) { cards.remove(ticketID) }
    func dropletFell(from flyer: Flyer) {}
    func confetti(over rect: CGRect) { bursts += 1 }
    func clear() {
        jellies.removeAll()
        cards.removeAll()
    }

    // The two rules that the whole interface rests on. Both return what is wrong, or nil.

    /// An agent is in the overlay exactly when the board does not draw it, and never sits on a card that is in the air.
    var doubleOrMissing: String? {
        for agent in agents {
            let place = places[agent.id]
            if jellies.contains(agent.id) != (place == nil) { return "\(agent.id) is at \(String(describing: place))" }
            if case .seat(let id) = place, carried.contains(id) { return "\(agent.id) sits on \(id), which is in the air" }
        }
        for id in players {
            guard let agent = agents.first(where: { $0.id == id }) else { return "\(id) plays but does not exist" }
            if agent.ticketID != nil { return "\(id) plays instead of working" }
        }
        if players.count > Troupe.most { return "\(players.count) play at once" }
        return carried == cards ? nil : "hidden cards \(carried), flying cards \(cards)"
    }

    var outOfPlace: String? {
        for agent in agents {
            let wanted = agent.ticketID.map(Rest.seat) ?? .home
            if places[agent.id] != wanted { return "\(agent.id) is at \(String(describing: places[agent.id])), not \(wanted)" }
        }
        return carried.isEmpty && jellies.isEmpty && cards.isEmpty ? nil : "something is still in the air"
    }
}

private func directorTests(_ t: Checks) {
    func world(_ seed: UInt64 = 1) -> FakeWorld {
        let world = FakeWorld(seed: seed)
        world.director.settleAll()
        return world
    }
    func expectSettled(_ world: FakeWorld, _ when: String) {
        let problem = world.outOfPlace
        t.expect(problem == nil, "\(when): \(problem ?? "")")
    }

    t.test("everybody is in place from the start, without a frame") {
        let world = world()
        expectSettled(world, "at the start")
        world.run(0.2)
        t.expect(world.frames == 0, "frames")
    }

    t.test("an agent flies to its ticket in about a second, then the frames stop") {
        let world = world()
        world.send("w1", to: "a")
        t.expect(world.jellies == ["w1"], "took off")
        world.run(0.8)
        t.expect(world.jellies == ["w1"], "still in the air")
        world.run(0.6)
        expectSettled(world, "after the flight")
        let frames = world.frames
        world.run(1)
        t.expect(world.frames == frames, "no more frames")
    }

    t.test("an agent turns round in mid-air") {
        let world = world()
        world.send("w1", to: "a")
        world.run(0.4)
        world.send("w1", to: nil)
        world.run(1.6)
        expectSettled(world, "after the turn")
    }

    t.test("the agent that moves a ticket carries the card, then sits down on it") {
        let world = world()
        world.send("w1", to: "a")
        world.run(1.6)
        world.move("a", to: .working, by: .agent("w1"))
        t.expect(world.carried == ["a"] && world.jellies == ["w1"], "picked up")
        world.run(3)
        expectSettled(world, "after the carry")
        t.expect(world.landings["a"] == 1, "one bounce")
    }

    t.test("a card is carried even if its carrier is still on the way") {
        let world = world()
        world.send("w1", to: "a")
        world.run(0.2)
        world.move("a", to: .working, by: .agent("w1"))
        t.expect(world.carried == ["a"], "picked up")
        world.run(4)
        expectSettled(world, "after the carry")
    }

    t.test("a carrier that is done by the time it lands goes home") {
        let world = world()
        world.send("w1", to: "a")
        world.run(1.6)
        world.move("a", to: .review, by: .agent("w1"))
        world.run(0.8)
        world.send("w1", to: nil)
        t.expect(world.carried == ["a"], "still carrying")
        world.run(3)
        expectSettled(world, "after the carry")
        t.expect(world.places["w1"] == .home, "went home")
    }

    t.test("a card moved by the user is not carried, and a carried one is given up") {
        let world = world()
        world.move("b", to: .review, by: .user)
        t.expect(world.carried.isEmpty, "not carried")
        world.send("w1", to: "a")
        world.run(1.6)
        world.move("a", to: .working, by: .agent("w1"))
        world.run(0.5)
        world.move("a", to: .todo, by: .user)
        world.send("w1", to: nil)
        t.expect(world.carried.isEmpty, "given up")
        world.run(2)
        expectSettled(world, "afterwards")
    }

    t.test("every merge gets one burst of confetti, several at once too") {
        let world = world()
        world.move("a", to: .merged, by: .user)
        world.move("b", to: .merged, by: .user)
        world.move("c", to: .merged, by: .agent("lead"))
        world.run(4)
        t.expect(world.bursts == 3, "\(world.bursts) bursts")
        expectSettled(world, "afterwards")
    }

    t.test("nobody flies when motion is off, the board is gone or everything is replaced") {
        let world = world()
        world.send("w1", to: "a")
        world.run(0.2)
        world.director.settleAll()
        expectSettled(world, "after a reset")
        world.canAnimate = false
        world.send("w2", to: "b")
        world.move("b", to: .working, by: .agent("w2"))
        expectSettled(world, "without motion")
        world.canAnimate = true
        world.hasBoard = false
        world.send("w3", to: "c")
        world.move("c", to: .merged, by: .agent("w3"))
        expectSettled(world, "without a board")
        world.move("d", to: .merged, by: .user)
        t.expect(!world.wantsFrames, "no frames for confetti that nobody would see")
        world.hasBoard = true
        world.move("e", to: .merged, by: .user)
        world.hasBoard = false
        world.run(0.4)
        t.expect(!world.wantsFrames, "nor when the board goes away in the meantime")
    }

    t.test("everybody settles when frames stop coming") {
        let world = world()
        world.send("w1", to: "a")
        world.now += 5
        world.director.checkPulse()
        expectSettled(world, "after the pulse check")
    }

    t.test("a flight ends even if its destination keeps changing") {
        let world = world()
        for turn in 0..<40 {
            world.send("w1", to: turn % 2 == 0 ? "a" : "b")
            world.run(0.2)
        }
        world.run(2)
        expectSettled(world, "in the end")
    }

    playTests(t, world, expectSettled)

    t.test("random changes always end with every agent in its place") {
        for seed in 1...60 {
            var state = seed
            func random() -> Double {
                state = state * 48271 % 2_147_483_647
                return Double(state) / 2_147_483_647
            }
            func pick<T>(_ items: [T]) -> T { items[Int(random() * Double(items.count))] }
            let world = world(UInt64(seed))
            world.settings.speed = pick([1, 2, 4])
            world.mayPlay = seed % 4 != 0
            var problem: String?

            for _ in 0..<50 {
                let agent = pick(world.agents).id, ticket = pick(world.tickets).id
                switch random() {
                case ..<0.4: world.send(agent, to: random() < 0.4 ? nil : ticket)
                case ..<0.7: world.move(ticket, to: pick(TicketStatus.allCases), by: .agent(random() < 0.05 ? "gone" : agent))
                case ..<0.8: world.move(ticket, to: pick(TicketStatus.allCases), by: .user)
                case ..<0.83 where world.agents.count > 2:
                    world.agents.removeAll { $0.id == agent }
                    world.director.didChange()
                case ..<0.86 where world.tickets.count > 2:
                    for agent in world.agents where agent.ticketID == ticket { agent.ticketID = nil }
                    world.tickets.removeAll { $0.id == ticket }
                    world.director.didChange()
                case ..<0.88:
                    world.lost = Set(world.ledges().keys.filter { _ in random() < 0.4 })
                    world.director.boardMoved()
                case ..<0.89:
                    world.shift = random() * 80 - 40
                    world.director.boardMoved()
                case ..<0.9: world.director.shoo(from: Vec(300 + random() * 900, 60), reach: 90)
                case ..<0.91:
                    world.mayPlay.toggle()
                    world.director.boardMoved()
                case ..<0.92: world.director.settleAll()
                case ..<0.94: world.hasBoard.toggle()
                default: break
                }
                problem = problem ?? world.doubleOrMissing
                world.run(random() * 0.7)
                problem = problem ?? world.doubleOrMissing
            }
            world.mayPlay = false
            world.run(StageDirector.flightLimit * 2)
            t.expect(problem == nil, "seed \(seed), on the way: \(problem ?? "")")
            expectSettled(world, "seed \(seed)")
            t.expect(!world.wantsFrames, "seed \(seed): frames stop")
        }
    }
}

private func playTests(_ t: Checks, _ world: (UInt64) -> FakeWorld, _ expectSettled: (FakeWorld, String) -> Void) {
    t.test("idle agents play, at most four at a time, and there is nearly always one in the air") {
        let world = world(3)
        world.mayPlay = true
        world.run(3)
        var most = 0, flying = 0.0
        for _ in 0..<600 {
            world.run(0.05)
            most = max(most, world.players.count)
            if world.wantsFrames { flying += 1 }
            if let problem = world.doubleOrMissing { return t.expect(false, problem) }
        }
        t.expect(most == Troupe.most, "\(most) at once")
        t.expect(world.players.contains("lead"), "the lead is one of them")
        t.expect(flying > 300, "in motion \(Int(flying / 6))% of the time")
        world.mayPlay = false
        world.run(3)
        expectSettled(world, "when play is over")
        let frames = world.frames
        world.run(2)
        t.expect(world.frames == frames, "and the frames stop")
    }

    t.test("work comes before play") {
        let world = world(5)
        world.mayPlay = true
        world.run(6)
        guard let player = world.players.sorted().first else { return t.expect(false, "nobody plays") }
        world.send(player, to: "a")
        t.expect(!world.players.contains(player), "stops playing at once")
        world.run(1.6)
        t.expect(world.places[player] == .seat("a"), "and is at its ticket, not at \(String(describing: world.places[player]))")
    }

    t.test("every game can be played") {
        var dice = Dice(state: 7)
        let ledges = Dictionary(uniqueKeysWithValues: FakeWorld().ledges().map { ($0.key, $0.value) })
        let ground = Playground(ledges, taken: [])
        let players = ["a", "b", "c"].map { (id: $0, at: Vec(500, 60)) }
        for game in Game.allCases {
            let scripts = (0..<20).compactMap { _ in game.script(for: players, on: ground, &dice) }
            t.expect(!scripts.isEmpty && scripts.allSatisfy { $0.count == game.cast }, "\(game)")
        }
    }

    t.test("no game comes twice in a row, and new ones start every second or two") {
        var troupe = Troupe(seed: 11)
        let ledges = FakeWorld().ledges(), players = ["a", "b", "c", "d"].map { (agent: makeAgent($0), at: Vec(500, 60)) }
        var last: Game?, starts: [Double] = [], twice = false
        for tick in 0..<400 {
            guard troupe.deal(players, on: ledges, taken: [], isCrowd: true, now: Double(tick) / 4) else { continue }
            twice = twice || troupe.lastGame == last
            last = troupe.lastGame
            starts.append(Double(tick) / 4)
        }
        let gaps = zip(starts, starts.dropFirst()).map { $1 - $0 }
        t.expect(!twice, "repeats")
        t.expect(gaps.count > 50 && gaps.allSatisfy { (0.9...2).contains($0) }, "gaps from \(gaps.min() ?? 0) to \(gaps.max() ?? 0) s")
    }

    t.test("players on a ledge that goes away jump to another one or go home") {
        let world = world(8)
        world.mayPlay = true
        world.run(5)
        world.lost = Set(world.ledges().keys)
        world.director.boardMoved()
        world.run(2)
        t.expect(world.doubleOrMissing == nil, world.doubleOrMissing ?? "")
        expectSettled(world, "without ledges")
    }

    t.test("when the next one arrives, the one who leaves waits for it, and then really leaves") {
        for speed in [1.0, 2, 4] {
            let world = world(1)
            world.settings.speed = speed
            world.send("w1", to: "a")
            world.run(1.6)
            world.agents.first { $0.id == "r1" }?.ticketID = "a"
            world.send("w1", to: nil)
            t.expect(world.jellies == ["w1", "r1"], "both are up at \(speed)x")
            world.run(0.5)
            t.expect(world.jellies.contains("w1"), "still there at \(speed)x")
            world.run(3.5)
            expectSettled(world, "after the goodbye at \(speed)x")
        }
    }
}
