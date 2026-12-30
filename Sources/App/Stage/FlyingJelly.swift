import AppKit

/// One jelly in the overlay. The mover inside has no size and stays in the corner. Its layer's
/// `sublayerTransform` does the moving, because AppKit keeps the other layer properties for itself.
final class FlyingJelly: NSView, Leaver {
    let agentID: String
    private let look: JellyLook
    private var jelly: JellyLayerView
    private var size: Double
    private let mover = Mover()

    private final class Mover: NSView { override var isFlipped: Bool { true } }

    init(agent: Agent, size: Double, pose: (mood: JellyMood, prop: JellyProp)) {
        agentID = agent.id
        look = agent.look
        self.size = size
        jelly = Self.jelly(look, size, pose, seed: agent.id)
        super.init(frame: .zero)
        wantsLayer = true
        mover.wantsLayer = true
        for view in [self, mover] { view.clipsToBounds = false }
        addSubview(mover)
        mover.addSubview(jelly)
    }

    required init?(coder: NSCoder) { fatalError("FlyingJelly is only made in code") }

    override var isFlipped: Bool { true }

    private static func jelly(
        _ look: JellyLook, _ size: Double, _ pose: (mood: JellyMood, prop: JellyProp), seed: String
    ) -> JellyLayerView {
        let jelly = JellyLayerView(frame: CGRect(x: -size / 2, y: -size / 2, width: size, height: size))
        jelly.seed = seed
        jelly.look = look
        jelly.size = size
        jelly.mood = pose.mood
        jelly.prop = pose.prop
        return jelly
    }

    var mood: JellyMood {
        get { jelly.mood }
        set {
            jelly.mood = newValue
            jelly.prop = .none
        }
    }

    /// Becomes the jelly that the board is about to draw. A new one, because a jelly's loops keep
    /// time from the moment it is made, and these two have to breathe as one.
    func settle(into pose: (mood: JellyMood, prop: JellyProp), size: Double) {
        let settled = Self.jelly(look, size, pose, seed: agentID)
        mover.replaceSubview(jelly, with: settled)
        jelly = settled
        self.size = size
    }

    var pose: FlightPose? {
        didSet {
            guard let pose, let layer = mover.layer else { return }
            layer.sublayerTransform = CATransform3DMakeAffineTransform(pose.transform(from: size))
            if pose.opacity != oldValue?.opacity { alphaValue = pose.opacity }
        }
    }

    /// Everything below this height is hidden, for looking over an edge. nil shows it all.
    var curtain: Double? {
        didSet {
            guard curtain != oldValue else { return }
            clipsToBounds = curtain != nil
            frame = CGRect(x: 0, y: 0, width: curtain == nil ? 0 : superview?.bounds.width ?? 0, height: max(0, curtain ?? 0))
        }
    }

    func leave() { removeFromSuperview() }
}
