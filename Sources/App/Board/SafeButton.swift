import AppKit
import SwiftUI

/// A button for a yes that counts: letting an agent run something, or merging.
///
/// It only answers to a mouse click that was meant for it. No key presses it, so a Space or a Return meant for
/// something else does nothing here. And a click counts only once the button has been in its place, and about the
/// same thing, for a moment. A card that slides under the pointer does not take the click. VoiceOver can press it.
struct SafeButton: View {
    let name: String
    var symbol: String?
    var tone = SoftButton.Tone.normal
    var height: CGFloat = 28
    /// What a click says yes to. The button starts over when this changes.
    let subject: String
    let action: () -> Void

    @Environment(\.isInWindow) private var isInWindow
    @State private var isHovered = false
    @State private var isPressed = false
    @State private var isReady = false

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            Text(name)
        }
        .modifier(SoftFace(tone: tone, height: height, isHovered: isHovered, isPressed: isPressed))
        .opacity(isReady || !isInWindow ? 1 : 0.5)
        .animation(Theme.quick, value: isReady)
        .overlay {
            if isInWindow { ClickCatcher(subject: subject, isHovered: $isHovered, isPressed: $isPressed, isReady: $isReady, action: action) }
        }
        // A click here, also one that came too early, is not one on the card behind it
        .contentShape(Rectangle())
        .onTapGesture {}
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, action)
    }
}

private struct ClickCatcher: NSViewRepresentable {
    let subject: String
    @Binding var isHovered: Bool
    @Binding var isPressed: Bool
    @Binding var isReady: Bool
    let action: () -> Void

    final class Catcher: NSView {
        /// How long everything has to stand still. A card slides for a little less than half a second.
        private static let calm = 0.7
        private static let pace = 0.1

        var subject = "" { didSet { if subject != oldValue { startOver() } } }
        var action: () -> Void = {}
        var onHover: (Bool) -> Void = { _ in }
        var onPress: (Bool) -> Void = { _ in }
        var onReady: (Bool) -> Void = { _ in }

        private var timer: Timer?
        private var spot = CGRect.null
        private var since = ProcessInfo.processInfo.systemUptime
        private var isReady = false
        /// What the button was about when the mouse went down on it. nil for a click that came too early.
        private var pressed: String?

        private var now: Double { ProcessInfo.processInfo.systemUptime }

        override var mouseDownCanMoveWindow: Bool { false }
        /// The click that brings the window to the front does nothing else.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            timer?.invalidate()
            timer = nil
            guard window != nil else { return }
            startOver()
            // Runs only while such a button is on screen, which is rare. It sees every way of moving: a card
            // that makes room, a lane that scrolls, a panel that grows.
            let timer = Timer(timeInterval: Self.pace, target: self, selector: #selector(look), userInfo: nil, repeats: true)
            timer.tolerance = Self.pace / 4
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }

        private func startOver() {
            since = now
            pressed = nil
            setReady(false)
        }

        private func setReady(_ ready: Bool) {
            guard ready != isReady else { return }
            isReady = ready
            // Not while SwiftUI is updating this very view
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                onReady(isReady)
            }
        }

        @objc private func look() {
            let place = convert(bounds, to: nil)
            if place != spot {
                spot = place
                since = now
            }
            if now - since >= Self.calm { setReady(true) }
        }

        override func mouseDown(with event: NSEvent) {
            look()
            guard now - since >= Self.calm else { return }
            pressed = subject
            onPress(true)
        }

        override func mouseDragged(with event: NSEvent) { onPress(pressed != nil && isInside(event)) }

        override func mouseUp(with event: NSEvent) {
            let meant = pressed
            pressed = nil
            onPress(false)
            guard let meant, meant == subject, isInside(event) else { return }
            // The second click of a double click is not a yes to the next question
            startOver()
            action()
        }

        private func isInside(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }
    }

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        view.action = action
        view.onHover = { isHovered = $0 }
        view.onPress = { isPressed = $0 }
        view.onReady = { isReady = $0 }
        view.subject = subject
    }
}
