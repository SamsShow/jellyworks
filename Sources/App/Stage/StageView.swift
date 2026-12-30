import AppKit
import SwiftUI

extension Factory: StageFacts {}

/// The overlay's view. It measures the board for the director and draws what the director decides.
class StageView: NSView, StageScene {
    private let factory: Factory
    private let drag: CardDrag
    private(set) lazy var director = StageDirector(facts: factory, scene: self, seed: .random(in: .min ... .max))
    var floor = StageFloor() {
        didSet {
            guard floor != oldValue else { return }
            updateGames()
            director.boardMoved()
        }
    }

    // From back to front. The jellies come after these two.
    private let cardShelf = StageShelf()
    private let sparkShelf = StageShelf()
    private let spots = Spots.shared
    private var cards: [String: CardPicture] = [:]
    private var jellies: [String: FlyingJelly] = [:]
    /// Already drawn by the board again, but kept on top until that drawing has reached the screen.
    private var leaving: [(item: any Leaver, frames: Int)] = []
    private static let handoverFrames = 1

    private var link: CADisplayLink?
    private var pulse: Timer?
    /// Runs only while somebody could play.
    private var games: Timer?
    private var wasVisible = false
    /// Set by `Trace`, whose window nobody can see. It then also takes the place of the display link.
    static var isRehearsing = false

    init(factory: Factory, drag: CardDrag) {
        self.factory = factory
        self.drag = drag
        super.init(frame: .zero)
        wantsLayer = true
        for shelf in [cardShelf, sparkShelf] {
            shelf.frame = bounds
            shelf.autoresizingMask = [.width, .height]
            addSubview(shelf)
        }
    }

    required init?(coder: NSCoder) { fatalError("StageView is only made in code") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: Listening

    /// The factory has room for one listener. SwiftUI may make a new overlay before it closes the old one.
    private static weak var listener: StageView?

    func listen() {
        Self.listener = self
        factory.willMove = { [weak self] ticket, lane, actor in
            guard let self else { return }
            director.willMove(ticket, to: lane, by: actor)
            // Its picture is in the overlay now. Left in place, the old card would draw itself once more for nothing
            if drag.carried.contains(ticket.id) { drag.lanes[ticket.status]?.drop(ticket.id) }
        }
        factory.didChange = { [weak self] in self?.director.didChange() }
        director.settleAll()
    }

    func close() {
        stop()
        guard Self.listener === self else { return }
        factory.willMove = nil
        factory.didChange = nil
        director.settleAll()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        stop()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        self.link = link
        NotificationCenter.default.addObserver(
            self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(settle), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        visibilityChanged()
        director.settleAll()
    }

    private func stop() {
        link?.invalidate()
        link = nil
        pulse?.invalidate()
        games?.invalidate()
        games = nil
        wasVisible = false
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func settle() { director.settleAll() }

    /// Frames stop in a hidden window, so nobody may be in the air when it hides or when it comes back.
    @objc private func visibilityChanged() {
        let isVisible = isInSight
        guard isVisible != wasVisible else { return }
        wasVisible = isVisible
        director.settleAll()
        updateGames()
    }

    @objc private func scrolled(_ note: Notification) {
        guard (note.object as? NSClipView)?.superview is LaneScroll else { return }
        director.boardMoved()
    }

    override func setFrameSize(_ size: NSSize) {
        let isNew = size != frame.size
        super.setFrameSize(size)
        if isNew, window != nil { director.boardMoved() }
    }

    // MARK: Playing

    var mayPlay: Bool { floor.isOpen && canAnimate && drag.lanes[.todo]?.window === window }

    private func updateGames() {
        let isNeeded = floor.isOpen && wasVisible
        guard isNeeded != (games != nil) else { return }
        games?.invalidate()
        games = nil
        guard isNeeded else { return }
        let timer = Timer(timeInterval: 0.25, target: self, selector: #selector(play), userInfo: nil, repeats: true)
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        games = timer
    }

    @objc private func play() { director.play() }

    /// Works without taking part in hit testing, so clicks still go to the board.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        director.shoo(from: Vec(convert(event.locationInWindow, from: nil)), reach: Self.playSize * 0.8)
    }

    private var pointer: Vec? {
        guard let window, window.isKeyWindow else { return nil }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(point) ? Vec(point) : nil
    }

    // MARK: Frames

    private var isInSight: Bool { window != nil && (Self.isRehearsing || window?.occlusionState.contains(.visible) == true) }

    var canAnimate: Bool { isInSight && !Theme.reduceMotion && !bounds.isEmpty }

    var now: Double { CACurrentMediaTime() }

    var wantsFrames = false {
        didSet {
            guard wantsFrames != oldValue else { return }
            updateLink()
            pulse?.invalidate()
            guard wantsFrames else { return }
            let timer = Timer(timeInterval: 1, target: self, selector: #selector(checkPulse), userInfo: nil, repeats: true)
            timer.tolerance = 0.3
            RunLoop.main.add(timer, forMode: .common)
            pulse = timer
        }
    }

    private func updateLink() {
        guard let link, !Self.isRehearsing else { return }
        if needsFrames {
            let fastest = Float(window?.screen?.maximumFramesPerSecond ?? 60)
            let rate = director.isCarrying ? fastest : min(60, fastest)
            if link.preferredFrameRateRange.preferred != rate {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, rate), maximum: rate, preferred: rate)
            }
        }
        link.isPaused = !needsFrames
    }

    /// Also for a moment after the last landing, to take away what the board has taken over.
    var needsFrames: Bool { wantsFrames || !leaving.isEmpty }

    @objc private func checkPulse() { director.checkPulse() }

    @objc private func tick(_ link: CADisplayLink) { frame(at: link.targetTimestamp) }

    /// One frame of everything that moves.
    func frame(at time: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sweep()
        if wantsFrames { director.step(at: time) }
        CATransaction.commit()
        updateLink()
    }

    private func sweep() {
        guard !leaving.isEmpty else { return }
        for index in leaving.indices { leaving[index].frames -= 1 }
        leaving.removeAll { leaver in
            guard leaver.frames <= 0 else { return false }
            leaver.item.leave()
            return true
        }
    }

    // MARK: Measuring

    func home(of agent: Agent) -> Perch? {
        guard !bounds.isEmpty else { return nil }
        if let rect = spots.rect(.home(agent.id), in: self) {
            return Perch(center: Vec(rect.midX, rect.midY), size: Self.homeSize).clamped(to: bounds)
        }
        // The sidebar is folded away, so home is somewhere behind the left edge.
        let row = Double(factory.agents.firstIndex { $0 === agent } ?? 0)
        return Perch(center: Vec(-Self.homeSize, min(150 + row * 56, bounds.maxY)), size: Self.homeSize, isHidden: true)
    }

    func seat(on ticket: Ticket, for agent: Agent) -> Perch? {
        guard let lane = visibleLane(ticket.status) else { return nil }
        if let rect = spots.rect(.seat(ticket.id), in: self, where: lane.spans) {
            return Perch(center: Vec(rect.midX + fan(ticket, agent), rect.midY), size: Self.seatSize).clamped(to: lane)
        }
        let edge = farEdge(of: ticket.status, lane)
        return Perch(center: Vec(lane.midX, edge), size: Self.seatSize, isHidden: true)
    }

    func card(_ ticketID: String, in status: TicketStatus) -> CardSight? {
        guard let lane = visibleLane(status) else { return nil }
        if let rect = spots.rect(.card(ticketID), in: self, where: lane.spans) {
            return CardSight(rect: rect).clamped(to: lane)
        }
        let height = cards[ticketID]?.height ?? 90
        let rect = CGRect(x: lane.minX, y: farEdge(of: status, lane) - height / 2, width: lane.width, height: height)
        return CardSight(rect: rect, isHidden: true)
    }

    /// The sidebar draws its jellies a little smaller than the box around them.
    private static let homeSize = 40.0
    private static let seatSize = Double(Seat.side)

    /// Agents who share a seat are fanned out by the board. The one who came last sits in the seat itself.
    private func fan(_ ticket: Ticket, _ agent: Agent) -> Double {
        let seated = Whereabouts.shared.card(ticket.id).seated
        guard let index = seated.firstIndex(of: agent.id) else { return 0 }
        return Double(seated.count - 1 - index) * -24
    }

    /// The part of a lane inside the window. Flat, but never nil, for a lane that is scrolled out sideways.
    private func visibleLane(_ status: TicketStatus) -> CGRect? {
        guard let rect = spots.rect(.lane(status), in: self) else { return nil }
        let x = Ease.clamp(rect.minX, 0, bounds.maxX), y = Ease.clamp(rect.minY, 0, bounds.maxY)
        return CGRect(x: x, y: y, width: Ease.clamp(rect.maxX, 0, bounds.maxX) - x,
                      height: Ease.clamp(rect.maxY, 0, bounds.maxY) - y)
    }

    /// Where an unmeasured card most likely is. Merged cards arrive on top, the others wait below.
    private func farEdge(of status: TicketStatus, _ lane: CGRect) -> Double { status == .merged ? lane.minY : lane.maxY }

    // MARK: Ledges

    private static let playSize = 62.0

    func ledges() -> [Ledge: Vec] {
        var ledges = (0..<3).map(Ledge.bar)
        for status in TicketStatus.allCases {
            ledges += (0..<4).map { Ledge.rim(status, $0) }
            ledges += drag.lanes[status]?.shownIDs.map(Ledge.card) ?? []
        }
        let pointer = pointer
        return Dictionary(uniqueKeysWithValues: ledges.compactMap { ledge in
            guard let center = perch(on: ledge)?.center else { return nil }
            if let pointer {
                if (center - pointer).length < 80 { return nil }
                if case .card(let id) = ledge, cardRect(id)?.contains(pointer.point) == true { return nil }
            }
            return (ledge, center)
        })
    }

    func perch(on ledge: Ledge) -> Perch? {
        let size = Self.playSize
        guard let center = middle(of: ledge, size), center.x + size / 2 < bounds.maxX - (floor.isPanelOpen ? PanelHost.width : 0) else { return nil }
        return Perch(center: center, size: size)
    }

    private func middle(of ledge: Ledge, _ size: Double) -> Vec? {
        switch ledge {
        case .bar(let slot):
            let x: Double = TopBar.gap.minX + size * 0.6 + Double(slot) * 60
            let y: Double = TopBar.height - size * Perch.footing + 3
            return x + size * 0.6 < TopBar.gap.maxX ? Vec(x, y) : nil
        case .rim(let status, let slot):
            guard let lane = lane(status) else { return nil }
            // Between the lane's name and whatever is at the end of its header
            let x: Double = lane.minX + 146 + Double(slot) * 54
            return x < lane.maxX - (status == .todo ? 58 : 26) ? Vec(x, lane.minY - LaneView.headerHeight + 8) : nil
        case .card(let id):
            guard let status = factory.ticket(id)?.status, let lane = lane(status), let card = cardRect(id),
                  card.minY > lane.minY - 4, card.minY < lane.maxY - 40, drag.held?.id != id,
                  !Whereabouts.shared.card(id).isCarried else { return nil }
            guard let x = seatOnTop(of: card, in: status, below: drag.lanes[status]?.card(above: id), size) else { return nil }
            let y: Double = card.minY - size * Perch.footing + 2
            return Vec(x, y)
        }
    }

    /// Whoever stands on a card is in front of what is above it: the lane's header, or the end of another
    /// card. nil when there is nothing empty to be in front of.
    private func seatOnTop(of card: CGRect, in status: TicketStatus, below above: Ticket?, _ size: Double) -> Double? {
        guard let above else {
            let x: Double = max(card.minX + 146, card.midX)
            return x < card.maxX - (status == .todo ? 58 : 26) ? x : nil
        }
        // Left of the seat, of the numbers, or of the model's name
        let x: Double = card.maxX - (status.isActive ? Seat.side + Seat.margin + 24 : status == .merged ? 98 : 74)
        let isClear = status.isActive || CardFace.titleEnd(of: above, width: card.width) < x - size * 0.42 - card.minX
        return isClear && x > card.minX + 120 ? x : nil
    }

    /// nil unless the whole width of the lane is in the window.
    private func lane(_ status: TicketStatus) -> CGRect? {
        guard let lane = drag.lanes[status], lane.window != nil, lane.window === window else { return nil }
        let rect = lane.convert(lane.bounds, to: self)
        return rect.minX >= 0 && rect.maxX <= bounds.maxX ? rect : nil
    }

    private func cardRect(_ id: String) -> CGRect? {
        guard let status = factory.ticket(id)?.status, let row = drag.lanes[status]?.row(id), row.window === window else { return nil }
        return row.convert(row.bounds, to: self)
    }

    // MARK: Telling the board

    func publish(_ agentID: String, at place: Rest?) {
        let whereabouts = Whereabouts.shared
        switch place {
        case .home: whereabouts.move(agentID, to: .home)
        case .seat(let id): whereabouts.move(agentID, to: .seat(id))
        case nil: whereabouts.move(agentID, to: .air)
        }
    }

    func forget(_ agentID: String) { Whereabouts.shared.forget(agent: agentID) }

    func setCarried(_ ticketID: String, _ isCarried: Bool) {
        if isCarried { drag.carried.insert(ticketID) } else { drag.carried.remove(ticketID) }
        Whereabouts.shared.card(ticketID).isCarried = isCarried
    }

    func cardLanded(_ ticketID: String) { Whereabouts.shared.card(ticketID).landings += 1 }

    func playersChanged(_ agentIDs: Set<String>) { Playtime.shared.players = agentIDs }

    // MARK: Jellies

    func showJelly(_ flyer: Flyer) {
        let id = flyer.agent.id
        retire { ($0 as? FlyingJelly)?.agentID == id }
        jellies[id]?.leave()
        let jelly = FlyingJelly(agent: flyer.agent, size: Self.seatSize, pose: restingPose(of: flyer.agent, at: flyer.origin))
        jellies[id] = jelly
        addSubview(jelly)
        // Takes off with the face it had on the board, and changes it on the way.
        jelly.layoutSubtreeIfNeeded()
        jelly.mood = mood(of: flyer)
    }

    func headingChanged(_ flyer: Flyer) { jellies[flyer.agent.id]?.mood = mood(of: flyer) }

    func touchedDown(_ flyer: Flyer) {
        guard flyer.curtain == nil, let layer = sparkShelf.layer else { return }
        switch flyer.heading {
        case .rest(let place):
            // Swapped in the middle of the impact, where nobody sees it. From here on it is what the board will draw.
            jellies[flyer.agent.id]?.settle(into: restingPose(of: flyer.agent, at: place), size: flyer.size)
            if case .seat(let id) = place { dip(id) }
        case .ledge(.card(let id)): dip(id)
        case .ledge, .card, .beside: break
        }
        Sparks.splash(at: flyer.center + Vec(0, flyer.size * 0.46), size: flyer.size, color: flyer.agent.look.color, in: layer)
    }

    private func dip(_ ticketID: String) {
        guard let status = factory.ticket(ticketID)?.status else { return }
        drag.lanes[status]?.dip(ticketID)
    }

    func setSpirits(_ spirits: Spirits, of agentID: String) {
        jellies[agentID]?.mood = switch spirits {
        case .calm: .idle
        case .curious: .curious
        case .giddy: .happy
        case .cheering: .celebrate
        }
    }

    func setCurtain(_ edge: Double?, for agentID: String) { jellies[agentID]?.curtain = edge }

    func draw(_ pose: FlightPose, for agentID: String) { jellies[agentID]?.pose = pose }

    func hideJelly(_ agentID: String) {
        guard let jelly = jellies.removeValue(forKey: agentID) else { return }
        leaving.append((jelly, Self.handoverFrames))
    }

    private func restingPose(of agent: Agent, at place: Rest) -> (mood: JellyMood, prop: JellyProp) {
        if case .seat(let id) = place, let ticket = factory.ticket(id) { return ticket.pose(of: agent) }
        return (agent.status == .waiting ? .worried : .idle, .none)
    }

    private func mood(of flyer: Flyer) -> JellyMood {
        switch flyer.heading {
        case .card, .ledge, .beside: return .happy
        case .rest(.seat(let id)): return factory.ticket(id)?.stage == .waiting ? .worried : .happy
        case .rest(.home):
            guard case .seat(let id) = flyer.origin else { return .happy }
            guard let left = factory.ticket(id) else { return .idle }
            return left.stage == nil && left.status != .merged ? .idle : .happy
        }
    }

    // MARK: Cards

    func liftCard(_ ticket: Ticket) -> CardSight? {
        guard let lane = visibleLane(ticket.status), let rect = spots.rect(.card(ticket.id), in: self, where: lane.spans),
              let layer = cardShelf.layer,
              let image = drag.lanes[ticket.status]?.row(ticket.id).flatMap(picture) ?? picture(of: ticket, width: rect.width, height: rect.height)
        else { return nil }
        let id = ticket.id
        retire { ($0 as? CardPicture)?.ticketID == id }
        cards[id]?.leave()
        let card = CardPicture(ticketID: id, image: image, size: rect.size, scale: scale)
        cards[id] = card
        layer.addSublayer(card.root)
        return CardSight(rect: rect).clamped(to: lane)
    }

    func renewCard(_ ticket: Ticket, width: Double) {
        guard let card = cards[ticket.id], let image = picture(of: ticket, width: width, height: nil) else { return }
        card.renew(with: image)
    }

    func draw(_ pose: CardPose, for ticketID: String) { cards[ticketID]?.pose = pose }

    func hideCard(_ ticketID: String) {
        guard let card = cards.removeValue(forKey: ticketID) else { return }
        leaving.append((card, Self.handoverFrames))
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Copies the card that is on screen, without whoever sits on it. Much quicker than drawing one again,
    /// and a pick-up already has two lanes to lay out in the same frame.
    private func picture(of row: NSView) -> CGImage? {
        guard !row.isHidden, let layer = row.layer, let context = CGContext(
            data: nil, width: Int((row.bounds.width * scale).rounded()), height: Int((row.bounds.height * scale).rounded()), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // Up is down in the card's layer
        context.translateBy(x: 0, y: row.bounds.height * scale)
        context.scaleBy(x: scale, y: -scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let seated = Self.jellies(in: row)
        for jelly in seated { jelly.layer?.isHidden = true }
        layer.render(in: context)
        for jelly in seated { jelly.layer?.isHidden = false }
        CATransaction.commit()
        return context.makeImage()
    }

    private static func jellies(in view: NSView) -> [JellyLayerView] {
        view.subviews.flatMap { ($0 as? JellyLayerView).map { [$0] } ?? jellies(in: $0) }
    }

    private func picture(of ticket: Ticket, width: Double, height: CGFloat?) -> CGImage? {
        let face = CardFace(ticket: ticket)
            .frame(width: width, height: height)
            .environment(factory)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: face)
        renderer.scale = scale
        return renderer.cgImage
    }

    // MARK: Sparks

    func dropletFell(from flyer: Flyer) {
        guard let layer = sparkShelf.layer else { return }
        Sparks.droplet(behind: flyer.center, velocity: flyer.velocity, size: flyer.size, color: flyer.agent.look.color, in: layer)
    }

    func confetti(over rect: CGRect) {
        guard let layer = sparkShelf.layer else { return }
        Sparks.confetti(over: rect, scale: scale, in: layer)
    }

    func clear() {
        for jelly in jellies.values { jelly.leave() }
        for card in cards.values { card.leave() }
        for leaver in leaving { leaver.item.leave() }
        jellies.removeAll()
        cards.removeAll()
        leaving.removeAll()
        sparkShelf.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        updateLink()
    }

    private func retire(where matches: (any Leaver) -> Bool) {
        leaving.removeAll { leaver in
            guard matches(leaver.item) else { return false }
            leaver.item.leave()
            return true
        }
    }
}

/// Something in the overlay that can be taken out.
protocol Leaver: AnyObject {
    func leave()
}

/// A plain layer to put things on, in the overlay's coordinates.
private final class StageShelf: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("StageShelf is only made in code") }

    override var isFlipped: Bool { true }
}

private extension CGRect {
    /// A card on its way out can still be in its old lane, so it only counts where it is expected.
    func spans(_ rect: CGRect) -> Bool { width == 0 || (minX...maxX).contains(rect.midX) }
}
