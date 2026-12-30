import CoreGraphics
import Foundation

/// What the director needs to know about the factory. `Factory` fits as it is.
protocol StageFacts: AnyObject {
    var agents: [Agent] { get }
    var settings: FactorySettings { get }
    func ticket(_ id: String) -> Ticket?
}

/// Everything the director needs from the screen. The tests use a fake one.
protocol StageScene: AnyObject {
    /// False when the window is hidden or motion is reduced. Then characters change places without a flight.
    var canAnimate: Bool { get }
    var now: Double { get }
    var bounds: CGRect { get }
    /// While true, the scene calls `StageDirector.step` once per frame.
    var wantsFrames: Bool { get set }
    /// False while idle agents have to stay at home.
    var mayPlay: Bool { get }

    // Measuring. nil means that there is nothing on screen to go by.
    func home(of agent: Agent) -> Perch?
    func seat(on ticket: Ticket, for agent: Agent) -> Perch?
    func card(_ ticketID: String, in lane: TicketStatus) -> CardSight?
    /// Every ledge that is free to play on, with the middle of whoever would sit there.
    func ledges() -> [Ledge: Vec]
    /// nil when the ledge is gone, covered or out of sight.
    func perch(on ledge: Ledge) -> Perch?

    // Telling the board what to draw. A place of nil means in the air.
    func publish(_ agentID: String, at place: Rest?)
    func forget(_ agentID: String)
    func setCarried(_ ticketID: String, _ isCarried: Bool)
    func cardLanded(_ ticketID: String)
    func playersChanged(_ agentIDs: Set<String>)

    // The overlay's own characters and cards.
    func showJelly(_ flyer: Flyer)
    func headingChanged(_ flyer: Flyer)
    func touchedDown(_ flyer: Flyer)
    func setSpirits(_ spirits: Spirits, of agentID: String)
    /// Hides everything of a jelly below `edge`. nil shows all of it.
    func setCurtain(_ edge: Double?, for agentID: String)
    func draw(_ pose: FlightPose, for agentID: String)
    func hideJelly(_ agentID: String)
    /// Takes a picture of the card as it is now. nil when it is not on screen.
    func liftCard(_ ticket: Ticket) -> CardSight?
    func renewCard(_ ticket: Ticket, width: Double)
    func draw(_ pose: CardPose, for ticketID: String)
    func hideCard(_ ticketID: String)
    func dropletFell(from flyer: Flyer)
    func confetti(over rect: CGRect)
    /// Takes everything out of the overlay at once.
    func clear()
}

/// Moves the characters. It compares where each agent should be with where it is drawn, and
/// closes every gap with a flight, so an interrupted flight is put right by the next comparison.
final class StageDirector {
    private unowned let facts: any StageFacts
    private unowned let scene: any StageScene

    /// Where the board draws each agent that is not in the air.
    private var places: [String: Rest] = [:]
    private var flyers: [Flyer] = []
    private var carries: [Carry] = []
    /// Cards to celebrate as soon as they lie in the merged lane, with the time to do so.
    private var cheers: [(ticketID: String, at: Double)] = []
    private var lastFrame = 0.0
    /// Frames go on until then, although nobody is flying.
    private var keepAwakeUntil = 0.0
    private var troupe: Troupe { didSet { if troupe.ids != oldValue.ids { scene.playersChanged(troupe.ids) } } }

    /// Nobody stays in the overlay for longer than this after a take-off or a pick-up, whatever happens.
    static let flightLimit = 6.0
    /// Slow frames move everything further, up to this. Longer pauses do not count.
    private static let longestFrame = 0.12
    private static let stalledAfter = 1.0
    /// When several take off at once, they go one after the other. It looks alive, and they do not all land in one frame.
    private static let stagger = 0.04
    private static let cheerDelay = 0.25
    /// Peaks stay this far below the top of the window, so that nobody is cut off by its edge.
    private static let headroom = 38.0
    /// How long somebody at play stays put between two jumps, for the wobble to be seen.
    private static let breather = 0.13
    private static let goodbye = 0.6

    init(facts: any StageFacts, scene: any StageScene, seed: UInt64) {
        self.facts = facts
        self.scene = scene
        troupe = Troupe(seed: seed)
    }

    // MARK: Events

    /// Puts everybody where they belong at once, without a flight.
    func settleAll() {
        for carry in carries { scene.setCarried(carry.ticketID, false) }
        carries.removeAll()
        flyers.removeAll()
        cheers.removeAll()
        troupe.removeAll()
        scene.clear()
        scene.wantsFrames = false
        forgetTheGone()
        for agent in facts.agents { settle(agent.id, at: desired(agent)) }
    }

    /// The old card is still on screen, which makes this the moment to take its picture.
    func willMove(_ ticket: Ticket, to lane: TicketStatus, by actor: Actor) {
        guard scene.canAnimate else { return }
        if case .agent(let id) = actor, let agent = facts.agents.first(where: { $0.id == id }),
           pickUp(ticket, to: lane, by: agent) { return }
        if let carry = carry(of: ticket.id) { letGo(carry) }
        if lane == .merged, scene.card(ticket.id, in: .merged) != nil { cheers.append((ticket.id, scene.now + Self.cheerDelay)) }
    }

    func didChange() {
        guard scene.canAnimate else { return settleAll() }
        forgetTheGone()
        for carry in carries where facts.ticket(carry.ticketID) == nil { letGo(carry) }
        var delay = 0.0
        for agent in facts.agents where reconcile(agent, delay: delay) { delay += Self.stagger }
        wake()
    }

    /// Frames can stop without any event, for example in a covered window. Called on a slow timer.
    func checkPulse() {
        if scene.wantsFrames, scene.now - lastFrame > Self.stalledAfter { settleAll() }
    }

    /// The board scrolled, changed its size or shows something else, so everybody on it looks where they are.
    func boardMoved() {
        guard scene.canAnimate else { return settleAll() }
        if !scene.mayPlay { stopPlaying() }
        keepAwakeUntil = scene.now + 0.5
        wake()
    }

    // MARK: Deciding

    private func desired(_ agent: Agent) -> Rest { agent.ticketID.map(Rest.seat) ?? .home }

    private func flyer(of agentID: String) -> Flyer? { flyers.first { $0.agent.id == agentID } }
    private func carry(of ticketID: String) -> Carry? { carries.first { $0.ticketID == ticketID } }

    /// Returns true when the agent took off.
    @discardableResult
    private func reconcile(_ agent: Agent, delay: Double = 0) -> Bool {
        let wanted = desired(agent)
        if wanted != .home { troupe.leave(agent.id) }
        if let flyer = flyer(of: agent.id) {
            switch flyer.heading {
            case .rest(let current) where current != wanted: moveOn(flyer)
            // Work comes before play.
            case .ledge where wanted != .home: moveOn(flyer)
            case .beside where !hasTimeForGoodbye(agent): moveOn(flyer)
            case .rest, .card, .ledge, .beside: break
            }
            return false
        }
        let place = places[agent.id] ?? .home
        guard place != wanted || places[agent.id] == nil else { return false }
        // Without anything to measure there is nothing to fly between.
        if place != wanted, let from = measure(agent, at: place), measure(agent, at: wanted) != nil {
            takeOff(agent, origin: place, from: from, heading: farewell(agent, from: place) ?? next(for: agent, from: from.center), delay: delay)
            return true
        }
        settle(agent.id, at: wanted)
        return false
    }

    private func settle(_ agentID: String, at place: Rest) {
        places[agentID] = place
        scene.publish(agentID, at: place)
    }

    private func takeOff(_ agent: Agent, origin: Rest, from perch: Perch, heading: Heading, delay: Double = 0, trick: Flyer.Trick = Flyer.Trick()) {
        let flyer = Flyer(agent: agent, origin: origin, from: perch, heading: heading, since: scene.now, delay: delay, trick: trick)
        flyers.append(flyer)
        scene.showJelly(flyer)
        scene.draw(flyer.pose, for: agent.id)
        places[agent.id] = nil
        scene.publish(agent.id, at: nil)
    }

    private func steer(_ flyer: Flyer, to heading: Heading, trick: Flyer.Trick = Flyer.Trick()) {
        flyer.since = scene.now
        flyer.aim(at: heading, trick: trick)
        scene.headingChanged(flyer)
    }

    /// Off to where it belongs now.
    private func moveOn(_ flyer: Flyer) { steer(flyer, to: next(for: flyer.agent, from: flyer.center)) }

    /// To its ticket if it has one. Otherwise out to play if there is room, or else home.
    private func next(for agent: Agent, from start: Vec) -> Heading {
        if let id = agent.ticketID { return .rest(.seat(id)) }
        guard scene.mayPlay, troupe.hasRoom, let ledge = freeLedge(for: agent.id, near: start) else { return .rest(.home) }
        troupe.join(agent, now: scene.now)
        return .ledge(ledge)
    }

    /// Nobody waits for a reviewer to carry a card, so it may turn up for its next one a little later.
    private func hasTimeForGoodbye(_ agent: Agent) -> Bool { agent.ticketID == nil || agent.role == .reviewer }

    /// When the next one is already on its way to the same card, the one who leaves scoots over and
    /// waits, so that they can bump into each other.
    private func farewell(_ agent: Agent, from place: Rest) -> Heading? {
        guard hasTimeForGoodbye(agent), case .seat(let id) = place, carry(of: id) == nil,
              facts.agents.contains(where: { $0.id != agent.id && $0.ticketID == id && places[$0.id] != place }),
              measure(agent, at: place)?.isHidden == false else { return nil }
        return .beside(id)
    }

    /// False when the card or its carrier is not on screen, so the card just changes place.
    private func pickUp(_ ticket: Ticket, to lane: TicketStatus, by agent: Agent) -> Bool {
        if let held = carry(of: ticket.id) {
            if held.agentID == agent.id {
                held.redirect(to: lane)
                return true
            }
            letGo(held)
        }
        for other in carries where other.agentID == agent.id { letGo(other) }
        troupe.leave(agent.id)

        let airborne = flyer(of: agent.id)
        let place = places[agent.id] ?? .home
        let from = airborne == nil ? measure(agent, at: place) : nil
        guard airborne != nil || from != nil, let sight = scene.liftCard(ticket) else { return false }

        carries.append(Carry(ticketID: ticket.id, agentID: agent.id, lane: lane, from: sight))
        scene.setCarried(ticket.id, true)
        if let airborne {
            steer(airborne, to: .card(ticket.id))
        } else if let from {
            takeOff(agent, origin: place, from: from, heading: .card(ticket.id))
        }

        // The real card is invisible while it is carried, so anybody else who sits on it hops off.
        for other in facts.agents where other.id != agent.id && places[other.id] == .seat(ticket.id) {
            guard let seat = measure(other, at: .seat(ticket.id)) else { continue }
            takeOff(other, origin: .seat(ticket.id), from: seat, heading: next(for: other, from: seat.center))
        }
        for other in flyers where other.heading == .beside(ticket.id) { moveOn(other) }
        return true
    }

    /// Ends a carry: the real card shows again and the carrier goes where it belongs.
    private func letGo(_ carry: Carry) {
        carries.removeAll { $0 === carry }
        scene.setCarried(carry.ticketID, false)
        scene.cardLanded(carry.ticketID)
        scene.hideCard(carry.ticketID)
        if let flyer = flyer(of: carry.agentID), flyer.heading == .card(carry.ticketID) {
            moveOn(flyer)
        }
    }

    private func land(_ flyer: Flyer, at place: Rest) {
        flyers.removeAll { $0 === flyer }
        settle(flyer.agent.id, at: place)
        scene.hideJelly(flyer.agent.id)
        // The factory may have changed its mind during the landing.
        reconcile(flyer.agent)
    }

    private func forgetTheGone() {
        for flyer in flyers where !facts.agents.contains(where: { $0.id == flyer.agent.id }) {
            flyers.removeAll { $0 === flyer }
            for carry in carries where carry.agentID == flyer.agent.id { letGo(carry) }
            scene.hideJelly(flyer.agent.id)
            scene.forget(flyer.agent.id)
            troupe.leave(flyer.agent.id)
        }
        for id in Array(places.keys) where !facts.agents.contains(where: { $0.id == id }) {
            places[id] = nil
            scene.forget(id)
        }
    }

    private func measure(_ agent: Agent, at place: Rest) -> Perch? {
        switch place {
        case .home: scene.home(of: agent)
        case .seat(let id): facts.ticket(id).flatMap { scene.seat(on: $0, for: agent) }
        }
    }

    // MARK: Playing

    /// Called a few times a second while the board is on screen. Starts games and the jumps that are due.
    func play() {
        guard scene.canAnimate, scene.mayPlay else { return stopPlaying() }
        let idle = facts.agents.filter { $0.ticketID == nil && $0.status == .idle }
        let free: [(agent: Agent, at: Vec)] = idle.compactMap { agent in
            if let flyer = flyer(of: agent.id) {
                guard flyer.hasSat(for: Self.breather), troupe[agent.id]?.moves.isEmpty == true else { return nil }
                return (agent, flyer.center)
            }
            guard places[agent.id] == .home, troupe[agent.id] == nil, troupe.isRested(agent.id, now: scene.now),
                  let home = scene.home(of: agent) else { return nil }
            return (agent, home.center)
        }
        if let tired = free.first(where: { (troupe[$0.agent.id]?.tiredAt ?? .infinity) < scene.now }), troupe.members.count > 2 {
            sendHome(tired.agent.id)
        } else if !free.isEmpty {
            _ = troupe.deal(free, on: scene.ledges(), taken: takenPlaces(), isCrowd: idle.count > 1, now: scene.now)
        }
        advance()
        wake()
    }

    /// The pointer came close. Whoever sits there jumps out of the way.
    func shoo(from point: Vec, reach: Double) {
        for flyer in flyers where flyer.hasSat(for: 0) && (flyer.center - point).length < reach {
            guard case .ledge = flyer.heading else { continue }
            relocate(flyer, awayFrom: point)
        }
        wake()
    }

    private func stopPlaying() {
        guard !troupe.members.isEmpty else { return }
        for id in troupe.ids { sendHome(id) }
        wake()
    }

    private func sendHome(_ id: String) {
        troupe.goHome(id, now: scene.now)
        if let flyer = flyer(of: id), case .ledge = flyer.heading { steer(flyer, to: .rest(.home)) }
    }

    /// Where the players sit and where their games will take them.
    private func takenPlaces(except id: String? = nil) -> [Vec] {
        var ledges: [Ledge] = []
        for flyer in flyers where flyer.agent.id != id {
            if case .ledge(let ledge) = flyer.heading { ledges.append(ledge) }
        }
        for (member, plan) in troupe.members where member != id { ledges += plan.moves.compactMap(\.ledge) }
        return ledges.compactMap { scene.perch(on: $0)?.center }
    }

    /// One of the nearest few free ledges.
    private func freeLedge(for id: String, near point: Vec, awayFrom danger: Vec? = nil) -> Ledge? {
        let ground = Playground(scene.ledges(), taken: takenPlaces(except: id))
        let safe = ground.places.filter { place in danger.map { ($0 - place.at).length > 130 } ?? true }
        let near = safe.sorted { ($0.at - point).length < ($1.at - point).length }.prefix(5)
        return troupe.pick(Array(near))?.ledge
    }

    /// Its ledge is gone or in use, so the game is off and it jumps to another one.
    private func relocate(_ flyer: Flyer, awayFrom danger: Vec? = nil) {
        troupe[flyer.agent.id]?.moves = []
        guard let ledge = freeLedge(for: flyer.agent.id, near: flyer.center, awayFrom: danger) else { return sendHome(flyer.agent.id) }
        steer(flyer, to: .ledge(ledge))
    }

    private func advance() {
        for id in troupe.ids.sorted() { advance(id) }
    }

    /// Does the next step of its game as soon as the last one is over.
    private func advance(_ id: String) {
        let now = scene.now
        guard let member = troupe[id], now >= member.restsUntil, let move = member.moves.first,
              let agent = facts.agents.first(where: { $0.id == id }) else { return }
        let flyer = flyer(of: id)
        if let flyer { guard flyer.hasSat(for: move == .bounce ? 0.03 : Self.breather) else { return } }

        switch move {
        case .rest(let time, let spirits):
            troupe[id]?.restsUntil = now + time
            if flyer != nil { scene.setSpirits(spirits, of: id) }
        case .hop(let ledge): jump(agent, flyer, to: ledge)
        case .hide(let ledge): jump(agent, flyer, to: ledge, trick: Flyer.Trick(hides: true))
        case .flip(let ledge):
            let isRight = (scene.perch(on: ledge)?.center.x ?? 0) > (flyer?.center.x ?? 0)
            jump(agent, flyer, to: ledge, trick: Flyer.Trick(turns: isRight ? 1 : -1))
        case .bounce: if let flyer { steer(flyer, to: flyer.heading) }
        case .duck(let isDown): flyer?.duck(isDown)
        case .bump(let friend):
            if let flyer, let other = self.flyer(of: friend), troupe[friend]?.moves.first == .bump(id) {
                guard other.hasSat(for: Self.breather) else { return }
                bump(flyer, other)
                troupe[friend]?.moves.removeFirst()
            } else if troupe[friend]?.moves.contains(.bump(id)) == true {
                return
            }
        }
        if troupe[id]?.moves.first == move { troupe[id]?.moves.removeFirst() }
    }

    private func jump(_ agent: Agent, _ flyer: Flyer?, to ledge: Ledge, trick: Flyer.Trick = Flyer.Trick()) {
        guard let perch = scene.perch(on: ledge), !isInUse(perch, by: agent.id) else {
            if let flyer { relocate(flyer) } else { troupe.leave(agent.id) }
            return
        }
        if let flyer {
            steer(flyer, to: .ledge(ledge), trick: trick)
        } else if let home = scene.home(of: agent) {
            takeOff(agent, origin: .home, from: home, heading: .ledge(ledge), trick: trick)
        }
    }

    /// Somebody sits there who is not about to jump on.
    private func isInUse(_ perch: Perch, by id: String) -> Bool {
        flyers.contains { other in
            guard other.agent.id != id, case .ledge(let ledge) = other.heading, let place = scene.perch(on: ledge)?.center,
                  troupe[other.agent.id]?.moves.first?.ledge == nil else { return false }
            return (place - perch.center).length < Playground.elbowRoom - 8
        }
    }

    private func bump(_ one: Flyer, _ other: Flyer) {
        guard (one.center - other.center).length < 110 else { return }
        let side = one.center.x < other.center.x ? 1.0 : -1.0
        one.bump(toward: side)
        other.bump(toward: -side)
        for flyer in [one, other] { scene.setSpirits(.giddy, of: flyer.agent.id) }
    }

    /// Says goodbye to whoever has just arrived, and then leaves.
    private func sayGoodbye(_ flyer: Flyer, on ticketID: String, now: Double) {
        guard flyer.hasSat(for: 0) else { return }
        if let time = flyer.leavesAt {
            if now >= time { moveOn(flyer) }
            return
        }
        let next = flyers.first { $0.heading == .rest(.seat(ticketID)) }
        if let next, next.phase == .land {
            bump(flyer, next)
            flyer.leavesAt = now + Self.goodbye
        } else if next == nil {
            moveOn(flyer)
        }
    }

    /// A landing is felt by everybody who sits close by.
    private func shake(around flyer: Flyer) {
        for other in flyers where other !== flyer && other.phase == .sit {
            let distance = (other.center - flyer.center).length
            if distance < 120 { other.jiggle(1 - distance / 160) }
        }
    }

    // MARK: Frames

    /// A big card needs every frame the screen can show. Jumps alone look just as good at 60 a second.
    var isCarrying: Bool { !carries.isEmpty }
    /// Somebody is between two lanes with a card.
    var isHauling: Bool { carries.contains { $0.phase == .haul } }

    private var isBusy: Bool {
        !carries.isEmpty || !cheers.isEmpty || scene.now < keepAwakeUntil || flyers.contains { flyer in
            // Whoever says goodbye may sit still for a moment, but leaves on one of the next frames
            if case .beside = flyer.heading { true } else { !flyer.isQuiet }
        }
    }

    private func wake() {
        guard isBusy, !scene.wantsFrames else { return }
        lastFrame = scene.now
        scene.wantsFrames = true
    }

    /// Stage time runs a little slower than the factory's, so that flights at 4x stay readable.
    private var tempo: Double {
        switch facts.settings.speed {
        case ..<1.5: 1
        case ..<3: 1.5
        default: 2.2
        }
    }

    func step(at now: Double) {
        let real = Ease.clamp(now - lastFrame, 0, Self.longestFrame)
        let dt = real * tempo
        lastFrame = now
        // One in a frame, since each is a picture to draw
        if let carry = carries.first(where: \.needsNewLook), let ticket = facts.ticket(carry.ticketID) {
            scene.renewCard(ticket, width: carry.pose.size.width)
            carry.isStale = false
        }

        // Read every rectangle first, then compute, then write, so that no frame forces a second layout.
        let ceiling = scene.bounds.minY + Self.headroom
        for carry in carries {
            carry.target = scene.card(carry.ticketID, in: carry.lane)
            if let flyer = flyer(of: carry.agentID), let ticket = facts.ticket(carry.ticketID) {
                carry.seatSize = scene.seat(on: ticket, for: flyer.agent)?.size ?? flyer.size
            }
        }
        for flyer in flyers {
            switch flyer.heading {
            case .rest(let place): flyer.target = measure(flyer.agent, at: place)
            case .beside(let id): flyer.target = measure(flyer.agent, at: .seat(id)).map(Self.beside)
            case .ledge(let ledge):
                flyer.target = scene.perch(on: ledge)
                if flyer.target == nil {
                    relocate(flyer)
                    if case .ledge(let other) = flyer.heading { flyer.target = scene.perch(on: other) } else { flyer.target = scene.home(of: flyer.agent) }
                }
            case .card: break
            }
        }
        startCheers(now)

        var finished: [Carry] = []
        for carry in carries {
            guard let target = carry.target, let flyer = flyer(of: carry.agentID), flyer.heading == .card(carry.ticketID),
                  now - flyer.since < Self.flightLimit else {
                finished.append(carry)
                continue
            }
            if carry.step(to: target, ceiling: ceiling + flyer.size, dt: dt) {
                finished.append(carry)
                if carry.lane == .merged, !target.isHidden { scene.confetti(over: target.rect) }
            }
            flyer.target = carry.perch(size: carry.seatSize)
            if flyer.phase == .ride { flyer.tilt = carry.pose.angle }
            if let perch = flyer.target, flyer.step(to: perch, ceiling: ceiling, dt: dt) { carry.startHaul() }
        }

        var landed: [(Flyer, Rest)] = []
        for flyer in flyers {
            switch flyer.heading {
            case .rest(let place):
                // The board cannot draw anybody on a card that is still in the air.
                var seatInAir: Carry?
                if case .seat(let id) = place { seatInAir = carry(of: id) }
                guard let target = flyer.target, now - flyer.since < Self.flightLimit else {
                    if let seatInAir { finished.append(seatInAir) }
                    landed.append((flyer, place))
                    continue
                }
                if flyer.step(to: target, ceiling: ceiling, dt: dt), !target.isHidden { scene.touchedDown(flyer) }
                if seatInAir == nil, flyer.hasSettled { landed.append((flyer, place)) }
            // Play has nothing to do with how fast the floor runs.
            case .ledge:
                guard let target = flyer.target else { landed.append((flyer, .home)); continue }
                if flyer.step(to: target, ceiling: ceiling, dt: real) {
                    scene.touchedDown(flyer)
                    shake(around: flyer)
                    if troupe[flyer.agent.id]?.moves.isEmpty == true { scene.setSpirits(.calm, of: flyer.agent.id) }
                }
            case .beside(let id):
                guard let target = flyer.target else { landed.append((flyer, .home)); continue }
                _ = flyer.step(to: target, ceiling: ceiling, dt: dt)
                sayGoodbye(flyer, on: id, now: now)
            case .card: break
            }
            if flyer.shedsDroplet(dt: dt) { scene.dropletFell(from: flyer) }
        }

        for carry in carries { scene.draw(carry.pose, for: carry.ticketID) }
        for flyer in flyers {
            scene.setCurtain(flyer.curtain, for: flyer.agent.id)
            scene.draw(flyer.pose, for: flyer.agent.id)
        }

        for carry in finished where carries.contains(where: { $0 === carry }) { letGo(carry) }
        for (flyer, place) in landed { land(flyer, at: place) }
        advance()
        if !isBusy { scene.wantsFrames = false }
    }

    /// The place next to a seat, for the one who makes room.
    private static func beside(_ seat: Perch) -> Perch {
        Perch(center: seat.center - Vec(seat.size * 0.72, 0), size: seat.size * 0.92, isHidden: seat.isHidden)
    }

    /// Confetti for cards that arrived without a carrier, once the board has let them slide into place.
    private func startCheers(_ now: Double) {
        guard !cheers.isEmpty else { return }
        cheers.removeAll { cheer in
            guard now >= cheer.at else { return false }
            if facts.ticket(cheer.ticketID)?.status == .merged, let sight = scene.card(cheer.ticketID, in: .merged), !sight.isHidden {
                scene.confetti(over: sight.rect)
            }
            return true
        }
    }
}
