import AppKit

/// One event monitor for every jelly that follows the pointer. It does nothing while the
/// pointer rests, and it is not installed at all while the app is in the background.
final class JellyPointer: NSObject {
    static let shared = JellyPointer()
    /// How far away, in points, a jelly notices the pointer.
    static let reach: CGFloat = 260

    private let watchers = NSHashTable<JellyLayerView>.weakObjects()
    private var monitor: Any?
    private var isUpdating = false

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(update), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(update), name: NSApplication.didResignActiveNotification, object: nil)
    }

    func add(_ view: JellyLayerView) {
        watchers.add(view)
        view.window?.acceptsMouseMovedEvents = true
        update()
    }

    func remove(_ view: JellyLayerView) {
        watchers.remove(view)
        update()
    }

    @objc private func update() {
        let isNeeded = NSApp.isActive && watchers.anyObject != nil
        if isNeeded, monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
                self?.pointerMoved()
                return event
            }
        } else if !isNeeded, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            watchers.allObjects.forEach { $0.look(at: nil) }
        }
    }

    /// Mice report far more often than eyes need to move, so one look covers a thirtieth of a second.
    private func pointerMoved() {
        guard !isUpdating else { return }
        isUpdating = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard let self else { return }
            isUpdating = false
            guard monitor != nil else { return }
            for view in watchers.allObjects {
                guard let window = view.window else { continue }
                view.look(at: window.mouseLocationOutsideOfEventStream)
            }
        }
    }
}
