import AppKit
import SwiftUI

/// Runs the real board in a window that never comes on screen, and writes down where every jelly is
/// drawn. It looks at the views themselves, so it also finds what the stage does not know about.
///
///     <out> --trace log.txt --seconds 40 --pace 4 --size 1440x900 --data folder --shots folder
///
/// `--pace` makes the agents quicker, not the flights. While it runs, a colleague on GitHub merges what is ready,
/// and somebody answers questions, so that every kind of flight comes up.
final class Trace {
    /// How often a jelly is drawn in each kind of place.
    private struct Sighting: Equatable {
        var home = 0, seat = 0, air = 0
        var total: Int { home + seat + air }
    }

    private static let frameTime = 1.0 / 60
    /// A landing jelly and its seat may overlap for a frame or two, which is what hides the swap.
    private static let longestHandover = 0.1
    /// Agents on their way to work or home. Those who play are meant to stay out.
    private static let longestFlight = StageDirector.flightLimit
    private static let mostShots = 12

    private let session: Session
    private let window: NSWindow
    private let host: NSView
    private let stage: StageView
    private let shots: URL?
    private let start = CACurrentMediaTime()
    private var lastErrand = CACurrentMediaTime()
    private var askedSince: [String: Double] = [:]

    private var lines: [String] = []
    private var problems: [String] = []
    private var last: [String: Place] = [:]
    private var airborneSince: [String: Double] = [:]
    private var doubledSince: [String: Double] = [:]
    private var seated: [String: [String]] = [:]
    private var samples = 0, landings = 0, carries = 0, handovers = 0, longest = 0.0
    private var shotCount = 0, lastShot = -10.0

    static func run(to file: URL, _ arguments: Arguments) {
        StageView.isRehearsing = true
        Snapshot.start()
        let lobby = Rehearsal.lobby(dataFolder: Rehearsal.folder(arguments), pace: arguments["pace"].flatMap(Double.init) ?? 1, mergesByItself: true)
        let session = Rehearsal.open(lobby)
        let (window, host) = Snapshot.window(showing: AnyView(MainView()), lobby, size: Snapshot.size(arguments["size"]))
        Snapshot.wait(for: 0.5)
        guard let stage = find(in: host) else { Snapshot.fail("The stage is missing") }
        let trace = Trace(session, window, host, stage, shots: arguments["shots"].map { URL(fileURLWithPath: $0, isDirectory: true) })
        trace.follow(for: arguments["seconds"].flatMap(Double.init) ?? 30)
        guard (try? trace.report().write(to: file, atomically: true, encoding: .utf8)) != nil else { Snapshot.fail("Could not write \(file.path)") }
        if !trace.problems.isEmpty { Snapshot.fail("\(trace.problems.count) problems, see \(file.path)") }
    }

    private init(_ session: Session, _ window: NSWindow, _ host: NSView, _ stage: StageView, shots: URL?) {
        (self.session, self.window, self.host, self.stage, self.shots) = (session, window, host, stage, shots)
        let passOn = session.factory.willMove
        session.factory.willMove = { [unowned self] ticket, lane, actor in
            passOn?(ticket, lane, actor)
            if case .agent(let id) = actor {
                carries += 1
                // The lead can go from one merge straight to the next, and every card starts a new flight
                if airborneSince[id] != nil { airborneSince[id] = CACurrentMediaTime() }
            }
            note("\(session.factory.name(of: actor)) moves \(ticket.key) from \(ticket.status.name) to \(lane.name)")
        }
    }

    private func follow(for seconds: Double) {
        let timer = Timer(timeInterval: Self.frameTime, target: self, selector: #selector(frame), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        Snapshot.wait(for: seconds)

        // Pausing sends whoever plays home, but agents at work finish their ticket. Closing the board ends that too,
        // so from here on nobody has a reason to move
        note("Paused and closed")
        session.factory.updateSettings { $0.running = false }
        Task { await session.factory.close() }
        Snapshot.wait(for: 4)
        timer.invalidate()
        for agent in session.factory.agents where Whereabouts.shared.agent(agent.id).place != home(of: agent) {
            complain("\(agent.name) is not where it belongs 4 s after the end")
        }
        if stage.needsFrames { complain("Frames go on although nobody moves") }
    }

    /// What the last turn left on screen comes first, then the next frame.
    @objc private func frame() {
        look()
        helpOut()
        if stage.needsFrames { stage.frame(at: CACurrentMediaTime()) }
        shoot()
    }

    /// Stands in for the user and for GitHub. Nothing else on this board would answer a question or merge.
    private func helpOut() {
        let now = CACurrentMediaTime(), factory = session.factory
        for ticket in factory.lane(.working) {
            guard let question = ticket.question else {
                askedSince[ticket.id] = nil
                continue
            }
            let since = askedSince[ticket.id] ?? now
            askedSince[ticket.id] = since
            guard now - since > 3 else { continue }
            note("\(ticket.key) gets an answer")
            if question.permission == nil { factory.answer(ticket.id, question.options.first ?? "Yes") } else { factory.answer(ticket.id, isAllowed: true) }
        }
        guard now - lastErrand > 5 else { return }
        lastErrand = now
        factory.checkGitHub()
    }

    private func home(of agent: Agent) -> Place { agent.ticketID.map(Place.seat) ?? .home }

    // MARK: Looking

    private func look() {
        samples += 1
        let now = CACurrentMediaTime()
        var seen: [String: Sighting] = [:]
        count(in: host, inAir: false, &seen)
        for agent in session.factory.agents {
            let place = Whereabouts.shared.agent(agent.id).place
            follow(agent, to: place, now)
            check(agent, at: place, seen[agent.id] ?? Sighting(), now)
        }
    }

    private func follow(_ agent: Agent, to place: Place, _ now: Double) {
        let isPlaying = Playtime.shared.players.contains(agent.id)
        if place != .air || isPlaying {
            if let since = airborneSince.removeValue(forKey: agent.id) { longest = max(longest, now - since) }
        } else if let since = airborneSince[agent.id] {
            if now - since > Self.longestFlight + 1 { complain("\(agent.name) has been in the air for too long") }
        } else {
            airborneSince[agent.id] = now
        }
        guard let before = last.updateValue(place, forKey: agent.id), before != place else { return }
        switch place {
        case .home: note("\(agent.name) is home")
        case .air: note("\(agent.name) takes off\(isPlaying ? " to play" : "")")
        case .seat(let id):
            landings += 1
            if let previous = seated[id]?.last, previous != agent.id { handovers += 1 }
            seated[id, default: []].append(agent.id)
            note("\(agent.name) sits on \(session.factory.ticket(id)?.key ?? "a deleted ticket")")
        }
    }

    private func check(_ agent: Agent, at place: Place, _ seen: Sighting, _ now: Double) {
        let expected = switch place {
        case .home: Sighting(home: 1)
        case .seat: Sighting(seat: 1)
        case .air: Sighting(air: 1)
        }
        if seen == expected { return doubledSince[agent.id] = nil }
        if case .seat(let id) = place, seen.total == 0, !isInReach(id) { return }
        let since = doubledSince[agent.id] ?? now
        doubledSince[agent.id] = since
        if seen.total == 0 || now - since > Self.longestHandover {
            complain("\(agent.name) should be \(place) but is drawn \(seen)")
        }
    }

    /// Cards far outside the visible part of a lane have no view, so nobody is drawn on them.
    private func isInReach(_ ticketID: String) -> Bool {
        guard let status = session.factory.ticket(ticketID)?.status else { return false }
        return session.drag.lanes[status]?.row(ticketID) != nil
    }

    private func count(in view: NSView, inAir: Bool, _ seen: inout [String: Sighting]) {
        // A jelly on its way to a card out of sight fades at the lane's edge, but it is still there
        let isInAir = inAir || view is FlyingJelly
        guard isInAir || !view.isHidden && view.alphaValue > 0.01 && (view.layer?.opacity ?? 1) > 0.01 else { return }
        if let jelly = view as? JellyLayerView {
            guard !jelly.ghost else { return }
            if isInAir {
                seen[jelly.seed, default: Sighting()].air += 1
            } else if jelly.size < Seat.side {
                seen[jelly.seed, default: Sighting()].home += 1
            } else {
                seen[jelly.seed, default: Sighting()].seat += 1
            }
            return
        }
        for child in view.subviews { count(in: child, inAir: isInAir, &seen) }
    }

    private static func find(in view: NSView) -> StageView? {
        if let stage = view as? StageView { return stage }
        for child in view.subviews { if let stage = find(in: child) { return stage } }
        return nil
    }

    // MARK: Writing down

    private var clock: String { String(format: "%6.2f", CACurrentMediaTime() - start) }
    private func note(_ text: String) { lines.append("\(clock)  \(text)") }

    private func complain(_ text: String) {
        problems.append("\(clock)  \(text)")
        note("PROBLEM \(text)")
    }

    /// Pictures of cards on their way and of busy skies, a second apart.
    private func shoot() {
        guard let shots, shotCount < Self.mostShots, CACurrentMediaTime() - lastShot > 1,
              stage.director.isHauling || airborneSince.count > 2, let picture = Snapshot.picture(of: window) else { return }
        lastShot = CACurrentMediaTime()
        shotCount += 1
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try? picture.write(to: shots.appending(path: "\(shotCount).png"))
        note("Picture \(shotCount)")
    }

    private func report() -> String {
        """
        \(samples) samples, \(problems.count) problems
        \(carries) cards moved by agents, \(landings) landings on cards, \(handovers) of them after another agent
        longest flight to work or home \(String(format: "%.2f", longest)) s

        \((lines + [""]).joined(separator: "\n"))
        """
    }
}
