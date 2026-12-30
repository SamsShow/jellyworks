import Foundation

/// A damped spring, moved forward by hand. Velocity is in units per second.
struct Wobble: Equatable {
    struct Tuning {
        var stiffness: Double
        var damping: Double
    }

    var value: Double
    var velocity = 0.0

    /// Too small a movement to see, for something of the size of a jelly.
    func isStill(at target: Double, within tolerance: Double) -> Bool {
        abs(value - target) < tolerance && abs(velocity) < tolerance * 12
    }

    /// Long frames are cut into short steps so that stiff springs stay stable.
    mutating func step(to target: Double, _ tuning: Tuning, dt: Double) {
        guard dt > 0 else { return }
        let steps = (dt / 0.008).rounded(.up)
        let slice = dt / steps
        for _ in 0..<Int(steps) {
            velocity += (tuning.stiffness * (target - value) - tuning.damping * velocity) * slice
            value += velocity * slice
        }
    }
}
