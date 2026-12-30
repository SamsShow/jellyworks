import CoreGraphics
import Foundation

/// One card on its way to a new lane, held by one agent.
final class Carry {
    enum Phase { case wait, haul, drop }

    let ticketID: String
    let agentID: String
    private(set) var lane: TicketStatus
    /// The picture does not show the card's new look yet.
    var isStale = true
    /// Frames since the pick-up.
    private var age = 0
    /// Drawing the new look can wait a few frames, because the pick-up itself already fills one.
    var needsNewLook: Bool { isStale && (age >= Self.settlingFrames || phase != .wait) }
    /// `wait` until the carrier has hold of it, `haul` across, `drop` into place.
    private(set) var phase = Phase.wait
    private var clock = 0.0
    private var path: FlightPath?
    private var chase = Chase()
    /// Measured by the director at the start of every frame.
    var target: CardSight?
    var seatSize = 0.0

    /// The grip point as if the card lay flat on the board.
    private var grip: Vec
    private var velocity = Vec.zero
    private var width: Double
    private var height: Double
    private var lift = Wobble(value: 0)
    private var angle = Wobble(value: 0)
    /// 1 while held, down to 0 at the end of the drop. Scales the lift and the angle.
    private var hold = 1.0
    private var renewed = 0.0
    private var opacity: Double

    private static let settlingFrames = 9
    private static let renewTime = 0.24
    private static let dropTime = 0.14
    private static let holdTuning = Wobble.Tuning(stiffness: 180, damping: 18)
    private static let swayTuning = Wobble.Tuning(stiffness: 95, damping: 7.5)

    init(ticketID: String, agentID: String, lane: TicketStatus, from sight: CardSight) {
        self.ticketID = ticketID
        self.agentID = agentID
        self.lane = lane
        grip = Self.grip(of: sight.rect)
        width = sight.rect.width
        height = sight.rect.height
        opacity = sight.isHidden ? 0 : 1
    }

    private static func grip(of rect: CGRect) -> Vec { Vec(rect.minX + rect.width * CardPose.gripShare, rect.minY) }

    /// The card changed lane again while in hand.
    func redirect(to lane: TicketStatus) {
        self.lane = lane
        isStale = true
        age = 0
        renewed = 0
        if phase == .drop { phase = .haul }
        path = nil
        clock = 0
        chase = Chase()
    }

    func startHaul() {
        guard phase == .wait else { return }
        phase = .haul
        clock = 0
        // The carrier's landing sets it swinging.
        angle.velocity += 0.7
    }

    /// Moves the card forward. Returns true when it lies flat in its new place, where the real card takes over.
    func step(to target: CardSight, ceiling: Double, dt: Double) -> Bool {
        let end = Self.grip(of: target.rect)
        clock += dt
        age += 1

        switch phase {
        case .wait: break
        case .haul:
            let before = grip
            let leg = path ?? .haul(from: grip, velocity: velocity, to: end, ceiling: ceiling)
            path = leg
            let progress = Ease.clamp(clock / leg.duration, 0, 1)
            grip = leg.point(at: clock, to: chase.aim(at: end, progress: progress, dt: dt))
            if dt > 0 { velocity = (grip - before) / dt }

            // The size closes in on the new card step by step, because that one is measured live.
            let open = 1 - Ease.smooth(renewed)
            renewed = min(1, renewed + dt / Self.renewTime)
            let share = open > 0 ? (1 - Ease.smooth(renewed)) / open : 0
            width = Ease.lerp(target.rect.width, width, share)
            height = Ease.lerp(target.rect.height, height, share)

            if progress == 1 {
                phase = .drop
                clock = 0
            }
        case .drop:
            grip = end
            velocity = .zero
            width = target.rect.width
            height = target.rect.height
        }

        // Held right of its middle, the card hangs down on the left, and more so the faster it goes.
        let sway = phase == .haul ? Ease.clamp(-0.035 - velocity.x * 0.00011, -0.13, 0.13) : 0
        lift.step(to: phase == .wait ? 6 : 16, Self.holdTuning, dt: dt)
        angle.step(to: sway, Self.swayTuning, dt: dt)
        let dropped = phase == .drop ? Ease.clamp(clock / Self.dropTime, 0, 1) : 0
        hold = 1 - dropped * dropped
        opacity = Ease.lerp(phase == .drop && target.isHidden ? 0 : 1, opacity, Ease.decay(dt, over: 0.06))
        return dropped == 1
    }

    var pose: CardPose {
        CardPose(
            grip: grip, size: CGSize(width: width, height: height), angle: angle.value * hold, lift: lift.value * hold,
            renewed: Ease.smooth(renewed), opacity: opacity
        )
    }

    /// Where the carrier sits: on the top edge, turning with the card.
    func perch(size: Double) -> Perch {
        let pose = pose
        let reach = size * 0.42
        let up = Vec(sin(pose.angle), -cos(pose.angle))
        return Perch(center: pose.grip - Vec(0, pose.lift) + up * reach, size: size)
    }
}
