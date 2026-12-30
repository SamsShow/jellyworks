import CoreGraphics
import Foundation

/// How a flying character is drawn. Angles are in radians.
struct FlightPose: Equatable {
    var center: Vec
    var size: Double
    var lean = 0.0
    /// Height against the height at rest. The width gives way so that the volume stays the same.
    var squash = 1.0
    /// Length along `heading`, by the same rule.
    var stretch = 1.0
    var heading = 0.0
    var opacity = 1.0

    /// From points around the middle of a box of `base` points to the overlay.
    func transform(from base: Double) -> CGAffineTransform {
        // The feet stay where they are while the body is squashed.
        let sink = (1 - squash) * size * 0.43
        return CGAffineTransform(scaleX: size / base / squash, y: size / base * squash)
            .concatenating(CGAffineTransform(rotationAngle: -heading))
            .concatenating(CGAffineTransform(scaleX: stretch, y: 1 / stretch))
            .concatenating(CGAffineTransform(rotationAngle: heading + lean))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y + sink))
    }
}

/// How a carried card is drawn. It hangs from a grip point on its top edge.
struct CardPose: Equatable {
    /// How far along the top edge the grip is. Right of the middle keeps the title readable under the carrier.
    static let gripShare = 0.68

    var grip: Vec
    var size: CGSize
    var angle = 0.0
    /// Height above the board. Drives the scale and the shadow.
    var lift = 0.0
    /// 0 shows the card as it was, 1 as it is in its new lane.
    var renewed = 0.0
    var opacity = 1.0

    /// From points around the grip to the overlay.
    var transform: CGAffineTransform {
        let scale = 1 + lift * 0.0016
        return CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: grip.x, y: grip.y - lift))
    }
}
