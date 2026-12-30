import CoreGraphics
import Foundation

/// One leg of a flight: a cubic Hermite curve, given by its two ends and the velocity at each.
/// A jump is the special case where both velocities belong to the same parabola. A change of
/// course in mid-air is a new leg that starts with the velocity the old one had.
struct FlightPath {
    let from: Vec
    let startVelocity: Vec
    let endVelocity: Vec
    let duration: Double
    /// Extra height in the middle that comes and goes without any speed at the two ends.
    var swell = 0.0

    /// A jump from rest: even speed across, gravity up and down.
    static func jump(from: Vec, to: Vec, ceiling: Double) -> FlightPath {
        let distance = (to - from).length
        let duration = Ease.clamp(0.42 + distance * 0.00042, 0.46, 0.8)
        let slope = (to - from) / duration
        let lift = Vec(0, 4 * arcHeight(from: from, to: to, ceiling: ceiling) / duration)
        return FlightPath(from: from, startVelocity: slope - lift, endVelocity: slope + lift, duration: duration)
    }

    /// A new course from mid-air. It keeps the current velocity, so there is no kink.
    static func bend(from: Vec, velocity: Vec, to: Vec, ceiling: Double) -> FlightPath {
        let fresh = jump(from: from, to: to, ceiling: ceiling)
        return FlightPath(from: from, startVelocity: velocity, endVelocity: fresh.endVelocity, duration: fresh.duration)
    }

    /// With a card in hand: starts and stops gently, with a low swell on the way.
    static func haul(from: Vec, velocity: Vec, to: Vec, ceiling: Double) -> FlightPath {
        let distance = (to - from).length
        let wanted = Ease.clamp(20 + distance * 0.08, 0, 64)
        return FlightPath(
            from: from, startVelocity: velocity, endVelocity: .zero,
            duration: Ease.clamp(0.52 + distance * 0.00045, 0.58, 0.96),
            swell: min(wanted, arcHeight(from: from, to: to, ceiling: ceiling))
        )
    }

    /// How far above the straight line a jump peaks, low enough for the peak to stay under the ceiling.
    static func arcHeight(from: Vec, to: Vec, ceiling: Double) -> Double {
        let wanted = Ease.clamp(54 + (to - from).length * 0.27, 0, 230)
        let room = (from.y + to.y) / 2 - ceiling
        let drop = abs(to.y - from.y)
        guard room > drop / 2 else { return 0 }
        // A parabola of height h over a slope peaks h + drop^2 / 16h above its middle. Solved for h.
        return min(wanted, (room + (room * room - drop * drop / 4).squareRoot()) / 2)
    }

    /// The end is passed in because it is measured live and may move.
    func point(at elapsed: Double, to end: Vec) -> Vec {
        let t = Ease.clamp(elapsed / duration, 0, 1)
        let rest = 1 - t
        let arrived = Ease.smooth(t)
        var point = from * (1 - arrived) + end * arrived
        point += startVelocity * (t * rest * rest * duration)
        point -= endVelocity * (t * t * rest * duration)
        point.y -= swell * 16 * t * t * rest * rest
        return point
    }
}

/// Follows a destination that may jump when the board reflows. The jump is spread over the
/// next frames, and nothing of it is left when progress reaches 1.
struct Chase {
    private var last: Vec?
    private var slack = Vec.zero

    mutating func aim(at live: Vec, progress: Double, dt: Double) -> Vec {
        if let last { slack = (slack + last - live) * Ease.decay(dt, over: 0.09) }
        last = live
        return live + slack * (1 - progress)
    }
}
