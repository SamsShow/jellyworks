import AppKit

/// A picture of a card on its way to another lane. It fades into a picture of how the card looks there.
final class CardPicture: Leaver {
    let ticketID: String
    /// Sits at the grip point, without a size of its own.
    let root = CALayer()
    private let shadow = CALayer()
    private let face = CALayer()
    private var old: CALayer
    private var new: CALayer?
    private let scale: CGFloat
    private var size = CGSize.zero

    var height: Double { size.height }

    init(ticketID: String, image: CGImage, size: CGSize, scale: CGFloat) {
        self.ticketID = ticketID
        self.scale = scale
        old = Self.layer(showing: image, scale: scale)

        shadow.contents = Self.shadowImage
        shadow.contentsScale = Self.shadowScale
        shadow.contentsCenter = CGRect(x: 0.5, y: 0.5, width: 0, height: 0)
        shadow.opacity = 0
        shadow.anchorPoint = .zero

        face.backgroundColor = NSColor(Theme.card).cgColor
        face.cornerRadius = Theme.cardRadius
        face.cornerCurve = .continuous
        face.masksToBounds = true
        face.allowsEdgeAntialiasing = true
        face.anchorPoint = .zero
        face.addSublayer(old)

        root.addSublayer(shadow)
        root.addSublayer(face)
        resize(to: size)
    }

    private static func layer(showing image: CGImage, scale: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.contents = image
        layer.contentsScale = scale
        layer.anchorPoint = .zero
        layer.bounds.size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        return layer
    }

    func renew(with image: CGImage) {
        if let new {
            old.removeFromSuperlayer()
            old = new
            old.opacity = 1
        }
        let layer = Self.layer(showing: image, scale: scale)
        layer.opacity = 0
        face.addSublayer(layer)
        new = layer
    }

    var pose: CardPose? {
        didSet {
            guard let pose else { return }
            resize(to: pose.size)
            root.setAffineTransform(pose.transform)
            root.opacity = Float(pose.opacity)
            shadow.opacity = Float(Ease.clamp(pose.lift / 14, 0, 1))
            // Both pictures lie on a plate of the card's own colour, so only the writing dissolves.
            guard let new else { return }
            new.opacity = Float(pose.renewed)
            old.opacity = Float(1 - pose.renewed)
        }
    }

    private func resize(to size: CGSize) {
        guard size != self.size else { return }
        self.size = size
        let frame = CGRect(x: -size.width * CardPose.gripShare, y: 0, width: size.width, height: size.height)
        face.frame = frame
        shadow.frame = frame.insetBy(dx: -Self.shadowReach, dy: -Self.shadowReach)
    }

    func leave() { root.removeFromSuperlayer() }

    // MARK: Shadow

    /// How far the bitmap reaches beyond the card on every side.
    private static let shadowReach: CGFloat = 64
    private static let shadowScale: CGFloat = 1

    /// Drawn once and stretched from its middle, so that no layer has to blur anything while it moves.
    private static let shadowImage: CGImage? = {
        let core: CGFloat = 60
        let side = core + shadowReach * 2
        guard let context = CGContext(
            data: nil, width: Int(side * shadowScale), height: Int(side * shadowScale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: shadowScale, y: shadowScale)
        let rect = CGRect(x: shadowReach, y: shadowReach, width: core, height: core)
        let path = CGPath(roundedRect: rect, cornerWidth: Theme.cardRadius, cornerHeight: Theme.cardRadius, transform: nil)
        for (drop, blur, strength) in [(22.0, 40.0, 0.6), (6.0, 12.0, 0.45)] {
            context.setShadow(offset: CGSize(width: 0, height: -drop), blur: blur, color: CGColor(gray: 0, alpha: strength))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(path)
            context.fillPath()
        }
        return context.makeImage()
    }()
}
