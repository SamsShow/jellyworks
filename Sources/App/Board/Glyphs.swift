import SwiftUI

/// Pictures that are drawn once and then shared by every card. A Canvas per glyph would hold a
/// GPU surface each, and making one stops the main thread until the render server answers.
enum Pictures {
    static func draw(_ size: CGSize, pixelsPerPoint: CGFloat = 3, _ work: (CGContext) -> Void) -> NSImage {
        guard let context = CGContext(
            data: nil, width: Int(size.width * pixelsPerPoint), height: Int(size.height * pixelsPerPoint), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSImage() }
        context.scaleBy(x: pixelsPerPoint, y: pixelsPerPoint)
        work(context)
        return context.makeImage().map { NSImage(cgImage: $0, size: size) } ?? NSImage()
    }

    static let statuses = Dictionary(uniqueKeysWithValues: TicketStatus.allCases.map { ($0, status($0)) })
    static let priorities = Dictionary(uniqueKeysWithValues: Priority.allCases.map { ($0, priority($0)) })
    private static var portraits: [JellyLook: NSImage] = [:]

    static func portrait(_ look: JellyLook) -> NSImage {
        if let known = portraits[look] { return known }
        let image = jelly(JellyPose(look: look, size: 28), side: 32)
        portraits[look] = image
        return image
    }

    /// A still jelly in the middle of a transparent square.
    static func jelly(_ pose: JellyPose, side: CGFloat, pixelsPerPoint: CGFloat = 3) -> NSImage {
        let rig = JellyRig()
        rig.show(pose, seed: "", pixelsPerPoint: pixelsPerPoint)
        return draw(CGSize(width: side, height: side), pixelsPerPoint: pixelsPerPoint) { context in
            context.translateBy(x: (side - pose.size) / 2, y: (side - pose.size) / 2)
            rig.root.render(in: context)
        }
    }

    private static func status(_ status: TicketStatus) -> NSImage {
        draw(CGSize(width: 16, height: 16)) { context in
            let tone = NSColor(Theme.color(status)).cgColor
            func circle(_ radius: CGFloat) -> CGRect { CGRect(x: 8 - radius, y: 8 - radius, width: 2 * radius, height: 2 * radius) }
            context.setFillColor(tone)
            context.setStrokeColor(tone)
            context.setLineWidth(1.6)
            switch status {
            case .merged:
                context.fillEllipse(in: circle(7))
                context.setStrokeColor(NSColor(Theme.floor).cgColor)
                context.setLineWidth(1.8)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.addLines(between: [CGPoint(x: 5, y: 7.8), CGPoint(x: 7.2, y: 5.7), CGPoint(x: 11, y: 10)])
                context.strokePath()
            case .review:
                context.strokeEllipse(in: circle(6.2))
                context.fillEllipse(in: circle(3.2))
            case .working:
                context.strokeEllipse(in: circle(6.2))
                context.addArc(center: CGPoint(x: 8, y: 8), radius: 3.8, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
                context.fillPath()
            case .todo:
                context.strokeEllipse(in: circle(6.2))
            }
        }
    }

    private static func priority(_ priority: Priority) -> NSImage {
        draw(CGSize(width: 14, height: 14)) { context in
            func fill(_ box: CGRect, _ radius: CGFloat, _ color: Color) {
                context.setFillColor(NSColor(color).cgColor)
                context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
            if priority == .urgent {
                fill(CGRect(x: 0, y: 0, width: 14, height: 14), 3.5, Theme.color(.working))
                fill(CGRect(x: 6.1, y: 5.8, width: 1.8, height: 5.4), 0.9, Theme.floor)
                fill(CGRect(x: 5.9, y: 2.4, width: 2.2, height: 2.2), 1.1, Theme.floor)
                return
            }
            for bar in 0..<3 {
                let box = CGRect(x: 1 + CGFloat(bar) * 4.4, y: 1, width: 3, height: 4 + CGFloat(bar) * 3)
                fill(box, 1, bar <= priority.rawValue ? Theme.ink2 : Color(hex: 0x3A3746))
            }
        }
    }
}

/// Empty ring, half ring, ring with a dot, check. The shape alone tells them apart.
struct StatusGlyph: View {
    let status: TicketStatus
    var size: CGFloat = 14

    var body: some View {
        Image(nsImage: Pictures.statuses[status]!).resizable().frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Signal bars, or a filled square with an exclamation mark for urgent.
struct PriorityGlyph: View {
    let priority: Priority

    var body: some View {
        Image(nsImage: Pictures.priorities[priority]!)
            .frame(width: 14, height: 14)
            .help("\(priority.name) priority")
            .accessibilityLabel("\(priority.name) priority")
    }
}

struct LabelDot: View {
    let label: TicketLabel
    var body: some View { Circle().fill(Theme.color(label)).frame(width: 7, height: 7).accessibilityHidden(true) }
}

struct LabelPill: View {
    let label: TicketLabel

    var body: some View {
        HStack(spacing: 5) {
            LabelDot(label: label)
            Text(label.name).font(Theme.text(11)).foregroundStyle(Theme.ink2).fixedSize()
        }
        .padding(.horizontal, 7)
        .frame(height: 19)
        .overlay(Capsule(style: .circular).strokeBorder(Theme.raised))
    }
}

/// A still portrait for lists, where dozens of live jellies would be too heavy.
struct JellyFace: View {
    let look: JellyLook
    var size: CGFloat = 20

    var body: some View {
        Image(nsImage: Pictures.portrait(look)).resizable().interpolation(.high).frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Digits that roll when the number changes. The text itself only takes up the space.
struct RollingNumber: View {
    let value: Int
    let size: CGFloat
    let color: Color

    var body: some View {
        Text(value, format: .number.grouping(.never))
            .font(Theme.text(size))
            .monospacedDigit()
            .hidden()
            .overlay { DigitRoll(value: value, size: size, color: color) }
            .fixedSize()
            .accessibilityElement()
            .accessibilityLabel("\(value)")
    }
}

/// Green and red line counts. They tick often, so they change without animating.
struct DiffCount: View {
    let ticket: Ticket
    @Environment(\.accessibilityVoiceOverEnabled) private var isSpoken

    /// Fills the rest of its row and stands at the end of it.
    var body: some View {
        TickText(isTrailing: true, height: 14) {
            guard ticket.additions > 0 || ticket.deletions > 0 else { return [] }
            return [
                TextPiece(text: "+\(ticket.additions)", size: 11, style: .mono, color: Theme.good),
                TextPiece(text: " ", size: 6.5, style: .mono),
                TextPiece(text: "\u{2212}\(ticket.deletions)", size: 11, style: .mono, color: Theme.bad),
            ]
        }
        .accessibilityLabel(isSpoken ? "\(ticket.additions) lines added, \(ticket.deletions) removed" : "")
    }
}
