import AppKit
import SwiftUI

/// The activity feed, newest first.
///
/// A table with rows that draw themselves, because SwiftUI laid out every visible line again for each new
/// entry, about 20 ms each. Here a new entry draws one row, and the slide of the others runs in the render server.
struct FeedList: NSViewRepresentable {
    let entries: [Activity]
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    func makeNSView(context: Context) -> FeedScroll { FeedScroll(factory: factory, ui: ui) }
    func updateNSView(_ view: FeedScroll, context: Context) { view.show(entries) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FeedScroll, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class FeedScroll: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    /// How often "3m ago" is looked at again.
    private static let agoTime = 10.0

    private let factory: Factory
    private let ui: UIState
    private let table = NSTableView()
    private var entries: [Activity] = []
    /// Of the texts only, by what they say. Many entries say the same.
    private var heights: [String: CGFloat] = [:]
    private var measuredWidth: CGFloat = 0
    private var timer: Timer?
    /// What "ago" is counted from. It moves with the timer, or all rows would be drawn again for every new entry.
    private var now = Date()

    init(factory: Factory, ui: UIState) {
        self.factory = factory
        self.ui = ui
        super.init(frame: .zero)
        wantsLayer = true
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 20, right: 0)
        table.addTableColumn(NSTableColumn(identifier: FeedRow.name))
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Activity")
        documentView = table
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        guard window != nil else { return }
        let timer = Timer(timeInterval: Self.agoTime, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.now = Date()
                self?.refresh()
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func layout() {
        super.layout()
        guard contentSize.width != measuredWidth else { return }
        measuredWidth = contentSize.width
        heights = [:]
        table.sizeLastColumnToFit()
        table.noteHeightOfRows(withIndexesChanged: IndexSet(entries.indices))
    }

    // MARK: Showing

    func show(_ next: [Activity]) {
        let old = entries
        entries = next
        // Nearly always there is something new on top, and as much has dropped off the end
        let added = old.first.flatMap { first in next.firstIndex { $0.id == first.id } }
        guard let added, next.dropFirst(added).elementsEqual(old.prefix(next.count - added), by: { $0.id == $1.id }) else {
            table.reloadData()
            return
        }
        let dropped = old.count + added - next.count
        if added > 0 || dropped > 0 {
            table.beginUpdates()
            table.removeRows(at: IndexSet(old.count - dropped..<old.count))
            table.insertRows(at: IndexSet(0..<added))
            table.endUpdates()
            if added > 0 { giveWay(to: added) }
        }
        refresh()
    }

    /// Somebody who has scrolled down keeps reading where they were. At the top, the rows slide down.
    private func giveWay(to added: Int) {
        let height = table.rect(ofRow: added - 1).maxY
        let offset = contentView.bounds.minY
        if offset > 0 {
            contentView.scroll(to: CGPoint(x: 0, y: offset + height))
            reflectScrolledClipView(contentView)
        } else if !Theme.reduceMotion, window != nil {
            table.enumerateAvailableRowViews { row, _ in
                let slide = CASpringAnimation(perceptualDuration: 0.34, bounce: 0)
                slide.keyPath = "position.y"
                slide.isAdditive = true
                slide.fromValue = -height
                slide.toValue = 0
                slide.duration = slide.settlingDuration
                row.layer?.add(slide, forKey: nil)
            }
        }
    }

    /// Times pass, and tickets and agents can get a new name. Only a row that says something else is drawn again.
    private func refresh() {
        table.enumerateAvailableRowViews { row, index in
            guard entries.indices.contains(index) else { return }
            (row.view(atColumn: 0) as? FeedRow)?.line = line(entries[index])
        }
    }

    private func line(_ entry: Activity) -> FeedRow.Line {
        let ticket = entry.ticketID.flatMap { factory.ticket($0) }
        let look: JellyLook? = if case .agent(let id) = entry.actor { factory.agent(id)?.look } else { nil }
        return FeedRow.Line(
            look: look, isUser: entry.actor == .user, name: factory.name(of: entry.actor), key: ticket?.key, title: ticket?.title,
            kind: entry.kind, text: entry.text, time: Words.ago(entry.at, now: now))
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let entry = entries[row]
        let height = heights[entry.text] ?? FeedRow.textHeight(entry.text, entry.kind, rowWidth: max(measuredWidth, 200))
        heights[entry.text] = height
        return FeedRow.height(textHeight: height)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let view = tableView.makeView(withIdentifier: FeedRow.name, owner: nil) as? FeedRow ?? FeedRow()
        view.line = line(entries[row])
        view.open = { [weak self] in self?.open(row: self?.table.row(for: $0)) }
        return view
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    @objc private func clicked() { open(row: table.clickedRow) }

    private func open(row: Int?) {
        guard let row, entries.indices.contains(row), let id = entries[row].ticketID, factory.ticket(id) != nil else { return }
        ui.openTicketID = id
    }
}

/// One entry: who, on what, what happened and when.
final class FeedRow: NSView {
    struct Line: Equatable {
        /// nil for the user and for the app itself.
        var look: JellyLook?
        var isUser: Bool
        var name: String
        var key: String?
        var title: String?
        var kind: Activity.Kind
        var text: String
        var time: String
    }

    static let name = NSUserInterfaceItemIdentifier("entry")
    private static let sides: CGFloat = 16
    private static let ends: CGFloat = 7
    private static let face: CGFloat = 28
    private static let textLeft = sides + face + 10
    private static let timeWidth: CGFloat = 64
    private static let nameHeight: CGFloat = 16
    private static let symbolWidth: CGFloat = 18

    var line: Line? {
        didSet {
            guard line != oldValue else { return }
            needsDisplay = true
        }
    }
    /// For VoiceOver. The mouse goes through the table.
    var open: (FeedRow) -> Void = { _ in }
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        identifier = Self.name
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { needsDisplay = true }
        super.setFrameSize(size)
    }

    // MARK: Measuring

    static func textHeight(_ text: String, _ kind: Activity.Kind, rowWidth: CGFloat) -> CGFloat {
        let width = rowWidth - textLeft - symbolWidth - timeWidth - sides
        let box = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: style(kind))
        return box.height.rounded(.up)
    }

    static func height(textHeight: CGFloat) -> CGFloat { 2 * ends + max(face, nameHeight + textHeight) }

    // MARK: Drawing

    private static func attributes(_ font: NSFont, _ color: Color, _ alignment: NSTextAlignment = .left) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        return [.font: font, .foregroundColor: NSColor(color), .paragraphStyle: paragraph]
    }

    private static let nameStyle = attributes(Theme.nsText(12, .semibold), Theme.ink)
    private static let keyStyle = attributes(Theme.nsMono(11), Theme.ink3)
    private static let titleStyle = attributes(Theme.nsText(12), Theme.ink3)
    private static let timeStyle = attributes(Theme.nsText(11), Theme.ink3, .right)
    private static let plainStyle: [NSAttributedString.Key: Any] = [.font: Theme.nsText(12), .foregroundColor: NSColor(Theme.ink2)]
    private static let codeStyle: [NSAttributedString.Key: Any] = [.font: Theme.nsMono(11), .foregroundColor: NSColor(Theme.ink2)]
    private static func style(_ kind: Activity.Kind) -> [NSAttributedString.Key: Any] { kind.isCode ? codeStyle : plainStyle }

    private static var symbols: [String: NSImage] = [:]

    private static func symbol(_ name: String, size: CGFloat, color: Color) -> NSImage? {
        // One symbol always has one colour here, so its name is enough
        if let known = symbols[name] { return known }
        let look = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [NSColor(color)]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look)
        symbols[name] = image
        return image
    }

    private static func draw(_ image: NSImage?, in box: CGRect) {
        guard let image else { return }
        let size = image.size
        image.draw(in: CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line else { return }
        if isHovered, line.key != nil {
            NSColor(Theme.card).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 0), xRadius: 9, yRadius: 9).fill()
        }

        let face = CGRect(x: Self.sides, y: Self.ends, width: Self.face, height: Self.face)
        if let look = line.look {
            Pictures.portrait(look).draw(in: face, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            NSColor(Theme.raised).setFill()
            NSBezierPath(ovalIn: face.insetBy(dx: 3, dy: 3)).fill()
            Self.draw(Self.symbol(line.isUser ? "person.fill" : "gearshape.fill", size: 10, color: Theme.ink2), in: face)
        }

        let right = bounds.width - Self.sides - Self.timeWidth
        var x = Self.textLeft
        for (text, style, drop) in [(line.name, Self.nameStyle, 0.0), (line.key, Self.keyStyle, 1.0), (line.title, Self.titleStyle, 0.0)] {
            guard let text, x < right else { continue }
            let string = text as NSString
            let width = min(string.size(withAttributes: style).width.rounded(.up), right - x)
            string.draw(in: CGRect(x: x, y: Self.ends + drop, width: width, height: Self.nameHeight), withAttributes: style)
            x += width + 6
        }
        (line.time as NSString).draw(in: CGRect(x: right, y: Self.ends + 1, width: Self.timeWidth, height: Self.nameHeight), withAttributes: Self.timeStyle)

        let top = Self.ends + Self.nameHeight
        Self.draw(Self.symbol(line.kind.symbol, size: 9, color: line.kind.tone), in: CGRect(x: Self.textLeft, y: top, width: 12, height: 15))
        let left = Self.textLeft + Self.symbolWidth
        (line.text as NSString).draw(
            with: CGRect(x: left, y: top, width: right - left, height: bounds.height - top), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: Self.style(line.kind))
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { line?.key == nil ? .staticText : .button }
    override func accessibilityLabel() -> String? {
        line.map { [$0.name, $0.key, $0.title, $0.text, $0.time].compactMap(\.self).joined(separator: ", ") }
    }

    override func accessibilityPerformPress() -> Bool {
        guard line?.key != nil else { return false }
        open(self)
        return true
    }
}
