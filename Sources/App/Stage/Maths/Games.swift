import Foundation

/// Somewhere to sit and play. Ledges lie on edges and in gaps, so whoever sits there hides no title.
enum Ledge: Hashable {
    /// On the top edge of a lane, in the empty part of its header. Slots count from the left.
    case rim(TicketStatus, Int)
    /// Standing on a card.
    case card(String)
    /// On the lower edge of the top bar, where the bar is empty.
    case bar(Int)
}

/// What a face shows between two jumps.
enum Spirits { case calm, curious, giddy, cheering }

/// One step of a game.
enum Move: Equatable {
    case hop(Ledge)
    /// A hop with a somersault.
    case flip(Ledge)
    /// Drops behind a ledge and looks over it.
    case hide(Ledge)
    case duck(Bool)
    /// Straight up and down again, on the spot.
    case bounce
    /// Waits for a friend to sit down next to it, then the two bump into each other.
    case bump(String)
    case rest(Double, Spirits)

    var ledge: Ledge? {
        switch self {
        case .hop(let ledge), .flip(let ledge), .hide(let ledge): ledge
        case .duck, .bounce, .bump, .rest: nil
        }
    }
}

/// Seeded, so that a test can play the same games again (splitmix64).
struct Dice: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// The ledges a game can use, with everybody else's places taken out.
struct Playground {
    typealias Place = (ledge: Ledge, at: Vec)
    /// From left to right.
    let places: [Place]
    /// The ledges along the top of the board, where the long runs happen.
    let top: [Place]

    /// Closer than this, two would sit in each other's lap.
    static let elbowRoom = 48.0

    init(_ ledges: [Ledge: Vec], taken: [Vec]) {
        places = ledges.filter { place in taken.allSatisfy { ($0 - place.value).length >= Self.elbowRoom } }
            .map { ($0.key, $0.value) }.sorted { ($0.at.x, $0.at.y) < ($1.at.x, $1.at.y) }
        let highest = places.map(\.at.y).min() ?? 0
        top = places.filter { $0.at.y < highest + 45 }
    }

    /// Stops along the top, one long stride apart, all in one direction if there is room.
    func run(from start: Vec, stops: Int, _ dice: inout Dice) -> [Ledge] {
        guard let left = top.first?.at.x, let right = top.last?.at.x else { return [] }
        var side = start.x - left < right - start.x ? 1.0 : -1.0
        var (here, run) = (start.x, [Ledge]())
        while run.count < stops {
            func reachable(_ place: Place) -> Bool { (130...460).contains((place.at.x - here) * side) && !run.contains(place.ledge) }
            var next = top.filter(reachable).randomElement(using: &dice)
            if next == nil {
                side = -side
                next = top.filter(reachable).randomElement(using: &dice)
            }
            guard let next else { break }
            run.append(next.ledge)
            here = next.at.x
        }
        return run
    }

    /// Places next to each other on one level.
    func row(of count: Int, apart: ClosedRange<Double>, _ dice: inout Dice) -> [Ledge]? {
        let rows = top.indices.compactMap { start -> [Ledge]? in
            var row = [top[start]]
            for place in top[(start + 1)...] where row.count < count {
                let last = row[row.count - 1].at
                if apart.contains(place.at.x - last.x), abs(place.at.y - last.y) < 14 { row.append(place) }
            }
            return row.count == count ? row.map(\.ledge) : nil
        }
        return rows.randomElement(using: &dice)
    }
}

enum Game: CaseIterable {
    case stroll, lookout, trampoline, somersault, peekaboo, chase, leapfrog, meeting, huddle

    var cast: Int {
        switch self {
        case .stroll, .lookout, .trampoline, .somersault, .peekaboo: 1
        case .chase, .leapfrog, .meeting: 2
        case .huddle: 3
        }
    }

    /// How often it comes up. Games for two or three are the most fun to watch.
    var appeal: Double {
        switch self {
        case .lookout: 0.6
        case .stroll, .somersault, .peekaboo: 1
        case .trampoline: 1.4
        case .chase, .leapfrog, .meeting: 2
        case .huddle: 1.6
        }
    }

    /// Everybody's steps, or nil when the board has no room for this game right now.
    func script(for players: [(id: String, at: Vec)], on ground: Playground, _ dice: inout Dice) -> [String: [Move]]? {
        guard players.count >= cast else { return nil }
        let (one, start) = players[0]
        let two = players.count > 1 ? players[1].id : ""
        func pause(_ range: ClosedRange<Double>) -> Double { .random(in: range, using: &dice) }

        switch self {
        case .stroll:
            let run = ground.run(from: start, stops: .random(in: 2...4, using: &dice), &dice)
            guard run.count >= 2 else { return nil }
            return [one: run.map(Move.hop) + [.rest(pause(0.5...1.2), .calm)]]

        case .lookout:
            guard let place = ground.places.randomElement(using: &dice) else { return nil }
            return [one: [.hop(place.ledge), .rest(pause(1.4...2.6), .curious)]]

        case .trampoline:
            let cards = ground.places.filter { if case .card = $0.ledge { true } else { false } }
            guard let card = cards.randomElement(using: &dice) else { return nil }
            let bounces = Array(repeating: Move.bounce, count: .random(in: 2...3, using: &dice))
            return [one: [.hop(card.ledge)] + bounces + [.rest(pause(0.7...1.4), .giddy)]]

        case .somersault:
            guard let place = ground.places.filter({ ($0.at - start).length > 380 }).randomElement(using: &dice) else { return nil }
            return [one: [.flip(place.ledge), .rest(pause(0.7...1.4), .cheering)]]

        case .peekaboo:
            guard let place = ground.places.randomElement(using: &dice),
                  let next = ground.places.filter({ (80...420).contains(($0.at - place.at).length) }).randomElement(using: &dice)
            else { return nil }
            return [one: [.hide(place.ledge), .rest(pause(0.9...1.3), .curious), .duck(true), .rest(0.45, .curious), .duck(false),
                          .rest(pause(0.6...1), .giddy), .hop(next.ledge), .rest(pause(0.4...0.9), .giddy)]]

        case .chase:
            let run = ground.run(from: start, stops: 4, &dice)
            guard run.count >= 3 else { return nil }
            // The second one lands wherever the first has just left.
            return [one: run.map(Move.hop) + [.rest(pause(0.8...1.4), .giddy)],
                    two: [.rest(0.38, .giddy)] + run.dropLast().map(Move.hop) + [.rest(pause(0.8...1.4), .giddy)]]

        case .leapfrog:
            guard var row = ground.row(of: 4, apart: 48...200, &dice) else { return nil }
            if Bool.random(using: &dice) { row.reverse() }
            return [one: [.hop(row[0]), .rest(0.55, .giddy), .hop(row[2]), .rest(pause(1.1...1.7), .cheering)],
                    two: [.rest(0.12, .giddy), .hop(row[1]), .rest(1.15, .giddy), .hop(row[3]), .rest(pause(0.7...1.3), .cheering)]]

        case .meeting:
            guard let row = ground.row(of: 2, apart: 48...80, &dice) else { return nil }
            let joy = pause(1...1.7)
            return [one: [.hop(row[0]), .bump(two), .rest(joy, .giddy)], two: [.hop(row[1]), .bump(one), .rest(joy, .giddy)]]

        case .huddle:
            guard let row = ground.row(of: 3, apart: 48...80, &dice) else { return nil }
            return Dictionary(uniqueKeysWithValues: zip(players, row).enumerated().map { index, pair in
                (pair.0.id, [.rest(Double(index) * 0.14, .giddy), .hop(pair.1), .rest(pause(1.5...2.2), .cheering)])
            })
        }
    }
}

/// Who is out playing, and what each of them does next.
struct Troupe {
    struct Member {
        /// What is left of its game. Empty means free for the next one.
        var moves: [Move] = []
        var restsUntil = 0.0
        /// From then on it goes home when it gets the chance.
        var tiredAt: Double
    }

    static let most = 4
    private(set) var members: [String: Member] = [:]
    private var dice: Dice
    private(set) var lastGame: Game?
    private var nextGame = 0.0
    private var napsUntil: [String: Double] = [:]

    init(seed: UInt64) { dice = Dice(state: seed) }

    var ids: Set<String> { Set(members.keys) }
    var hasRoom: Bool { members.count < Self.most }

    subscript(_ id: String) -> Member? {
        get { members[id] }
        set { members[id] = newValue }
    }

    mutating func join(_ agent: Agent, now: Double) {
        guard members[agent.id] == nil else { return }
        // The lead likes to be out and about.
        members[agent.id] = Member(tiredAt: now + .random(in: agent.role == .lead ? 50...90 : 16...34, using: &dice))
    }

    mutating func goHome(_ id: String, now: Double) {
        members[id] = nil
        napsUntil[id] = now + .random(in: 4...8, using: &dice)
    }

    mutating func leave(_ id: String) { members[id] = nil }

    mutating func removeAll() {
        members.removeAll()
        nextGame = 0
    }

    func isRested(_ id: String, now: Double) -> Bool { now >= napsUntil[id, default: 0] }

    mutating func pick(_ places: [Playground.Place]) -> Playground.Place? { places.randomElement(using: &dice) }

    /// Starts the next game when it is time. `free` are the ones with nothing to do, with their places.
    mutating func deal(_ free: [(agent: Agent, at: Vec)], on ledges: [Ledge: Vec], taken: [Vec], isCrowd: Bool, now: Double) -> Bool {
        guard now >= nextGame, !free.isEmpty else { return false }
        let ground = Playground(ledges, taken: taken)
        let spare = Self.most - members.count
        var guests = 0
        // Whoever has been sitting for long is likely to be next, and so is the lead.
        let players = free.map { player in
            let wait = members[player.agent.id].map { min(1, (now - $0.restsUntil) / 4) } ?? 0.5
            return (player, Double.random(in: 0..<1, using: &dice) + wait * 0.8 + (player.agent.role == .lead ? 0.35 : 0))
        }
            .sorted { $0.1 > $1.1 }.map(\.0)
            .filter { player in
                guard members[player.agent.id] == nil else { return true }
                guests += 1
                return guests <= spare
            }
        // A weighted shuffle: the first game that fits is played.
        let games = Game.allCases.filter { $0 != lastGame && $0.cast <= players.count }
            .map { ($0, pow(Double.random(in: 0..<1, using: &dice), 1 / $0.appeal)) }
            .sorted { $0.1 > $1.1 }.map(\.0)
        for game in games {
            guard let script = game.script(for: players.map { ($0.agent.id, $0.at) }, on: ground, &dice) else { continue }
            for player in players {
                guard let moves = script[player.agent.id] else { continue }
                join(player.agent, now: now)
                members[player.agent.id]?.moves = moves
                members[player.agent.id]?.restsUntil = now
            }
            lastGame = game
            nextGame = now + .random(in: isCrowd ? 0.9...1.5 : 1.8...3, using: &dice)
            return true
        }
        nextGame = now + 1
        return false
    }
}
