import AppKit
import SwiftUI

// The few things that change with every tick of a run. They read the model by themselves and redraw
// only their own layer. Through SwiftUI, one new status line would lay out everything around it again.

/// Follows whatever `read` looks at, from the moment it is in a window.
class TickView: NSView {
    private var isStale = false
    private var round = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Reads the model and shows what it found.
    func read() {}

    /// Call after a change to what should be read. The reading itself waits for the layout pass, because
    /// SwiftUI also watches everything that is read while it updates a view.
    func restart() {
        isStale = true
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        round += 1
        if window != nil { restart() }
    }

    override func layout() {
        super.layout()
        guard isStale else { return }
        isStale = false
        follow()
    }

    private func follow() {
        round += 1
        let current = round
        withObservationTracking { read() } onChange: { [weak self] in
            // This comes just before the change, and once for all that changes in the same turn
            DispatchQueue.main.async {
                if let self, self.round == current { self.follow() }
            }
        }
    }
}

/// A tooltip that says how things are right now. As a SwiftUI help text it would lay out its view on every tick.
struct LiveTip: NSViewRepresentable {
    let read: () -> String

    final class Tip: TickView {
        var source: () -> String = { "" }
        override func read() { toolTip = source() }
    }

    func makeNSView(context: Context) -> Tip { Tip() }

    func updateNSView(_ view: Tip, context: Context) {
        view.source = read
        view.restart()
    }
}

struct TextPiece: Equatable {
    enum Style: Hashable { case text, digits, mono }

    let text: String
    var size: CGFloat = 12
    var style = Style.text
    var color = Theme.ink2
}

/// One line that takes all the width it can get and cuts off what does not fit.
struct TickText: View {
    var isTrailing = false
    /// As high as SwiftUI makes a line of the same size, so that both land on the same pixels: 15 for size 12, 14 for size 11.
    var height: CGFloat = 15
    let read: () -> [TextPiece]
    @Environment(\.isInWindow) private var isInWindow
    @Environment(\.accessibilityVoiceOverEnabled) private var isSpoken

    var body: some View {
        if isInWindow, !isSpoken {
            LayerText(isTrailing: isTrailing, height: height, read: read)
        } else {
            read().reduce(Text(verbatim: "")) { $0 + $1.plain }.lineLimit(1).frame(maxWidth: .infinity, alignment: isTrailing ? .trailing : .leading)
        }
    }
}

private extension TextPiece {
    var plain: Text {
        let font = switch style {
        case .text: Theme.text(size)
        case .digits: Theme.text(size).monospacedDigit()
        case .mono: Theme.mono(size)
        }
        return Text(verbatim: text).font(font).foregroundStyle(color)
    }
}

private struct LayerText: NSViewRepresentable {
    let isTrailing: Bool
    let height: CGFloat
    let read: () -> [TextPiece]

    final class Line: TickView {
        private struct Face: Hashable {
            let size: CGFloat
            let style: TextPiece.Style
        }

        private static var fonts: [Face: NSFont] = [:]

        private static func font(_ piece: TextPiece) -> NSFont {
            let face = Face(size: piece.size, style: piece.style)
            if let known = fonts[face] { return known }
            let plain = switch piece.style {
            case .text: NSFont.systemFont(ofSize: piece.size)
            case .digits: NSFont.monospacedDigitSystemFont(ofSize: piece.size, weight: .regular)
            case .mono: NSFont.monospacedSystemFont(ofSize: piece.size, weight: .regular)
            }
            let font = piece.style == .mono ? plain
                : plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: piece.size) } ?? plain
            fonts[face] = font
            return font
        }

        var source: () -> [TextPiece] = { [] }
        var isTrailing = false
        private var pieces: [TextPiece] = []
        private var line = NSAttributedString()

        override var isFlipped: Bool { true }

        override func read() {
            let next = source()
            guard next != pieces else { return }
            pieces = next
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = isTrailing ? .right : .left
            let text = NSMutableAttributedString()
            for piece in next {
                text.append(NSAttributedString(string: piece.text, attributes: [
                    .font: Self.font(piece), .foregroundColor: NSColor(piece.color), .paragraphStyle: paragraph,
                ]))
            }
            line = text
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            line.draw(with: bounds, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    func makeNSView(context: Context) -> Line { Line() }

    func updateNSView(_ view: Line, context: Context) {
        view.source = read
        view.isTrailing = isTrailing
        view.restart()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Line, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: height)
    }
}
