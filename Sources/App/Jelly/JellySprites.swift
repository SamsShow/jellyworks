import AppKit

/// Every part is drawn once per look and size, then shared by all jellies that need it.
final class JellySprites {
    static let shared = JellySprites()

    struct Drawing {
        let image: CGImage
        /// Covered area and turning point, in the 100 by 100 box with y pointing down.
        let frame: CGRect
        let pivot: CGPoint
    }

    private struct Key: Hashable {
        let part: JellyPart
        let look: JellyLook
        let isSmall: Bool
        let pixelsPerUnit: CGFloat
    }

    private static let byteLimit = 32 << 20
    private var drawings: [Key: Drawing] = [:]
    private(set) var bytes = 0

    func drawing(_ part: JellyPart, _ art: JellyArt, pixelsPerUnit: CGFloat) -> Drawing {
        var look = art.look
        if !part.shows(look.accessory) { look.accessory = .none }
        let key = Key(part: part, look: look, isSmall: art.isSmall, pixelsPerUnit: pixelsPerUnit)
        if let drawing = drawings[key] { return drawing }

        let sprite = art.sprite(part)
        let (image, frame) = sprite.render(pixelsPerUnit: pixelsPerUnit)
        let drawing = Drawing(image: part == .ghost ? image.fadedToGrey() : image, frame: frame, pivot: sprite.pivot)
        // Layers keep the images they show, so starting over only costs a few redraws.
        if bytes > Self.byteLimit {
            drawings.removeAll()
            bytes = 0
        }
        bytes += image.bytesPerRow * image.height
        drawings[key] = drawing
        return drawing
    }
}

private extension JellyPart {
    func shows(_ accessory: JellyAccessory) -> Bool {
        switch self {
        case .hat, .eyewear, .ghost: true
        case .body: accessory == .headband
        default: false
        }
    }
}

private extension CGImage {
    /// Most of the colour and some of the light taken out. The alpha stays.
    func fadedToGrey() -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: JellySprite.space, bitmapInfo: bitmapInfo.rawValue)!
        context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        let count = context.bytesPerRow * height
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: count)
        for i in stride(from: 0, to: count, by: 4) {
            let blue = Double(pixels[i]), green = Double(pixels[i + 1]), red = Double(pixels[i + 2])
            let grey = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            for (offset, channel) in [blue, green, red].enumerated() {
                pixels[i + offset] = UInt8((grey * 0.82 + channel * 0.18) * 0.6)
            }
        }
        return context.makeImage()!
    }
}
