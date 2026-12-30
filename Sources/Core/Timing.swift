import Foundation

typealias Cancel = () -> Void

/// Real time behind an interface, so tests can wind it by hand.
protocol WallClock: AnyObject {
    var now: Date { get }
    /// Seconds that only go forward, and stand still while the Mac sleeps.
    var uptime: TimeInterval { get }
    /// Runs `work` once after that many seconds. Returns a function that cancels it.
    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Cancel
}

final class SystemClock: WallClock {
    var now: Date { Date() }
    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func after(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Cancel {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(work) }
        timer.tolerance = min(0.1, seconds / 10)
        // Common modes, so the floor keeps moving during a drag or a scroll.
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }
}

/// Many timers in one. Due moments are rounded to tenths of a second, so work bunches up, and only
/// one real timer is ever pending.
final class Scheduler {
    private struct Task {
        let tick: Int
        let run: () -> Void
    }

    private static let ticksPerSecond = 10.0
    /// Swallows rounding errors, far below one tick.
    private static let slack = 1e-6

    private let clock: any WallClock
    private var tasks: [Int: Task] = [:]
    private var nextID = 0
    private var armed: (tick: Int, cancel: Cancel)?
    private var isFiring = false

    init(clock: any WallClock) { self.clock = clock }

    /// Runs `run` once after that many seconds. Returns a function that cancels it.
    func after(_ seconds: TimeInterval, _ run: @escaping () -> Void) -> Cancel {
        let id = nextID
        nextID += 1
        let due = ticksNow + seconds * Self.ticksPerSecond
        tasks[id] = Task(tick: Int((due - Self.slack).rounded(.up)), run: run)
        arm()
        return { [weak self] in
            guard let self, tasks.removeValue(forKey: id) != nil else { return }
            arm()
        }
    }

    func cancelAll() {
        tasks = [:]
        arm()
    }

    private var ticksNow: Double { clock.uptime * Self.ticksPerSecond }

    private func arm() {
        guard !isFiring else { return }
        guard let tick = tasks.values.map(\.tick).min() else { return disarm() }
        guard armed?.tick != tick else { return }
        disarm()
        let wait = max(0, (Double(tick) - ticksNow) / Self.ticksPerSecond)
        armed = (tick, clock.after(wait) { [weak self] in self?.fire() })
    }

    private func disarm() {
        armed?.cancel()
        armed = nil
    }

    private func fire() {
        armed = nil
        isFiring = true
        let now = Int(ticksNow + Self.slack)
        let due = tasks.filter { $0.value.tick <= now }.sorted { ($0.value.tick, $0.key) < ($1.value.tick, $1.key) }
        for (id, task) in due where tasks.removeValue(forKey: id) != nil { task.run() }
        isFiring = false
        arm()
    }
}
