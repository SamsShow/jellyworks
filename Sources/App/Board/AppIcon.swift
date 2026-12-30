import AppKit

/// The icon is one of the crew, drawn by the app itself. Used by scripts/build-app.sh.
enum AppIcon {
    static func write(to file: URL) {
        let side: CGFloat = 1024
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { box in
            // The margin and corner that Mac icons share
            let plate = box.insetBy(dx: 100, dy: 100)
            let shape = NSBezierPath(roundedRect: plate, xRadius: 186, yRadius: 186)
            NSColor(hex: 0x1B1922).setFill()
            shape.fill()
            shape.addClip()
            // Three lanes behind the jelly
            for lane in 0..<3 {
                NSColor(hex: 0x292631).setFill()
                let x = plate.minX + 62 + CGFloat(lane) * 240
                NSBezierPath(roundedRect: CGRect(x: x, y: plate.minY + 62, width: 220, height: plate.height - 124), xRadius: 46, yRadius: 46).fill()
            }
            let jelly = Pictures.jelly(
                JellyPose(look: JellyLook(color: .mint, shape: .gumdrop, accessory: .sprout), size: 160), side: 200, pixelsPerPoint: 5)
            jelly.draw(in: CGRect(x: box.midX - 360, y: box.midY - 350, width: 720, height: 720))
            return true
        }
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }
}
