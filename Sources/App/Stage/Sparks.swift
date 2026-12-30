import AppKit

/// Small things that fly off and fade. The render server moves them, so they cost no frames of ours.
enum Sparks {
    /// A droplet left behind in flight.
    static func droplet(behind center: Vec, velocity: Vec, size: Double, color: JellyColor, in parent: CALayer) {
        let start = center + Vec(.random(in: -0.2...0.2), .random(in: -0.1...0.25)) * size
        let drift = velocity * 0.22 + Vec(.random(in: -30...30), .random(in: -30...30))
        drop(from: start, velocity: drift, size: size, color: color, in: parent)
    }

    /// The ripple under a landing, with a small splash on either side.
    static func splash(at feet: Vec, size: Double, color: JellyColor, in parent: CALayer) {
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -size, y: -size * 0.3, width: size * 2, height: size * 0.6), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = JellyPalette.colors(for: color).glow.cgColor
        ring.lineWidth = 2.5
        ring.position = feet.point
        ring.opacity = 0
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.34
        grow.toValue = 0.9
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55
        fade.toValue = 0
        play([grow, fade], for: 0.4, timing: .easeOut, on: ring, in: parent)

        for side in [-1.0, 1.0] {
            let kick = Vec(side * .random(in: 70...140), -.random(in: 130...210))
            drop(from: feet + Vec(side * size * 0.3, 0), velocity: kick, size: size, color: color, in: parent)
        }
    }

    private static func drop(from start: Vec, velocity: Vec, size: Double, color: JellyColor, in parent: CALayer) {
        let gravity = Vec(0, 700)
        let life = Double.random(in: 0.34...0.54)
        let width = size * .random(in: 0.1...0.2)
        let layer = CALayer()
        layer.bounds.size = CGSize(width: width, height: width)
        layer.cornerRadius = width / 2
        layer.backgroundColor = JellyPalette.colors(for: color).base.cgColor
        layer.position = start.point
        layer.opacity = 0

        // A parabola is exactly one quadratic curve.
        let path = CGMutablePath()
        path.move(to: start.point)
        path.addQuadCurve(
            to: (start + velocity * life + gravity * (life * life / 2)).point, control: (start + velocity * (life / 2)).point)
        let fall = CAKeyframeAnimation(keyPath: "position")
        fall.path = path
        fall.calculationMode = .linear
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = 0.4
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.6, 1]
        play([fall, shrink, fade], for: life, timing: .linear, on: layer, in: parent)
    }

    /// Stars, dots and strips thrown up from the top half of a card.
    static func confetti(over rect: CGRect, scale: CGFloat, in parent: CALayer) {
        glow(over: rect, in: parent)
        let burst = 0.09
        let life = 2.4
        let emitter = CAEmitterLayer()
        emitter.frame = parent.bounds
        emitter.emitterPosition = CGPoint(x: rect.midX, y: rect.minY + 16)
        emitter.emitterSize = CGSize(width: rect.width * 0.6, height: 22)
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .surface
        emitter.seed = .random(in: 1...UInt32.max)
        emitter.beginTime = parent.convertTime(CACurrentMediaTime(), from: nil)
        emitter.emitterCells = JellyColor.allCases.enumerated().flatMap { index, color in
            [Piece.allCases[index % 3], Piece.allCases[(index + 1) % 3]].map { piece in
                let cell = CAEmitterCell()
                cell.contents = piece.image
                cell.contentsScale = Piece.drawnScale
                cell.color = JellyPalette.colors(for: color).glow.cgColor
                cell.birthRate = Float(8 / burst)
                cell.duration = burst
                cell.lifetime = Float(life)
                cell.emissionLongitude = -.pi / 2
                cell.emissionRange = .pi * 0.58
                // The merged lane begins close to the top of the window, so it goes wide rather than high
                cell.velocity = 270
                cell.velocityRange = 190
                cell.yAcceleration = 430
                cell.scale = 1.25
                cell.scaleRange = 0.55
                cell.scaleSpeed = -0.18
                cell.spinRange = 9
                return cell
            }
        }
        emitter.opacity = 0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.62, 1]
        play([fade], for: life, timing: .linear, on: emitter, in: parent)
    }

    /// The card itself lights up for a moment.
    private static func glow(over rect: CGRect, in parent: CALayer) {
        let light = CALayer()
        light.frame = rect
        light.cornerRadius = Theme.cardRadius
        light.cornerCurve = .continuous
        light.backgroundColor = NSColor(Theme.color(.merged)).cgColor
        light.opacity = 0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0.5, 0]
        fade.keyTimes = [0, 0.12, 1]
        play([fade], for: 1.3, timing: .linear, on: light, in: parent)
    }

    /// Runs the animations and then takes the layer away. The layer's own opacity has to be 0,
    /// so that nothing flashes up between the last frame and the removal.
    private static func play(
        _ animations: [CAAnimation], for duration: Double, timing: CAMediaTimingFunctionName, on layer: CALayer, in parent: CALayer
    ) {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: timing)
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        parent.addSublayer(layer)
        layer.add(group, forKey: "spark")
        CATransaction.commit()
    }

    /// White shapes. The emitter gives them their colour.
    private enum Piece: CaseIterable {
        case star, dot, strip

        static let drawnScale: CGFloat = 3

        var image: CGImage? { Self.images[self] }

        private static let images = Dictionary(uniqueKeysWithValues: allCases.compactMap { piece in
            piece.draw().map { (piece, $0) }
        })

        private var size: CGSize {
            switch self {
            case .star: CGSize(width: 14, height: 14)
            case .dot: CGSize(width: 5.5, height: 5.5)
            case .strip: CGSize(width: 10, height: 3.6)
            }
        }

        private var path: CGPath {
            let box = CGRect(origin: .zero, size: size)
            guard self == .star else {
                return CGPath(roundedRect: box, cornerWidth: size.height / 2, cornerHeight: size.height / 2, transform: nil)
            }
            let path = CGMutablePath()
            path.addLines(between: (0..<10).map { corner in
                let reach = corner % 2 == 0 ? box.midX : box.midX * 0.5
                let angle = Double(corner) / 10 * 2 * .pi + .pi / 2
                return CGPoint(x: box.midX + cos(angle) * reach, y: box.midY + sin(angle) * reach)
            })
            path.closeSubpath()
            return path
        }

        private func draw() -> CGImage? {
            let scale = Self.drawnScale
            guard let context = CGContext(
                data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.scaleBy(x: scale, y: scale)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(path)
            context.fillPath()
            return context.makeImage()
        }
    }
}
