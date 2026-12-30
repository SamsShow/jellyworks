import AppKit
import SwiftUI

/// The few things that need the real window: Space, Escape, and standing still while nobody is looking.
struct WindowWatch: NSViewRepresentable {
    let lobby: Lobby

    func makeNSView(context: Context) -> Watcher { Watcher(lobby: lobby) }
    func updateNSView(_ view: Watcher, context: Context) {}
    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }

    final class Watcher: NSView {
        private static let space: UInt16 = 49
        private static let escape: UInt16 = 53
        /// The arrows and Delete, which the Ticket menu also uses together with Command.
        private static let editing: Set<UInt16> = [51, 123, 124, 125, 126]
        private let lobby: Lobby
        private var monitor: Any?

        init(lobby: Lobby) {
            self.lobby = lobby
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            window.backgroundColor = NSColor(Theme.floor)
            NotificationCenter.default.addObserver(
                self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handles(event) ? nil : event
            }
            // A new window gives the search field the keyboard, which would swallow Space
            Task {
                window.makeFirstResponder(nil)
                // It may have opened behind something, and then no change would tell
                try? await Task.sleep(for: .seconds(1))
                visibilityChanged()
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func visibilityChanged() {
            lobby.isVisible = window?.occlusionState.contains(.visible) == true
        }

        func handles(_ event: NSEvent) -> Bool {
            guard let window, let target = event.window, target === window || target === window.attachedSheet else { return false }
            let editor = (target.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // Straight to the text, or the menu item with the same key would take it first
            if let editor, modifiers == .command && Self.editing.contains(event.keyCode) || modifiers.isEmpty && event.keyCode == Self.space {
                editor.keyDown(with: event)
                return true
            }
            if modifiers.contains(.command) { refreshMenus() }
            guard modifiers.isEmpty, target === window, window.attachedSheet == nil else { return false }
            switch event.keyCode {
            case Self.space: return space(event)
            case Self.escape: return escape(editor)
            default: return false
            }
        }

        /// SwiftUI brings a menu up to date when it opens, but not when only its shortcut is pressed.
        /// Without this, a shortcut acts on what was selected the last time the menu was open.
        private func refreshMenus() {
            for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
        }

        private func space(_ event: NSEvent) -> Bool {
            // With full keyboard access on, Space presses whatever has the focus
            guard let session = lobby.session else { return false }
            if NSApp.isFullKeyboardAccessEnabled, window?.firstResponder !== window, session.ui.focusedCardID == nil { return false }
            if !event.isARepeat { session.factory.updateSettings { $0.running.toggle() } }
            return true
        }

        /// Closes the topmost thing. A text field being edited handles Escape itself.
        private func escape(_ editor: NSTextView?) -> Bool {
            guard let session = lobby.session else { return false }
            let ui = session.ui
            if session.drag.held != nil {
                session.drag.cancel()
            } else if ui.isJumping {
                ui.isJumping = false
            } else if editor != nil {
                return false
            } else if ui.openTicketID != nil {
                ui.openTicketID = nil
            } else if !ui.query.isEmpty {
                ui.query = ""
            } else {
                return false
            }
            return true
        }
    }
}
