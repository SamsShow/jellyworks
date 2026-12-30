import QuartzCore

struct JellyPose: Equatable {
    var look: JellyLook
    var mood = JellyMood.idle
    var prop = JellyProp.none
    var size: CGFloat = 44
    var isGhost = false

    var isSmall: Bool { size < JellyArt.detailFrom }
    var isLookingThroughGlass: Bool { prop == .magnifier && (mood == .curious || mood == .focused) }
    var eyesOpen: Bool { [.idle, .focused, .curious, .worried].contains(mood) }

    var eyes: JellyEyes {
        switch mood {
        case .sleepy: .shut
        case .happy, .celebrate: .arched
        case .worried: .worried
        case .idle, .focused, .curious: isLookingThroughGlass ? .rightOnly : mood == .curious ? .uneven : .open
        }
    }

    var mouth: JellyMouth {
        switch mood {
        case .idle, .curious: .smile
        case .sleepy: .snore
        case .happy, .celebrate: .grin
        case .focused: isSmall ? .smile : .tongue
        case .worried: .wobble
        }
    }
}

/// The layers of one jelly. Each layer is one shared bitmap, so all movement is a transform
/// or an opacity that the render server animates by itself.
///
/// All layers use one coordinate system: points in the jelly's square, y pointing up.
final class JellyRig {
    let root = CALayer()

    private var pose: JellyPose?
    private var art: JellyArt?
    private var rhythm = JellyRhythm(seed: "")
    private var pixelsPerPoint: CGFloat = 2
    private var layers: [JellySlot: CALayer] = [:]
    /// When the loops of this mood began. In absolute time, so they can stop and start again without a jump.
    private var since: CFTimeInterval = 0
    private var gaze = CGPoint.zero
    private var pressedAt: CFTimeInterval?
    private var isGiggling = false
    /// A new jelly appears in its pose. Only later changes are animated.
    private var isBuilding = false

    /// Loops play only while this is true. When false the jelly holds a calm still pose.
    var isMoving = false {
        didSet {
            guard isMoving != oldValue else { return }
            if isMoving {
                startLoops()
            } else {
                layers.values.forEach { $0.removeAllAnimations() }
            }
        }
    }

    private var unit: CGFloat { (pose?.size ?? 0) / 100 }

    func show(_ next: JellyPose, seed: String, pixelsPerPoint scale: CGFloat) {
        let last = pose
        guard next != last || scale != pixelsPerPoint else { return }
        pose = next
        pixelsPerPoint = scale
        quietly {
            if let last, last.look == next.look, last.size == next.size, last.isGhost == next.isGhost, !layers.isEmpty {
                change(from: last, to: next)
            } else {
                rhythm = JellyRhythm(seed: seed)
                since = 1 - rhythm.phase
                build(next)
                if isMoving { startLoops() }
            }
        }
    }

    // MARK: Building

    private func build(_ pose: JellyPose) {
        isBuilding = true
        defer { isBuilding = false }
        layers.values.forEach { $0.removeFromSuperlayer() }
        layers.removeAll()
        let art = JellyArt(look: pose.look, isSmall: pose.isSmall)
        self.art = art
        root.bounds = CGRect(x: 0, y: 0, width: pose.size, height: pose.size)
        if pose.isGhost {
            add(.ghost, as: .body, to: root).opacity = 0.55
            return
        }
        add(.shadow, as: .shadow, to: root).opacity = pose.shadowOpacity
        let puppet = CALayer()
        puppet.bounds = root.bounds
        puppet.anchorPoint = CGPoint(x: JellyArt.ground.x / 100, y: 1 - JellyArt.ground.y / 100)
        puppet.position = point(JellyArt.ground)
        root.addSublayer(puppet)
        layers[.puppet] = puppet
        add(.feet, as: .feet, to: puppet)
        add(.body, as: .body, to: puppet)
        add(.gloss, as: .gloss, to: puppet)
        if pose.look.accessory != .none, !art.wearsGlasses { add(.hat, as: .hat, to: puppet) }
        let face = add(.cheeks, as: .face, to: puppet)
        add(.eyes(pose.eyes), as: .eyes, to: face)
        add(.mouth(pose.mouth), as: .mouth, to: face)
        if art.wearsGlasses { add(.eyewear, as: .eyewear, to: face) }
        for part in pose.extras { addExtra(part, pose) }
        direct(pose)
    }

    @discardableResult
    private func add(_ part: JellyPart, as slot: JellySlot, to parent: CALayer) -> CALayer {
        let drawing = drawing(part)
        let layer = CALayer()
        layer.contents = drawing.image
        layer.contentsScale = pixelsPerPoint
        let frame = CGRect(x: drawing.frame.minX * unit, y: (100 - drawing.frame.maxY) * unit,
                           width: drawing.frame.width * unit, height: drawing.frame.height * unit)
        let pivot = point(drawing.pivot)
        layer.bounds = frame
        layer.anchorPoint = CGPoint(x: (pivot.x - frame.minX) / frame.width, y: (pivot.y - frame.minY) / frame.height)
        layer.position = pivot
        parent.addSublayer(layer)
        layers[slot] = layer
        return layer
    }

    private func addExtra(_ part: JellyPart, _ pose: JellyPose) {
        let parent: CALayer? = switch part {
        case .cloth: layers[.extra(.pole)]
        case .lens: layers[.extra(.magnifier)]
        case .zed, .question: root
        default: layers[.puppet]
        }
        guard let parent else { return }
        let layer = add(part, as: .extra(part), to: parent)
        switch part {
        // Raised arms grow from behind the body.
        case .armLeft, .armRight, .pole: layer.zPosition = -1
        // Things that only make sense in motion stay out of a still pose.
        case .glyph, .zed(1): layer.opacity = 0
        case .light: layer.opacity = 0.5
        default: break
        }
    }

    private func drawing(_ part: JellyPart) -> JellySprites.Drawing {
        JellySprites.shared.drawing(part, art!, pixelsPerUnit: unit * pixelsPerPoint)
    }

    private func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * unit, y: (100 - p.y) * unit) }

    // MARK: Changing mood

    private func change(from last: JellyPose, to next: JellyPose) {
        let before = layers.mapValues { ($0.presentation() ?? $0).transform }
        since = CACurrentMediaTime()

        let keep = Set(next.extras)
        for part in last.extras where !keep.contains(part) { dismiss(.extra(part)) }
        for part in next.extras where layers[.extra(part)] == nil {
            addExtra(part, next)
            if part.pops { popIn(.extra(part)) }
        }
        wear(next)
        direct(next)
        if let shadow = layers[.shadow], shadow.opacity != next.shadowOpacity {
            if isMoving { shadow.add(eased("opacity", from: (shadow.presentation() ?? shadow).opacity, 0.25), forKey: "opacity") }
            shadow.opacity = next.shadowOpacity
        }
        guard isMoving else { return }
        startLoops()
        for (slot, old) in before { blend(slot, from: old) }
    }

    /// The new loops start on their first beat. This carries a layer there from wherever the old ones left it.
    private func blend(_ slot: JellySlot, from old: CATransform3D) {
        guard let layer = layers[slot] else { return }
        let first = cues().filter { $0.slot == slot }.reduce(CATransform3DIdentity) {
            CATransform3DConcat($0, $1.loop.beats[0].transform(unit: unit))
        }
        let gap = CATransform3DConcat(CATransform3DInvert(first), old)
        guard !CATransform3DIsIdentity(gap) else { return }
        let spring = CASpringAnimation(perceptualDuration: 0.36, bounce: 0.3)
        spring.keyPath = "transform"
        spring.fromValue = NSValue(caTransform3D: gap)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.isAdditive = true
        spring.duration = spring.settlingDuration
        spring.fillMode = .backwards
        layer.add(spring, forKey: "blend")
    }

    /// Swaps the eyes and the mouth while they are shut, so an expression changes behind a blink.
    private func wear(_ pose: JellyPose) {
        swap(.eyes, to: .eyes(isGiggling ? .arched : pose.eyes), squash: 0.08)
        swap(.mouth, to: .mouth(isGiggling ? .grin : pose.mouth), squash: 0.4)
    }

    private func swap(_ slot: JellySlot, to part: JellyPart, squash: CGFloat) {
        guard let layer = layers[slot] else { return }
        let image = drawing(part).image
        guard let old = layer.contents, (old as! CGImage) !== image else { return }
        layer.contents = image
        guard isMoving else { return }
        let picture = CAKeyframeAnimation(keyPath: "contents")
        picture.values = [old, image]
        picture.keyTimes = [0, 0.38, 1]
        picture.calculationMode = .discrete
        picture.duration = 0.2
        picture.fillMode = .backwards
        layer.add(picture, forKey: "swap")
        let lids = CAKeyframeAnimation(keyPath: "transform")
        lids.values = [1, squash, 1].map { NSValue(caTransform3D: CATransform3DMakeScale(1, $0, 1)) }
        lids.keyTimes = [0, 0.38, 1]
        lids.timingFunctions = [JellyEase.inOut, .launch].map(\.function)
        lids.isAdditive = true
        lids.duration = 0.2
        lids.fillMode = .backwards
        layer.add(lids, forKey: "lids")
    }

    private func popIn(_ slot: JellySlot) {
        guard isMoving, let layer = layers[slot] else { return }
        let grow = CASpringAnimation(perceptualDuration: 0.34, bounce: 0.42)
        grow.keyPath = "transform"
        grow.fromValue = NSValue(caTransform3D: CATransform3DMakeScale(0.05, 0.05, 1))
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        grow.isAdditive = true
        grow.duration = grow.settlingDuration
        grow.fillMode = .backwards
        layer.add(grow, forKey: "pop")
        layer.add(eased("opacity", from: 0, 0.1), forKey: "opacity")
    }

    private func dismiss(_ slot: JellySlot) {
        guard let layer = layers.removeValue(forKey: slot) else { return }
        guard isMoving else { return layer.removeFromSuperlayer() }
        let opacity = (layer.presentation() ?? layer).opacity
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        // The loops would hold the opacity up while this fades it.
        for key in layer.animationKeys() ?? [] where key.hasSuffix("opacity") { layer.removeAnimation(forKey: key) }
        layer.add(eased("opacity", from: opacity, 0.14), forKey: "opacity")
        layer.opacity = 0
        CATransaction.commit()
    }

    // MARK: Loops

    private func cues() -> [JellyCue] {
        guard let pose, !pose.isGhost else { return [] }
        return JellyMotion.cues(for: pose, rhythm)
    }

    private func startLoops() {
        for layer in layers.values {
            for key in layer.animationKeys() ?? [] where key.hasPrefix("loop") { layer.removeAnimation(forKey: key) }
        }
        for (index, cue) in cues().enumerated() {
            guard let layer = layers[cue.slot] else { continue }
            for animation in cue.loop.animations(unit: unit, begin: since + cue.lag) {
                layer.add(animation, forKey: "loop \(index) \(animation.keyPath!)")
            }
        }
    }

    // MARK: Gaze

    /// Where the pointer is, as a direction with a length of at most 1, y pointing down. Zero looks ahead.
    func look(_ direction: CGPoint) {
        guard let pose, !pose.isGhost, isMoving || direction == .zero,
              abs(direction.x - gaze.x) + abs(direction.y - gaze.y) > 0.03 || (direction == .zero && gaze != .zero) else { return }
        gaze = direction
        quietly { direct(pose) }
    }

    /// Points the head and the eyes at the work, and a little at the pointer.
    private func direct(_ pose: JellyPose) {
        guard let art else { return }
        let spec = art.spec
        // A laptop covers the feet, so they need not be drawn.
        layers[.feet]?.isHidden = pose.prop == .laptop
        // Tools held low hide part of the face, so the head comes up to look over them.
        let lift: CGFloat = switch pose.prop {
        case .laptop, .pencil, .clipboard: min(8, max(0, spec.eyes.y - 54))
        default: pose.mood == .sleepy ? -2 : 0
        }
        let down: CGPoint = switch pose.mood {
        case .focused: pose.prop == .laptop ? CGPoint(x: -0.5, y: 2.6) : pose.prop == .none ? .zero : CGPoint(x: -2.6, y: 2.4)
        case .worried: CGPoint(x: 0, y: -1)
        default: .zero
        }
        let middle = CGPoint(x: spec.eyes.x, y: spec.eyes.y)
        glide(.face, to: point(CGPoint(x: middle.x + gaze.x * 2, y: middle.y + gaze.y * 1.6 - lift)))
        glide(.eyes, to: point(CGPoint(x: middle.x + gaze.x * 2.2 + down.x, y: middle.y + gaze.y * 2.2 + down.y)))
        if let glass = layers[.extra(.magnifier)] {
            // Held at the side until there is something to look at.
            let rest = pose.isLookingThroughGlass ? CGPoint.zero
                : CGPoint(x: spec.arms.left - 4 - (spec.eyes.x - spec.eyes.gap * art.zoom), y: spec.arms.y - 10 - spec.eyes.y)
            let hand = drawing(.magnifier).pivot
            glide(glass, to: point(CGPoint(x: hand.x + rest.x, y: hand.y + rest.y)))
        }
    }

    private func glide(_ slot: JellySlot, to position: CGPoint) {
        if let layer = layers[slot] { glide(layer, to: position) }
    }

    private func glide(_ layer: CALayer, to position: CGPoint) {
        guard layer.position != position else { return }
        if isMoving, !isBuilding {
            let from = (layer.presentation() ?? layer).position
            layer.add(eased("position", from: NSValue(point: from), 0.2), forKey: "position")
        }
        layer.position = position
    }

    // MARK: Poking

    private static let squash = CATransform3DMakeScale(1.16, 0.78, 1)

    func press() {
        pressedAt = CACurrentMediaTime()
        guard isMoving, let puppet = layers[.puppet] else { return }
        let push = CABasicAnimation(keyPath: "transform")
        push.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        push.toValue = NSValue(caTransform3D: Self.squash)
        push.duration = 0.09
        push.timingFunction = JellyEase.launch.function
        push.isAdditive = true
        push.fillMode = .forwards
        push.isRemovedOnCompletion = false
        puppet.add(push, forKey: "poke")
    }

    /// Lets go. A completed poke bounces past the rest shape with a brief happy face.
    func release(giggles: Bool) {
        guard let pressedAt, let pose else { return }
        self.pressedAt = nil
        if isMoving, let puppet = layers[.puppet] {
            let depth = min(1, (CACurrentMediaTime() - pressedAt) / 0.09)
            let beats = [
                JellyBeat(at: 0, sx: 1 + 0.16 * depth, sy: 1 - 0.22 * depth, ease: .launch),
                JellyBeat(at: 0.18, y: giggles ? -6 : 0, sx: 0.9, sy: 1.13), JellyBeat(at: 0.33, sx: 1.08, sy: 0.92),
                JellyBeat(at: 0.47, sx: 0.965, sy: 1.035), JellyBeat(at: 0.6, sx: 1.012, sy: 0.988), JellyBeat(at: 0.7),
            ]
            let spring = JellyLoop(length: 0.7, beats: beats).animations(unit: unit, begin: 0)[0]
            spring.repeatCount = 1
            spring.fillMode = .removed
            spring.isRemovedOnCompletion = true
            puppet.add(spring, forKey: "poke")
        }
        guard giggles, !pose.isGhost, !isGiggling else { return }
        isGiggling = true
        quietly { wear(pose) }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard let self else { return }
            isGiggling = false
            if let pose = self.pose { quietly { self.wear(pose) } }
        }
    }

    // MARK: Small helpers

    private func eased(_ keyPath: String, from: Any, _ duration: Double) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.duration = duration
        animation.timingFunction = JellyEase.soft.function
        animation.fillMode = .backwards
        return animation
    }

    /// Changes layers without Core Animation adding movements of its own.
    private func quietly(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

private extension JellyPose {
    /// In flight there is no floor to cast a shadow on.
    var shadowOpacity: Float { mood == .happy ? 0 : 1 }

    /// Parts that come and go with the mood and the tool, back to front.
    var extras: [JellyPart] {
        let arms: [JellyPart] = mood == .celebrate ? (prop == .flag ? [.armLeft] : [.armLeft, .armRight]) : []
        let tool: [JellyPart] = switch prop {
        case .none: []
        case .laptop: isSmall ? [.light, .laptop, .pawLeft, .pawRight] : [.light, .laptop, .pawLeft, .pawRight, .glyph(0), .glyph(1)]
        case .magnifier: isLookingThroughGlass ? [.magnifier, .lens] : [.magnifier]
        case .wrench: [.nut, .wrench]
        case .pencil: [.pad, .scrawl(0), .scrawl(1), .pencil]
        case .clipboard: [.clipboard, .tick(0), .tick(1), .tick(2)]
        case .flag: [.pole, .cloth]
        }
        let bubble: [JellyPart] = switch mood {
        case .sleepy: [.zed(0), .zed(1)]
        case .worried: [.question]
        default: []
        }
        return arms + tool + bubble
    }
}

private extension JellyPart {
    /// Parts with an opacity loop fade in by themselves.
    var pops: Bool {
        switch self {
        case .light, .glyph, .tick, .scrawl, .zed, .lens, .cloth: false
        default: true
        }
    }
}
