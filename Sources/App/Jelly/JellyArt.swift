import AppKit

/// Every separate drawing a jelly can be made of. Each becomes one cached bitmap.
enum JellyPart: Hashable {
    case shadow, feet, body, gloss, ghost
    case cheeks, eyes(JellyEyes), mouth(JellyMouth)
    case hat, eyewear
    case armLeft, armRight
    case light, laptop, pawLeft, pawRight, glyph(Int)
    case magnifier, lens
    case nut, wrench
    case pad, scrawl(Int), pencil
    case clipboard, tick(Int)
    case pole, cloth
    case zed(Int), question
}

enum JellyEyes { case open, uneven, rightOnly, worried, arched, shut }
enum JellyMouth { case smile, grin, snore, wobble, tongue }

/// What the drawings need to know about one jelly.
struct JellyArt {
    /// Below this size in points the face grows and the finest details are left out.
    static let detailFrom: CGFloat = 40
    static let white = JellyPalette.hex(0xFFFFFF)

    let look: JellyLook
    let isSmall: Bool
    let colors: JellyColors
    let accent: JellyAccent
    let spec: JellySpec

    init(look: JellyLook, isSmall: Bool) {
        self.look = look
        self.isSmall = isSmall
        colors = JellyPalette.colors(for: look.color)
        accent = JellyPalette.accent(for: look.color)
        spec = JellySpec.of(look.shape)
    }

    var zoom: CGFloat { isSmall ? 1.3 : 1 }
    /// Puts a drawing around the point between the eyes.
    var onFace: CGAffineTransform { .place(spec.eyes.x, spec.eyes.y, scale: zoom) }

    func sprite(_ part: JellyPart) -> JellySprite {
        switch part {
        case .shadow: shadow
        case .feet: feet
        case .body: body
        case .gloss: gloss
        case .ghost: ghost
        case .cheeks: cheeks
        case .eyes(let style): eyes(style)
        case .mouth(let style): mouth(style)
        case .hat: hat
        case .eyewear: eyewear
        case .armLeft: arm(-1)
        case .armRight: arm(1)
        case .light: light
        case .laptop: laptop
        case .pawLeft: typingPaw(-1)
        case .pawRight: typingPaw(1)
        case .glyph(let index): glyph(index)
        case .magnifier: magnifier
        case .lens: lens
        case .nut: nut
        case .wrench: wrench
        case .pad: pad
        case .scrawl(let line): scrawl(line)
        case .pencil: pencil
        case .clipboard: clipboard
        case .tick(let row): tick(row)
        case .pole: pole
        case .cloth: cloth
        case .zed: zed
        case .question: question
        }
    }
}

// MARK: - Body

extension JellyArt {
    static let ground = CGPoint(x: 50, y: 94)

    /// A contact shadow with a pool of the jelly's own colour in it, as light through a sweet would leave.
    private var shadow: JellySprite {
        let half = (spec.arms.right - spec.arms.left) / 2
        let x = (spec.arms.right + spec.arms.left) / 2
        return JellySprite(CGRect(x: x - half - 8, y: 86, width: half * 2 + 16, height: 18), pivot: CGPoint(x: x, y: 95)) { pen in
            pen.radial(x, 95, half + 6, 7.5, [(.black, 0.55, 0), (.black, 0.4, 0.45), (.black, 0, 1)])
            pen.radial(x + 3, 95.5, half * 0.7, 4.5, [(colors.base, 0.55, 0), (colors.base, 0, 1)])
        }
    }

    private var feet: JellySprite {
        JellySprite(CGRect(x: spec.feet.left - 12, y: 80, width: spec.feet.right - spec.feet.left + 24, height: 18),
                    pivot: CGPoint(x: 50, y: 86)) { pen in
            for x in [spec.feet.left, spec.feet.right] {
                let foot = CGPath(ellipseIn: CGRect(x: x - 10.5, y: 82, width: 21, height: 13.5), transform: nil)
                pen.linear(foot, from: CGPoint(x: x, y: 86), to: CGPoint(x: x, y: 95.5),
                           [(colors.dark, 1, 0), (colors.base, 1, 0.55), (colors.dark, 1, 1)])
                pen.oval(x - 1.5, 92, 5, 1.5, colors.light, 0.6)
            }
        }
    }

    private var body: JellySprite {
        let path = JellyPath.make(spec.body)
        let box = path.boundingBox
        return JellySprite(box.insetBy(dx: -1, dy: -1), pivot: Self.ground) { pen in
            pen.linear(path, from: CGPoint(x: box.minX + box.width * 0.3, y: box.minY), to: CGPoint(x: box.midX + 6, y: box.maxY),
                       [(colors.light.mixed(colors.base, 0.45), 1, 0), (colors.base, 1, 0.38), (colors.base, 1, 0.72),
                        (colors.dark.mixed(colors.base, 0.35), 1, 1)])
            pen.innerEdge(path, colors.dark, 0.9, blur: 15, dx: 0, dy: -2)
            pen.innerEdge(path, colors.dark, 0.55, blur: 4)
            let inset = shrunk(path, by: 0.93)
            pen.linear(inset, from: CGPoint(x: 0, y: box.minY), to: CGPoint(x: 0, y: box.minY + box.height * 0.42),
                       [(Self.white, 0.4, 0), (Self.white, 0, 1)])
            // Light that went in at the top left and leaves at the bottom right.
            pen.clipped(to: inset) {
                rim(inset, dx: -2.6, dy: -4.2, 0.35, pen)
                rim(inset, dx: -1.3, dy: -2.2, 0.75, pen)
            }
            if look.accessory == .headband { band(path, pen) }
        }
    }

    /// The crescent left over when a shape is covered by a copy of itself, moved a little.
    private func rim(_ path: CGPath, dx: CGFloat, dy: CGFloat, _ alpha: CGFloat, _ pen: JellyPen) {
        var shift = CGAffineTransform(translationX: dx, y: dy)
        guard let copy = path.copy(using: &shift) else { return }
        pen.fill(path.subtracting(copy), colors.light, alpha)
    }

    private func shrunk(_ path: CGPath, by scale: CGFloat) -> CGPath {
        let middle = CGPoint(x: path.boundingBox.midX, y: path.boundingBox.midY)
        var shrink = CGAffineTransform.place(middle.x, middle.y, scale: scale).translatedBy(x: -middle.x, y: -middle.y)
        return path.copy(using: &shrink) ?? path
    }

    /// The lighter core and the highlight. They drift a little inside the body, which is what makes it look like jelly.
    private var gloss: JellySprite {
        let path = JellyPath.make(spec.body)
        return JellySprite(path.boundingBox, pivot: CGPoint(x: 50, y: 62)) { pen in
            pen.clipped(to: shrunk(path, by: 0.9)) {
                pen.radial((spec.feet.left + spec.feet.right) / 2 + 4, 73, 36, 25,
                           [(colors.glow, 0.95, 0), (colors.glow, 0.5, 0.5), (colors.glow, 0, 1)])
                if !isSmall {
                    pen.oval(spec.feet.right + 7, 76, 2.3, 2.3, Self.white, 0.45)
                    pen.oval(spec.feet.right - 1, 81.5, 1.3, 1.3, Self.white, 0.5)
                    pen.oval(spec.feet.left - 6, 79, 1.6, 1.6, Self.white, 0.4)
                }
            }
            pen.at(spec.shine.x, spec.shine.y, turn: spec.shine.tilt) {
                pen.stroke("M-7 1.200Q0 -2.600 7 0.800", Self.white, 6, 0.95)
                pen.oval(-13.5, 4.6, 2.2, 2.2, Self.white, 0.9)
            }
        }
    }

    /// The whole jelly asleep in one drawing, with the colour taken out by `JellySprites`.
    private var ghost: JellySprite {
        let parts: [JellyPart] = [.feet, .body, .gloss, .hat, .cheeks, .eyes(.shut), .mouth(.smile), .eyewear]
        let sprites = parts.map(sprite)
        let frame = sprites.reduce(CGRect.null) { $0.union($1.frame) }
        return JellySprite(frame, pivot: Self.ground) { pen in sprites.forEach { $0.paint(with: pen) } }
    }
}

// MARK: - Face, drawn around the point between the eyes

extension JellyArt {
    private var cheeks: JellySprite {
        // On a narrow body or an enlarged face the cheeks move in, so the blush never leaves the skin.
        func cheek(_ edge: CGFloat) -> CGFloat { min(spec.eyes.gap + 8, abs(edge - spec.eyes.x) / zoom - 7.5) }
        let left = cheek(spec.ears.left), right = cheek(spec.ears.right)
        return JellySprite(CGRect(x: -left - 7, y: 3, width: left + right + 14, height: 12), pivot: .zero, placement: onFace) { pen in
            for x in [-left, right] {
                pen.radial(x, 9, 6.4, 4.2, [(colors.blush, 0.95, 0), (colors.blush, 0.8, 0.55), (colors.blush, 0, 1)])
            }
        }
    }

    private func eyes(_ style: JellyEyes) -> JellySprite {
        let gap = spec.eyes.gap
        return JellySprite(CGRect(x: -gap - 11, y: -17, width: gap * 2 + 22, height: 29), pivot: .zero, placement: onFace) { pen in
            for side: CGFloat in [-1, 1] {
                switch style {
                case .open: pen.at(side * gap, 0) { eye(pen) }
                case .uneven: pen.at(side * gap, 0, scale: side < 0 ? 1.22 : 0.9) { eye(pen) }
                case .rightOnly: if side > 0 { pen.at(gap, 0, scale: 0.94) { eye(pen) } }
                case .worried:
                    pen.at(side * gap, 0.5, scale: 0.94) { eye(pen) }
                    pen.stroke("M\(side * (gap + 4.5)) -10.5Q\(side * gap) -13 \(side * (gap - 4)) -14.5", colors.ink, 2.6)
                case .arched: pen.at(side * gap, 0) { pen.stroke("M-6 3Q0 -7.5 6 3", colors.ink, 3.4) }
                case .shut: pen.at(side * gap, 0) { pen.stroke("M-5.8 0Q0 5.6 5.8 0", colors.ink, 3.1) }
                }
            }
        }
    }

    private func eye(_ pen: JellyPen) {
        let shape = CGPath(ellipseIn: CGRect(x: -6.7, y: -8.3, width: 13.4, height: 16.6), transform: nil)
        pen.fill(shape, colors.ink)
        pen.clipped(to: shape) { pen.radial(0.5, 7.5, 6.5, 6.5, [(colors.base, 0.75, 0), (colors.base, 0, 1)]) }
        pen.oval(-2.1, -3.2, 2.8, 2.8, Self.white)
        pen.oval(2.5, 3.4, 1.3, 1.3, Self.white, 0.75)
    }

    /// The eye seen through the magnifier.
    private var lens: JellySprite {
        JellySprite(CGRect(x: -7, y: -9, width: 14, height: 18), pivot: .zero,
                    placement: .place(spec.eyes.x - spec.eyes.gap * zoom, spec.eyes.y, scale: 1.42 * glassScale)) { eye($0) }
    }

    private func mouth(_ style: JellyMouth) -> JellySprite {
        let tongue = JellyPalette.hex(0xFF7D8C)
        return JellySprite(CGRect(x: -8, y: 3, width: 16, height: 15), pivot: CGPoint(x: 0, y: 9), placement: onFace) { pen in
            pen.at(0, 8) {
                switch style {
                case .smile: pen.stroke("M-3.8 0Q0 4.8 3.8 0", colors.ink, 2.4)
                case .grin:
                    pen.fill("M-5.4 -1.5Q0 -0.3 5.4 -1.5Q5.2 7 0 7Q-5.2 7 -5.4 -1.5Z", colors.ink)
                    pen.fill("M-3 5.200Q0 2 3 5.200Q1.700 6.700 0 6.700Q-1.700 6.700 -3 5.200Z", tongue)
                case .snore: pen.oval(0, 1.5, 2.6, 3, colors.ink)
                case .wobble: pen.stroke("M-4.4 2.200Q-2.200 -1 0 1.300T4.400 0.900", colors.ink, 2.4)
                case .tongue:
                    pen.fill("M0.400 1.500L4.400 0.500V3.200C4.400 6 0.400 6 0.400 3.400Z", tongue)
                    pen.stroke("M-4 0Q0 3.500 4.400 0", colors.ink, 2.3)
                }
            }
        }
    }
}

// MARK: - Bubbles in the air

extension JellyArt {
    private var zed: JellySprite {
        JellySprite(CGRect(x: -3, y: -3, width: 14, height: 15), pivot: CGPoint(x: 4, y: 4.5),
                    placement: .place(spec.hat.x + spec.hat.half + 8, spec.hat.y - 4, scale: isSmall ? 1.3 : 1)) { pen in
            pen.stroke("M0 0H8L0 9H8", colors.light, 3)
        }
    }

    private var question: JellySprite {
        let x = min(spec.ears.right, 84) + 1
        return JellySprite(CGRect(x: -16, y: -14, width: 30, height: 30), pivot: CGPoint(x: -12, y: 12),
                           placement: .place(x, spec.hat.y - 3, scale: isSmall ? 1.35 : 1)) { pen in
            let orange = JellyPalette.hex(0xE0622A)
            pen.fill("M-9 5L-13.500 13.500L-2 10Z", Self.white)
            pen.oval(0, 0, 11.5, 11.5, Self.white)
            pen.stroke("M-3.600 -3.200C-3.600 -8.200 4 -8 3.900 -3.300C3.800 -0.500 0 -0.600 0 2.200", orange, 2.9)
            pen.oval(0, 6.6, 1.8, 1.8, orange)
        }
    }
}

extension NSColor {
    /// 0 is all this colour, 1 is all the other.
    func mixed(_ other: NSColor, _ amount: CGFloat) -> NSColor { blended(withFraction: amount, of: other) ?? self }
}
