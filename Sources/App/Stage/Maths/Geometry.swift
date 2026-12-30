import CoreGraphics
import Foundation

// Overlay coordinates: points, with y growing downwards. Times are in seconds.

typealias Vec = SIMD2<Double>

extension Vec {
    init(_ point: CGPoint) { self.init(point.x, point.y) }
    var length: Double { (x * x + y * y).squareRoot() }
    var point: CGPoint { CGPoint(x: x, y: y) }
}

enum Ease {
    static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double { min(max(value, low), max(low, high)) }
    static func lerp(_ from: Double, _ to: Double, _ t: Double) -> Double { from + (to - from) * t }
    static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
    /// The share of a gap that is left after `dt`, for easing that does not depend on the frame rate.
    static func decay(_ dt: Double, over time: Double) -> Double { exp(-dt / time) }
}

/// Where a character sits: the middle and the size of its box.
struct Perch: Equatable {
    var center: Vec
    var size: Double
    /// How far the feet are below the middle, in sizes.
    static let footing = 0.44
    /// Scrolled out of view, so `center` is only the nearest visible edge.
    var isHidden = false

    /// Pulled back into the area that shows it. It is hidden once its middle has left that area.
    func clamped(to area: CGRect) -> Perch {
        let inside = Vec(Ease.clamp(center.x, area.minX, area.maxX), Ease.clamp(center.y, area.minY, area.maxY))
        return Perch(center: inside, size: size, isHidden: isHidden || inside != center)
    }
}

struct CardSight: Equatable {
    var rect: CGRect
    var isHidden = false

    /// A card scrolled out of its lane counts as lying across the lane's nearest edge.
    func clamped(to area: CGRect) -> CardSight {
        let half = rect.height / 2
        let top = Ease.clamp(rect.minY, area.minY - half, area.maxY - half)
        guard top != rect.minY else { return self }
        return CardSight(rect: CGRect(x: rect.minX, y: top, width: rect.width, height: rect.height), isHidden: true)
    }
}
