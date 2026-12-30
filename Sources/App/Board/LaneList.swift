import AppKit
import SwiftUI

/// The cards of one lane.
///
/// Not a lazy stack, because SwiftUI lays the whole lane out again on every frame while cards make
/// room, about 12 ms each. Here every card gets its final place at once, which is also what
/// the stage measures, and the slide towards it is a spring in the render server.
struct LaneList<Card: View, Footer: View>: NSViewRepresentable {
    let status: TicketStatus
    let cards: [Ticket]
    /// Only here so that a new title or question, which can change a card's height, updates the lane.
    let words: [String?]
    let held: Ticket?
    /// The place among the other cards that is kept open, and how tall it is.
    let gap: Int?
    let gapHeight: CGFloat
    /// A card to bring into view.
    let reveal: String?
    let drag: CardDrag
    @ViewBuilder let card: (Ticket) -> Card
    @ViewBuilder let footer: Footer?

    func makeNSView(context: Context) -> LaneScroll {
        let scroll = LaneScroll(status: status)
        drag.lanes[status] = scroll
        return scroll
    }

    func updateNSView(_ scroll: LaneScroll, context: Context) {
        scroll.makeCard = { NSHostingView(rootView: AnyView(card($0))) }
        scroll.cardLeft = { [drag] in drag.loseFocus($0) }
        scroll.isCarried = { [drag] in drag.carried.contains($0) }
        scroll.show(footer: footer.map { AnyView($0) })
        scroll.show(cards, held: held, gap: gap.map { ($0, gapHeight) }, animated: !context.transaction.disablesAnimations)
        if let reveal { scroll.reveal(reveal) }
    }

    /// Takes whatever there is. Without this, SwiftUI asks the constraint engine every time.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LaneScroll, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ scroll: LaneScroll, coordinator: ()) { scroll.close() }
}

final class LaneScroll: NSScrollView {
    static let spacing: CGFloat = 6
    static let top: CGFloat = 2
    private static let bottom: CGFloat = 34
    private static let footerHeight: CGFloat = 40
    /// Cards this far outside the visible part exist already, so they can slide in.
    private static let reach: CGFloat = 240

    let status: TicketStatus
    var makeCard: (Ticket) -> NSView = { _ in NSView() }
    /// A card's view was taken out, so it cannot have the keyboard any more.
    var cardLeft: (String) -> Void = { _ in }
    /// The stage draws this card for now.
    var isCarried: (String) -> Bool = { _ in false }
    /// When to make the view of a card that is on its way here. Not at once, because the pick-up already fills that frame.
    private var arrivals: [String: Double] = [:]
    private static let arrivalDelay = 0.06

    private final class Sheet: NSView { override var isFlipped: Bool { true } }
    private let sheet = Sheet()
    private let hole = CAShapeLayer()
    private var footer: NSHostingView<AnyView>?

    private var cards: [Ticket] = []
    private var held: Ticket?
    private var gap: (index: Int, height: CGFloat)?
    private var tops: [String: CGFloat] = [:]
    private var rows: [String: NSView] = [:]
    private var laidOutWidth: CGFloat = 0

    init(status: TicketStatus) {
        self.status = status
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        sheet.wantsLayer = true
        documentView = sheet
        hole.fillColor = NSColor(Theme.floor).withAlphaComponent(0.6).cgColor
        hole.strokeColor = NSColor(Theme.ink3).withAlphaComponent(0.6).cgColor
        hole.lineDashPattern = [5, 4]
        hole.isHidden = true
        sheet.layer?.addSublayer(hole)
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func close() {
        NotificationCenter.default.removeObserver(self)
        rows.keys.forEach(cardLeft)
    }

    @objc private func scrolled() { fill(animated: false) }

    override func layout() {
        super.layout()
        guard contentSize.width != laidOutWidth || sheet.frame.height < contentSize.height else { return }
        arrange(animated: false)
    }

    // MARK: What the drag needs to know

    /// The visible part, from the window's top left corner.
    var place: CGRect {
        guard let content = window?.contentView else { return .zero }
        let box = convert(bounds, to: nil)
        return CGRect(x: box.minX, y: content.bounds.height - box.maxY, width: box.width, height: box.height)
    }

    var offset: CGFloat {
        get { contentView.bounds.minY }
        set {
            contentView.scroll(to: CGPoint(x: 0, y: newValue))
            reflectScrolledClipView(contentView)
        }
    }

    var limit: CGFloat { max(0, sheet.frame.height - contentSize.height) }

    func height(of ticket: Ticket) -> CGFloat { CardFace.height(of: ticket, width: contentSize.width) }

    // MARK: Showing

    func show(_ cards: [Ticket], held: Ticket?, gap: (Int, CGFloat)?, animated: Bool) {
        self.cards = cards
        self.held = held
        self.gap = gap
        arrange(animated: animated && !Theme.reduceMotion)
    }

    /// Call before showing the cards, which also places it.
    func show(footer content: AnyView?) {
        guard let content else {
            footer?.removeFromSuperview()
            footer = nil
            return
        }
        if let footer { footer.rootView = content } else {
            let view = NSHostingView(rootView: content)
            view.sizingOptions = []
            sheet.addSubview(view)
            footer = view
        }
    }

    func reveal(_ id: String) {
        guard let top = tops[id], let card = cards.first(where: { $0.id == id }) else { return }
        let box = CGRect(x: 0, y: top - 8, width: 1, height: height(of: card) + 8 + Self.bottom)
        sheet.scrollToVisible(box)
        fill(animated: false)
    }

    /// Gives every card its place. No view is touched here beyond the ones that exist.
    private func arrange(animated: Bool) {
        let width = contentSize.width
        guard width > 0 else { return }
        let keepsWidth = width == laidOutWidth
        laidOutWidth = width

        var y = Self.top
        var next: [String: CGFloat] = [:]
        var opening: CGRect?
        func open(at index: Int) {
            guard let gap, gap.index == index else { return }
            opening = CGRect(x: 0, y: y, width: width, height: gap.height)
            y += gap.height + Self.spacing
        }
        var index = 0
        for card in cards where card !== held {
            open(at: index)
            next[card.id] = y
            y += height(of: card) + Self.spacing
            index += 1
        }
        open(at: index)
        tops = next

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hole.isHidden = opening == nil
        if let opening {
            hole.path = CGPath(roundedRect: opening.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Theme.cardRadius, cornerHeight: Theme.cardRadius, transform: nil)
        }
        CATransaction.commit()

        footer?.frame = CGRect(x: 0, y: y, width: width, height: Self.footerHeight)
        let content = y + (footer == nil ? 0 : Self.footerHeight) + Self.bottom
        sheet.frame = CGRect(x: 0, y: 0, width: width, height: max(content, contentSize.height))
        if offset > limit { offset = limit }
        fill(animated: animated && keepsWidth)
    }

    /// Makes the cards near the visible part, drops the others and moves everything to its place.
    private func fill(animated: Bool) {
        let window = contentView.bounds.insetBy(dx: 0, dy: -Self.reach)
        var wanted: Set<String> = []
        for card in cards {
            // The held card keeps its view, because the gesture that started the drag lives in it
            guard let top = tops[card.id] else {
                rows[card.id]?.isHidden = true
                wanted.insert(card.id)
                continue
            }
            let box = CGRect(x: 0, y: top, width: laidOutWidth, height: height(of: card))
            guard box.maxY > window.minY, box.minY < window.maxY else { continue }
            wanted.insert(card.id)
            if let row = rows[card.id] {
                slide(row, to: box, animated: animated && !row.isHidden)
                row.isHidden = false
            } else if !waits(card.id) {
                let row = makeCard(card)
                (row as? NSHostingView<AnyView>)?.sizingOptions = []
                (row as? NSHostingView<AnyView>)?.safeAreaRegions = []
                row.frame = box
                sheet.addSubview(row)
                rows[card.id] = row
            }
        }
        for id in rows.keys where !wanted.contains(id) { drop(id) }
    }

    func drop(_ id: String) {
        guard let row = rows.removeValue(forKey: id) else { return }
        row.removeFromSuperview()
        cardLeft(id)
    }

    private func waits(_ id: String) -> Bool {
        guard isCarried(id) else {
            arrivals[id] = nil
            return false
        }
        let now = CACurrentMediaTime()
        if let time = arrivals[id] {
            if now >= time { arrivals[id] = nil }
            return now < time
        }
        arrivals[id] = now + Self.arrivalDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.arrivalDelay) { [weak self] in self?.fill(animated: false) }
        return true
    }

    private func slide(_ row: NSView, to box: CGRect, animated: Bool) {
        guard row.frame != box else { return }
        let from = row.frame.minY
        row.frame = box
        guard animated, from != box.minY else { return }
        // Additive: a slide that is still going on simply carries on underneath, so nothing jumps
        let slide = CASpringAnimation(perceptualDuration: 0.42, bounce: 0.2)
        slide.keyPath = "position.y"
        slide.isAdditive = true
        slide.fromValue = from - box.minY
        slide.toValue = 0
        slide.duration = slide.settlingDuration
        row.layer?.add(slide, forKey: nil)
    }

    // MARK: Giving way

    /// The cards that exist as views right now, from top to bottom.
    var shownIDs: [String] { cards.map(\.id).filter { rows[$0]?.isHidden == false } }

    func row(_ id: String) -> NSView? { rows[id] }

    func card(above id: String) -> Ticket? {
        let others = cards.filter { $0 !== held }
        guard let index = others.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        return others[index - 1]
    }

    /// Somebody landed on this card. It gives way and springs back, and its neighbours feel it.
    func dip(_ id: String) { ripple(from: id, [0: 1, 1: 0.32, -1: -0.24, 2: 0.13, -2: -0.1]) }

    /// Moves cards up and down for a moment, by their distance from the one with this id.
    private func ripple(from id: String, _ strengths: [Int: Double]) {
        guard !Theme.reduceMotion, let middle = cards.firstIndex(where: { $0.id == id }) else { return }
        for (step, strength) in strengths where cards.indices.contains(middle + step) {
            guard let layer = rows[cards[middle + step].id]?.layer else { continue }
            let dip = CAKeyframeAnimation(keyPath: "position.y")
            dip.values = Dip.curve(strength: strength)
            dip.duration = Dip.duration
            dip.isAdditive = true
            dip.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + Double(abs(step)) * 0.045
            layer.add(dip, forKey: "dip")
        }
    }

    /// A soft squash when the stage sets a card down.
    func bounce(_ id: String) {
        guard let row = rows[id], let layer = row.layer, !Theme.reduceMotion else { return }
        ripple(from: id, [1: 0.4, -1: -0.3, 2: 0.18, -2: -0.14])
        let size = row.bounds.size
        // Around the middle of the bottom edge, wherever the layer's own anchor is
        let x = (0.5 - layer.anchorPoint.x) * size.width, y = (1 - layer.anchorPoint.y) * size.height
        func squash(_ width: CGFloat, _ height: CGFloat) -> CATransform3D {
            CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), CATransform3DMakeScale(width, height, 1)), CATransform3DMakeTranslation(x, y, 0))
        }
        let bounce = CAKeyframeAnimation(keyPath: "transform")
        bounce.values = [squash(1, 1), squash(1.03, 0.91), squash(0.988, 1.035), squash(1.003, 0.993), squash(1, 1)]
        bounce.keyTimes = [0, 0.18, 0.48, 0.76, 1]
        bounce.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        bounce.duration = 0.46
        layer.add(bounce, forKey: "bounce")
    }
}
