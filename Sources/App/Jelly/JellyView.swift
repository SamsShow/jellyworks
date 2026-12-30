import AppKit
import SwiftUI

/// A jelly character. It sits in a square of `size`; hats and tools may reach a little outside it.
struct JellyView: View {
    let look: JellyLook
    var mood = JellyMood.idle
    var prop = JellyProp.none
    var size: CGFloat = 44
    /// A dim still shape, for a home whose owner is away.
    var ghost = false
    var watchesPointer = false
    /// Any string, such as the agent id. Keeps a row of jellies out of step.
    var seed = ""
    var onPoke: (() -> Void)?

    var body: some View {
        JellyHost(jelly: self)
            .frame(width: size, height: size)
            .accessibilityHidden(onPoke == nil)
    }
}

private struct JellyHost: NSViewRepresentable {
    let jelly: JellyView

    func makeNSView(context: Context) -> JellyLayerView { JellyLayerView() }

    func updateNSView(_ view: JellyLayerView, context: Context) {
        view.seed = jelly.seed
        view.look = jelly.look
        view.mood = jelly.mood
        view.prop = jelly.prop
        view.size = jelly.size
        view.ghost = jelly.ghost
        view.watchesPointer = jelly.watchesPointer
        view.onPoke = jelly.onPoke
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: JellyLayerView, context: Context) -> CGSize? {
        CGSize(width: jelly.size, height: jelly.size)
    }
}

/// The view under `JellyView`. The flight stage uses it directly.
final class JellyLayerView: NSView {
    var look = JellyLook(color: .mint, shape: .gumdrop, accessory: .none) { didSet { if look != oldValue { needsLayout = true } } }
    var mood = JellyMood.idle { didSet { if mood != oldValue { needsLayout = true } } }
    var prop = JellyProp.none { didSet { if prop != oldValue { needsLayout = true } } }
    var ghost = false { didSet { if ghost != oldValue { needsLayout = true } } }
    var size: CGFloat = 44 {
        didSet {
            guard size != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }
    /// Read when the jelly is first drawn.
    var seed = ""
    var watchesPointer = false { didSet { if watchesPointer != oldValue { watch() } } }
    var onPoke: (() -> Void)?

    private let rig = JellyRig()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        layerContentsRedrawPolicy = .never
        layer?.addSublayer(rig.root)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateMotion), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Not used from a nib") }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    override func layout() {
        super.layout()
        let pose = JellyPose(look: look, mood: mood, prop: prop, size: size, isGhost: ghost)
        rig.show(pose, seed: seed, pixelsPerPoint: window?.backingScaleFactor ?? 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rig.root.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    // MARK: Moving only while someone can see it

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateMotion), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            needsLayout = true
        }
        updateMotion()
        watch()
    }

    @objc private func updateMotion() {
        rig.isMoving = window?.occlusionState.contains(.visible) == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: Watching the pointer

    private func watch() {
        if watchesPointer, window != nil {
            JellyPointer.shared.add(self)
        } else {
            JellyPointer.shared.remove(self)
            rig.look(.zero)
        }
    }

    /// `pointer` is in window coordinates. nil means the pointer is gone.
    func look(at pointer: CGPoint?) {
        guard let pointer else { return rig.look(.zero) }
        let spot = convert(pointer, from: nil)
        let dx = spot.x - bounds.midX, dy = bounds.midY - spot.y
        let distance = hypot(dx, dy)
        guard distance > 1, distance <= JellyPointer.reach else { return rig.look(.zero) }
        // Looks straight ahead again near the edge of its reach, so the eyes never jump.
        let pull = min(1, distance / 50) * min(1, (JellyPointer.reach - distance) / 60)
        rig.look(CGPoint(x: dx / distance * pull, y: dy / distance * pull))
    }

    // MARK: Poking

    override func hitTest(_ point: NSPoint) -> NSView? { onPoke == nil ? nil : super.hitTest(point) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        rig.press()
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    override func mouseUp(with event: NSEvent) {
        poke(lands: bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    private func poke(lands: Bool) {
        rig.release(giggles: lands)
        if lands { onPoke?() }
    }

    override func isAccessibilityElement() -> Bool { onPoke != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Poke this jelly" }

    override func accessibilityPerformPress() -> Bool {
        guard onPoke != nil else { return false }
        rig.press()
        poke(lands: true)
        return true
    }
}
