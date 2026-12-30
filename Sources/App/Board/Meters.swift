import AppKit
import SwiftUI

// Everything here that moves is a Core Animation layer, so a tick costs one layout-free
// property change and the motion itself runs in the render server.

// MARK: - Bar

private struct IsInWindowKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Set for everything in a window. A picture of a card, such as the stage takes, cannot
    /// draw layer-backed views, so there the same things are drawn still.
    var isInWindow: Bool {
        get { self[IsInWindowKey.self] }
        set { self[IsInWindowKey.self] = newValue }
    }
}

/// A thin bar whose fill grows by scaling. Empty without a value.
struct Meter: View {
    typealias Reading = (fraction: Double, color: Color)
    /// Draws a small mark, for example where auto-compact happens.
    var mark: Double?
    let read: () -> Reading?
    @Environment(\.isInWindow) private var isInWindow

    var body: some View {
        if isInWindow {
            LayerMeter(mark: mark, read: read)
        } else if let (fraction, color) = read() {
            Capsule().fill(Theme.raised).overlay {
                Rectangle().fill(color).scaleEffect(x: min(1, max(0, fraction)), anchor: .leading)
            }
            .clipShape(Capsule())
        }
    }
}

private struct LayerMeter: NSViewRepresentable {
    let mark: Double?
    let read: () -> Meter.Reading?

    final class Bar: TickView {
        private let track = CALayer()
        private let fill = CALayer()
        private let line = CALayer()
        private var fraction: Double?
        var source: () -> Meter.Reading? = { nil }
        var mark: Double?

        override init(frame: NSRect) {
            super.init(frame: frame)
            fill.anchorPoint = CGPoint(x: 0, y: 0.5)
            track.masksToBounds = true
            track.backgroundColor = NSColor(Theme.raised).cgColor
            line.backgroundColor = NSColor(Theme.ink3).cgColor
            layer?.addSublayer(track)
            track.addSublayer(fill)
            layer?.addSublayer(line)
        }

        required init?(coder: NSCoder) { nil }

        override func read() {
            let old = fraction, next = source()
            fraction = next.map { min(1, max(0, $0.fraction)) }
            // No implicit animations: the move below is explicit and colours should not trail behind it
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.isHidden = next == nil
            fill.backgroundColor = next.map { NSColor($0.color).cgColor }
            let from = fill.presentation()?.value(forKeyPath: "transform.scale.x") as? CGFloat
            fill.transform = CATransform3DMakeScale(CGFloat(fraction ?? 0), 1, 1)
            CATransaction.commit()
            guard let old, let fraction, old != fraction, window != nil, !Theme.reduceMotion else { return }
            let move = CABasicAnimation(keyPath: "transform.scale.x")
            move.fromValue = from ?? CGFloat(old)
            move.duration = 0.7
            move.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.3, 1)
            fill.add(move, forKey: "grow")
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.frame = bounds
            track.cornerRadius = bounds.height / 2
            fill.bounds = CGRect(origin: .zero, size: bounds.size)
            fill.position = CGPoint(x: 0, y: bounds.midY)
            line.isHidden = mark == nil
            if let mark { line.frame = CGRect(x: bounds.width * mark - 0.5, y: -2, width: 1, height: bounds.height + 4) }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Bar { Bar() }

    func updateNSView(_ view: Bar, context: Context) {
        view.source = read
        view.mark = mark
        view.restart()
    }
}

/// How full a conversation is. The colour warns, and the number next to it says the same in words.
func contextColor(_ fraction: Double) -> Color {
    fraction >= 0.9 ? Theme.bad : fraction >= 0.75 ? Theme.warn : Theme.ink3
}

// MARK: - Ring

/// A tiny ring for the sidebar. Keeps its place without a conversation, but shows nothing.
struct ContextRing: NSViewRepresentable {
    let read: () -> ContextUse?

    final class Ring: TickView {
        private static let side: CGFloat = 11
        private static let line: CGFloat = 2.5
        private let track = CAShapeLayer()
        private let fill = CAShapeLayer()
        var source: () -> ContextUse? = { nil }

        override init(frame: NSRect) {
            super.init(frame: frame)
            let box = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
            let circle = CGMutablePath()
            circle.addArc(center: CGPoint(x: box.midX, y: box.midY), radius: Self.side / 2, startAngle: .pi / 2, endAngle: -.pi * 1.5, clockwise: true)
            for ring in [track, fill] {
                ring.frame = box
                ring.path = circle
                ring.fillColor = nil
                ring.lineWidth = Self.line
                layer?.addSublayer(ring)
            }
            track.strokeColor = NSColor(Theme.raised).cgColor
            fill.lineCap = .round
        }

        required init?(coder: NSCoder) { nil }

        override func read() {
            let use = source()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.isHidden = use == nil
            fill.isHidden = use == nil
            if let use {
                fill.strokeEnd = use.fraction
                fill.strokeColor = NSColor(contextColor(use.fraction)).cgColor
            }
            CATransaction.commit()
            toolTip = use.map { "Context: \(Words.context($0))" }
        }

        // Read only when somebody asks, so it costs nothing per tick
        override func isAccessibilityElement() -> Bool { source() != nil }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityLabel() -> String? { source().map { "Context \(Words.percent($0.fraction)) full" } }
    }

    func makeNSView(context: Context) -> Ring { Ring() }

    func updateNSView(_ view: Ring, context: Context) {
        view.source = read
        view.restart()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Ring, context: Context) -> CGSize? { CGSize(width: 11, height: 11) }
}

// MARK: - Digits

/// One layer per digit. SwiftUI's own rolling text blurs and redraws every digit on every
/// frame, which cost more than the rest of the board together.
struct DigitRoll: NSViewRepresentable {
    let value: Int
    let size: CGFloat
    let color: Color

    final class Digits: NSView {
        private var value = 0
        private var digits: [CATextLayer] = []
        private var font = NSFont.systemFont(ofSize: 13)
        private var color = NSColor.white

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ next: Int, size: CGFloat, color: NSColor) {
            let plain = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
            font = plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
            self.color = color
            let old = Array(String(value)), new = Array(String(next))
            let isUp = next > value, isFirst = digits.isEmpty
            value = next
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            while digits.count > new.count { digits.removeLast().removeFromSuperlayer() }
            while digits.count < new.count {
                let digit = CATextLayer()
                digit.alignmentMode = .center
                layer?.addSublayer(digit)
                digits.append(digit)
            }
            for (index, digit) in digits.enumerated() {
                digit.string = NSAttributedString(string: String(new[index]), attributes: [.font: font, .foregroundColor: color])
                guard !isFirst, window != nil, !Theme.reduceMotion, old.count != new.count || old[index] != new[index] else { continue }
                let roll = CATransition()
                roll.type = .push
                roll.subtype = isUp ? .fromTop : .fromBottom
                roll.duration = 0.32
                roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                digit.add(roll, forKey: "roll")
            }
            CATransaction.commit()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard !digits.isEmpty else { return }
            let width = bounds.width / CGFloat(digits.count)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, digit) in digits.enumerated() {
                digit.contentsScale = window?.backingScaleFactor ?? 2
                digit.frame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Digits { Digits() }
    func updateNSView(_ view: Digits, context: Context) { view.show(value, size: size, color: NSColor(color)) }
}

// MARK: - Loops

/// A loop that lives in the render server. It stops with the factory and with Reduce Motion.
class LoopView: NSView {
    var isLooping = false { didSet { if oldValue != isLooping { restart() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(restart), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Layers drop their animations when they leave a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restart()
    }

    @objc private func restart() { run(isLooping && window != nil && !Theme.reduceMotion) }

    func run(_ on: Bool) {}
}

/// Nine dots rippling corner to corner: somebody is at work.
struct DotMatrix: NSViewRepresentable {
    let isMoving: Bool

    final class Dots: LoopView {
        private let dot = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            dot.frame = CGRect(x: 0, y: 0, width: 3, height: 3)
            dot.cornerRadius = 1
            dot.backgroundColor = NSColor(Theme.color(.working)).cgColor
            let row = CAReplicatorLayer()
            row.instanceCount = 3
            row.instanceTransform = CATransform3DMakeTranslation(5, 0, 0)
            row.instanceDelay = 0.16
            row.addSublayer(dot)
            let grid = CAReplicatorLayer()
            grid.instanceCount = 3
            grid.instanceTransform = CATransform3DMakeTranslation(0, 5, 0)
            grid.instanceDelay = 0.16
            grid.addSublayer(row)
            layer?.addSublayer(grid)
        }

        required init?(coder: NSCoder) { nil }

        override func run(_ on: Bool) {
            dot.removeAnimation(forKey: "ripple")
            guard on else { return }
            let ripple = CAKeyframeAnimation(keyPath: "opacity")
            ripple.values = [1, 0.22, 0.22, 1]
            ripple.keyTimes = [0, 0.35, 0.65, 1]
            ripple.duration = 1.5
            ripple.repeatCount = .infinity
            dot.add(ripple, forKey: "ripple")
        }
    }

    func makeNSView(context: Context) -> Dots { Dots() }
    func updateNSView(_ view: Dots, context: Context) { view.isLooping = isMoving }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Dots, context: Context) -> CGSize? { CGSize(width: 13, height: 13) }
}

/// A soft band that passes over a line of text while somebody works on it. It dims the text
/// with the colour behind it, so the text itself is never redrawn.
struct Sweep: NSViewRepresentable {
    let isMoving: Bool
    var background: Color = Theme.card

    final class Band: LoopView {
        private let band = CAGradientLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            layer?.masksToBounds = true
            band.startPoint = CGPoint(x: 0, y: 0.5)
            band.endPoint = CGPoint(x: 1, y: 0.5)
            band.isHidden = true
            layer?.addSublayer(band)
        }

        required init?(coder: NSCoder) { nil }

        func tint(_ color: NSColor) {
            band.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.6).cgColor, color.withAlphaComponent(0).cgColor]
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            band.frame = CGRect(x: -90, y: 0, width: 90, height: bounds.height)
            CATransaction.commit()
        }

        override func run(_ on: Bool) {
            band.isHidden = !on
            band.removeAnimation(forKey: "sweep")
            guard on else { return }
            let sweep = CABasicAnimation(keyPath: "transform.translation.x")
            sweep.fromValue = 0
            sweep.toValue = 330
            sweep.duration = 2.6
            sweep.repeatCount = .infinity
            band.add(sweep, forKey: "sweep")
        }
    }

    func makeNSView(context: Context) -> Band { Band() }

    func updateNSView(_ view: Band, context: Context) {
        view.tint(NSColor(background))
        view.isLooping = isMoving
    }
}
