import Foundation

/// A place where the board draws a character.
enum Rest: Hashable {
    case home
    case seat(String)
}

/// What somebody in the overlay is up to.
enum Heading: Equatable {
    /// On its way to a place where the board takes over.
    case rest(Rest)
    /// Busy with a card until it is dropped.
    case card(String)
    /// At play, on its way to a ledge or sitting on it.
    case ledge(Ledge)
    /// Made room on a card for the next one, and waits next to the seat to say goodbye.
    case beside(String)
}

/// One character in the overlay. It crouches, flies, and then lands at a place, rides on a card or
/// sits on a ledge. Times are stage time, which runs faster at 2x and 4x.
final class Flyer {
    enum Phase { case crouch, air, land, ride, sit }

    /// What is special about one jump.
    struct Trick: Equatable {
        /// Full turns on the way, clockwise.
        var turns = 0.0
        /// Drops down behind the ledge and then looks over it.
        var hides = false
    }

    let agent: Agent
    let origin: Rest
    private(set) var heading: Heading
    private(set) var phase = Phase.crouch
    /// Real time of the last take-off or pick-up, for the upper limit on every flight.
    var since: Double
    /// When somebody who waits beside a seat goes, once the goodbye has been said.
    var leavesAt: Double?
    /// Time in this phase. A negative start delays the take-off.
    private var clock: Double
    /// nil while a new course is needed.
    private var path: FlightPath?
    private var startsFromRest = true
    private var chase = Chase()
    private var trick: Trick
    /// Measured by the director at the start of every frame.
    var target: Perch?

    private(set) var center: Vec
    private(set) var velocity = Vec.zero
    private(set) var size: Double
    private var launchSize: Double
    private var squash = Wobble(value: 1)
    private var lean = Wobble(value: 0)
    /// The angle of the card it rides on.
    var tilt = 0.0
    private var spin = 0.0
    private var stretch = 1.0
    /// Goes up to 1 at the top of a jump, where it is closest to the viewer.
    private var swell = 0.0
    private var opacity: Double
    private var sinceDroplet = 0.0

    // Movement around the place it sits on
    private var seatedAt: Vec?
    private var slackX = Wobble(value: 0)
    private var slackY = Wobble(value: 0)
    private var shove = Wobble(value: 0)
    private var sink = Wobble(value: 0)
    /// How far it hangs below the ledge, in sizes.
    private var depth = Wobble(value: 0)
    private var wantedDepth = 0.0
    /// The height of the edge it is behind. Nothing of it shows below that.
    private(set) var curtain: Double?

    static let crouchTime = 0.12
    static let landTime = 0.42
    static let swellShare = 0.2
    private static let crouchDepth = 0.66
    private static let hidden = 0.96
    private static let peeking = 0.24
    private static let squashTuning = Wobble.Tuning(stiffness: 400, damping: 11.5)
    private static let leanTuning = Wobble.Tuning(stiffness: 170, damping: 9)
    private static let shoveTuning = Wobble.Tuning(stiffness: 260, damping: 13)
    private static let depthTuning = Wobble.Tuning(stiffness: 130, damping: 15)
    /// The same spring that slides cards to their new places, so whoever sits on one moves with it.
    private static let slackTuning = Wobble.Tuning(stiffness: 224, damping: 24)

    init(agent: Agent, origin: Rest, from perch: Perch, heading: Heading, since: Double, delay: Double = 0, trick: Trick = Trick()) {
        self.agent = agent
        self.origin = origin
        self.heading = heading
        self.since = since
        self.trick = trick
        clock = -delay
        center = perch.center
        size = perch.size
        launchSize = perch.size
        opacity = perch.isHidden ? 0 : 1
    }

    /// Points it at a new place. In mid-air it keeps its velocity, from a perch it jumps again.
    func aim(at heading: Heading, trick: Trick = Trick()) {
        self.heading = heading
        self.trick = trick
        leavesAt = nil
        switch phase {
        case .crouch: return
        case .air:
            // Half a turn done is a lean to straighten out from.
            lean.value += spin - (spin / (2 * .pi)).rounded() * 2 * .pi
            spin = 0
            startAir()
        case .land, .ride:
            startsFromRest = true
            lean.value += tilt
            tilt = 0
            squash.velocity -= 4
            startAir()
        case .sit:
            center = center + offset
            seatedAt = nil
            (slackX, slackY, shove, sink, depth) = (Wobble(value: 0), Wobble(value: 0), Wobble(value: 0), Wobble(value: 0), Wobble(value: 0))
            startsFromRest = true
            phase = .crouch
            clock = 0
        }
    }

    private func startAir() {
        phase = .air
        clock = 0
        path = nil
        chase = Chase()
        launchSize = size
    }

    // MARK: Sitting

    /// It has been on its ledge for at least this long.
    func hasSat(for time: Double) -> Bool { phase == .sit && clock >= time }

    /// It sits and nothing about it moves, so it needs no frames until the next jump.
    var isQuiet: Bool {
        phase == .sit && squash.isStill(at: 1, within: 0.004) && lean.isStill(at: 0, within: 0.004)
            && [slackX, slackY, shove, sink].allSatisfy { $0.isStill(at: 0, within: 0.25) }
            && depth.isStill(at: wantedDepth, within: 0.006) && opacity > 0.99 && swell < 0.01
    }

    /// Lunges at a friend on its left (-1) or right (1). Both do it at once, so they bounce off each other.
    func bump(toward side: Double) {
        shove.velocity += side * 290
        squash.velocity += 6
        lean.velocity += side * 5
    }

    /// Something heavy landed close by.
    func jiggle(_ strength: Double) { squash.velocity -= 3.4 * strength }

    /// Down behind the edge, or up again to look over it.
    func duck(_ isDown: Bool) { wantedDepth = isDown ? Self.hidden : Self.peeking }

    private var offset: Vec { Vec(shove.value, sink.value + depth.value * size) }

    // MARK: Frames

    /// Moves it forward. Returns true on the frame it touches down.
    func step(to target: Perch, ceiling: Double, dt: Double) -> Bool {
        let before = center
        var touched = false
        var progress = 0.0
        clock += dt

        switch phase {
        case .crouch:
            if clock >= Self.crouchTime {
                startAir()
                squash.velocity += 8
            }
        case .air:
            // Behind a ledge means that the place to reach is below it.
            let end = target.center + Vec(0, trick.hides ? Self.hidden * target.size : 0)
            let leg = path ?? (startsFromRest
                ? .jump(from: center, to: end, ceiling: ceiling)
                : .bend(from: center, velocity: velocity, to: end, ceiling: ceiling))
            path = leg
            startsFromRest = false
            progress = Ease.clamp(clock / leg.duration, 0, 1)
            center = leg.point(at: clock, to: chase.aim(at: end, progress: progress, dt: dt))
            size = Ease.lerp(launchSize, target.size, Ease.smooth(progress))
            spin = trick.turns * 2 * .pi * Ease.smooth(progress)
            touched = progress == 1
        case .land, .ride:
            center = target.center
            size = target.size
        case .sit:
            follow(target, dt: dt)
        }

        if dt > 0 { velocity = (center - before) / dt }
        if touched { touchDown(on: target) }
        drawCurtain(target, progress: progress)

        let isAirborne = phase == .air
        let speed = isAirborne ? velocity.length : 0
        let isCrouching = phase == .crouch && clock > 0
        squash.step(to: isCrouching ? Self.crouchDepth : 1, Self.squashTuning, dt: dt)
        lean.step(to: isAirborne ? Ease.clamp(velocity.x * 0.0003, -0.32, 0.32) : 0, Self.leanTuning, dt: dt)
        sink.step(to: 0, Dip.tuning, dt: dt)
        shove.step(to: 0, Self.shoveTuning, dt: dt)
        stretch = Ease.lerp(1 + min(speed * 0.0002, 0.26), stretch, Ease.decay(dt, over: 0.045))
        swell = Ease.lerp(isAirborne ? 4 * progress * (1 - progress) : 0, swell, Ease.decay(dt, over: 0.03))
        let isVisible = !(phase == .land && target.isHidden)
        opacity = Ease.lerp(isVisible ? 1 : 0, opacity, Ease.decay(dt, over: 0.055))
        return touched
    }

    private func touchDown(on target: Perch) {
        let speed = velocity.length
        clock = 0
        spin = 0
        squash.velocity -= 6 + min(speed / 1000, 1.4) * 4.5
        lean.velocity += Ease.clamp(velocity.x * 0.004, -3, 3)
        switch heading {
        case .card: phase = .ride
        case .rest: phase = .land
        case .ledge, .beside:
            phase = .sit
            center = target.center
            seatedAt = target.center
            depth.value = trick.hides ? Self.hidden : 0
            wantedDepth = trick.hides ? Self.peeking : 0
        }
        if standsOnCard { sink.velocity += Dip.push }
    }

    private var standsOnCard: Bool {
        switch heading {
        case .rest(.seat), .beside: true
        case .ledge(.card): !trick.hides
        case .rest(.home), .card, .ledge: false
        }
    }

    private func follow(_ target: Perch, dt: Double) {
        if let seatedAt {
            slackX.value += seatedAt.x - target.center.x
            slackY.value += seatedAt.y - target.center.y
        }
        seatedAt = target.center
        slackX.step(to: 0, Self.slackTuning, dt: dt)
        slackY.step(to: 0, Self.slackTuning, dt: dt)
        depth.step(to: wantedDepth, Self.depthTuning, dt: dt)
        center = target.center + Vec(slackX.value, slackY.value)
        size = target.size
    }

    /// Goes behind the edge on the way down, and comes out once its feet are above it.
    private func drawCurtain(_ target: Perch, progress: Double) {
        let feet = 0.46
        switch phase {
        case .air where trick.hides:
            if progress > 0.5 { curtain = target.center.y + target.size * Perch.footing }
        case .air:
            if let edge = curtain, center.y + size * feet < edge || progress > 0.4 { curtain = nil }
        case .sit: curtain = wantedDepth > 0 ? center.y + target.size * Perch.footing : nil
        case .crouch: break
        case .land, .ride: curtain = nil
        }
    }

    /// True once it looks exactly like the resting character that the board is about to draw.
    var hasSettled: Bool { phase == .land && clock >= Self.landTime }

    /// The time between droplets grows on the way, so the trail is densest at the start.
    func shedsDroplet(dt: Double) -> Bool {
        guard phase == .air else { return false }
        sinceDroplet += dt
        guard sinceDroplet >= 0.045 + clock * 0.18 else { return false }
        sinceDroplet = 0
        return velocity.length > 300
    }

    var pose: FlightPose {
        // Whatever wobble is left after a landing fades out, so the hand-over to the board is exact.
        let unrest = phase == .land ? 1 - Ease.smooth(Ease.clamp((clock - 0.14) / (Self.landTime - 0.14), 0, 1)) : 1
        return FlightPose(
            center: center + offset * unrest, size: size * (1 + Self.swellShare * swell * unrest), lean: lean.value * unrest + tilt + spin,
            squash: 1 + (Ease.clamp(squash.value, 0.56, 1.36) - 1) * unrest,
            stretch: 1 + (stretch - 1) * unrest,
            heading: atan2(velocity.y, velocity.x), opacity: opacity
        )
    }
}

/// How a card gives way when somebody lands on it. The card and the jelly use the same spring, so they stay together.
enum Dip {
    static let tuning = Wobble.Tuning(stiffness: 380, damping: 15)
    /// Speed at the moment of landing, in points per second.
    static let push = 190.0
    static let duration = 0.6

    /// The card's way down and back, evenly spaced over `duration`.
    static func curve(strength: Double, points: Int = 37) -> [Double] {
        var spring = Wobble(value: 0, velocity: push * strength)
        return (0..<points).map { index in
            if index > 0 { spring.step(to: 0, tuning, dt: duration / Double(points - 1)) }
            // The last stretch fades, so the end is exactly flat.
            return spring.value * (1 - Ease.smooth(Ease.clamp(Double(index) / Double(points - 1) * 3 - 2, 0, 1)))
        }
    }
}
