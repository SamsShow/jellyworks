import AppKit

/// A small drawing vocabulary in the jelly's own units, y pointing down.
struct JellyPen {
    let context: CGContext
    /// Shadows and blurs in Core Graphics ignore the transform, so they need the scale.
    let pixelsPerUnit: CGFloat

    typealias Stop = (color: NSColor, alpha: CGFloat, at: CGFloat)

    func at(_ x: CGFloat, _ y: CGFloat, turn: CGFloat = 0, scale: CGFloat = 1, _ draw: () -> Void) {
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.rotate(by: turn * .pi / 180)
        context.scaleBy(x: scale, y: scale)
        draw()
        context.restoreGState()
    }

    func clipped(to path: CGPath, _ draw: () -> Void) {
        context.saveGState()
        context.addPath(path)
        context.clip()
        draw()
        context.restoreGState()
    }

    func fill(_ path: CGPath, _ color: NSColor, _ alpha: CGFloat = 1) {
        context.setFillColor(color.withAlphaComponent(alpha).cgColor)
        context.addPath(path)
        context.fillPath()
    }

    func fill(_ data: String, _ color: NSColor, _ alpha: CGFloat = 1) { fill(JellyPath.make(data), color, alpha) }

    func stroke(_ path: CGPath, _ color: NSColor, _ width: CGFloat, _ alpha: CGFloat = 1) {
        context.setStrokeColor(color.withAlphaComponent(alpha).cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path)
        context.strokePath()
    }

    func stroke(_ data: String, _ color: NSColor, _ width: CGFloat, _ alpha: CGFloat = 1) {
        stroke(JellyPath.make(data), color, width, alpha)
    }

    func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ color: NSColor, _ alpha: CGFloat = 1) {
        fill(CGPath(ellipseIn: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2), transform: nil), color, alpha)
    }

    func pill(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat,
              _ color: NSColor, _ alpha: CGFloat = 1) {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        fill(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil), color, alpha)
    }

    func linear(_ path: CGPath, from: CGPoint, to: CGPoint, _ stops: [Stop]) {
        clipped(to: path) {
            context.drawLinearGradient(gradient(stops), start: from, end: to,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    /// Soft light around a point. Fades to the last stop at the edge of the oval.
    func radial(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ stops: [Stop]) {
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.scaleBy(x: rx, y: ry)
        context.drawRadialGradient(gradient(stops), startCenter: .zero, startRadius: 0, endCenter: .zero,
                                   endRadius: 1, options: [])
        context.restoreGState()
    }

    /// Soft colour that creeps in from the outline of a shape.
    func innerEdge(_ path: CGPath, _ color: NSColor, _ alpha: CGFloat, blur: CGFloat, dx: CGFloat = 0, dy: CGFloat = 0) {
        clipped(to: path) {
            let frame = CGMutablePath()
            frame.addRect(path.boundingBox.insetBy(dx: -40, dy: -40))
            frame.addPath(path)
            context.setShadow(offset: CGSize(width: dx * pixelsPerUnit, height: -dy * pixelsPerUnit),
                              blur: blur * pixelsPerUnit, color: color.withAlphaComponent(alpha).cgColor)
            context.setFillColor(color.cgColor)
            context.addPath(frame)
            context.fillPath(using: .evenOdd)
        }
    }

    private func gradient(_ stops: [Stop]) -> CGGradient {
        CGGradient(colorsSpace: JellySprite.space, colors: stops.map { $0.color.withAlphaComponent($0.alpha).cgColor } as CFArray,
                   locations: stops.map(\.at))!
    }
}

/// One part of a jelly: what to draw, where it lies in the 100 by 100 box, and the point it turns around.
struct JellySprite {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    let frame: CGRect
    let pivot: CGPoint
    private let placement: CGAffineTransform
    private let draw: (JellyPen) -> Void

    /// `area` and `pivot` are in the drawing's own coordinates, before `placement`.
    init(_ area: CGRect, pivot: CGPoint, placement: CGAffineTransform = .identity, draw: @escaping (JellyPen) -> Void) {
        frame = area.applying(placement)
        self.pivot = pivot.applying(placement)
        self.placement = placement
        self.draw = draw
    }

    func paint(with pen: JellyPen) {
        pen.context.saveGState()
        pen.context.concatenate(placement)
        draw(pen)
        pen.context.restoreGState()
    }

    /// Draws into a bitmap whose edges fall on whole pixels. Returns the frame it covers, in units.
    func render(pixelsPerUnit scale: CGFloat) -> (image: CGImage, frame: CGRect) {
        let pixels = frame.applying(CGAffineTransform(scaleX: scale, y: scale)).insetBy(dx: -1, dy: -1).integral
        let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8,
                                bytesPerRow: 0, space: Self.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: -pixels.minX, y: pixels.maxY)
        context.scaleBy(x: scale, y: -scale)
        paint(with: JellyPen(context: context, pixelsPerUnit: scale))
        let covered = pixels.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        return (context.makeImage()!, covered)
    }
}

extension CGAffineTransform {
    /// Turn and scale around the origin, then move it to (x, y). Degrees, clockwise.
    static func place(_ x: CGFloat, _ y: CGFloat, turn: CGFloat = 0, scale: CGFloat = 1) -> CGAffineTransform {
        CGAffineTransform(translationX: x, y: y).rotated(by: turn * .pi / 180).scaledBy(x: scale, y: scale)
    }
}
