import AppKit

// What a jelly wears. Each piece hangs on a point of the body's spec, so it sits on every shape.

extension JellyArt {
    var wearsGlasses: Bool { look.accessory == .shades || look.accessory == .glasses }

    /// Hats are drawn for a head 36 wide, with the brim on y = 0.
    private var onHead: CGAffineTransform { .place(spec.hat.x, spec.hat.y, turn: spec.hat.tilt, scale: spec.hat.half / 18) }
    private var onTip: CGAffineTransform { .place(spec.tip.x, spec.tip.y) }
    private var onSide: CGAffineTransform { .place(spec.clip.x, spec.clip.y, turn: spec.clip.tilt) }

    /// Everything on the head except eyewear, which belongs to the face.
    var hat: JellySprite {
        switch look.accessory {
        case .none, .shades, .glasses: JellySprite(CGRect(x: 50, y: 50, width: 1, height: 1), pivot: .zero) { _ in }
        case .sprout: sprout
        case .antenna: antenna
        case .crown: crown
        case .cap: cap
        case .bow: bow
        case .star: star
        case .headband: knot
        case .headphones: headphones
        }
    }

    private var sprout: JellySprite {
        JellySprite(CGRect(x: -20, y: -26, width: 42, height: 32), pivot: CGPoint(x: 0, y: 2), placement: onTip) { pen in
            let stem = JellyPalette.hex(0x3F9C3C), left = JellyPalette.hex(0x5FBF45), right = JellyPalette.hex(0x92E75F)
            pen.stroke("M0 3Q1.500 -5 0 -11", stem, 3.4)
            pen.fill("M0 -9C-2 -18 -11 -21 -17 -16C-15 -8 -7 -5 0 -9Z", left)
            pen.fill("M0 -9C1 -20 11 -25 19 -20C18 -10 9 -5 0 -9Z", right)
            pen.stroke("M3 -11Q9 -16 15 -18", Self.white, 1.5, 0.6)
            pen.stroke("M-3 -10.500Q-8 -13 -13 -14.500", Self.white, 1.4, 0.45)
        }
    }

    private var antenna: JellySprite {
        JellySprite(CGRect(x: -11, y: -30, width: 28, height: 36), pivot: CGPoint(x: 0, y: 2), placement: onTip) { pen in
            pen.stroke("M0 3Q-3 -6 2 -14", JellyPalette.hex(0x6F6A85), 3.2)
            pen.stroke("M-0.600 2Q-3.400 -6 1.500 -13.500", JellyPalette.hex(0xB6B1C9), 1.2)
            pen.radial(3, -19, 11, 11, [(accent.base, 0.55, 0), (accent.base, 0.3, 0.55), (accent.base, 0, 1)])
            pen.oval(3, -19, 6, 6, accent.dark)
            pen.oval(2.7, -19.4, 5.4, 5.4, accent.base)
            pen.oval(1, -21.3, 1.9, 1.9, Self.white, 0.95)
        }
    }

    private var crown: JellySprite {
        JellySprite(CGRect(x: -23, y: -25, width: 46, height: 33), pivot: CGPoint(x: 0, y: 4), placement: onHead) { pen in
            let gold = JellyPalette.hex(0xFFC933), deep = JellyPalette.hex(0xE2920F), pale = JellyPalette.hex(0xFFF3B8)
            let ruby = JellyPalette.hex(0xFF5C80)
            let shape = "M-15 2L-18 -14L-8.500 -6.500L0 -19L8.500 -6.500L18 -14L15 2Q0 8 -15 2Z"
            pen.stroke(shape, gold, 2.6)
            pen.linear(JellyPath.make(shape), from: CGPoint(x: 0, y: -18), to: CGPoint(x: 0, y: 6),
                       [(JellyPalette.hex(0xFFE06B), 1, 0), (gold, 1, 0.5), (JellyPalette.hex(0xF6AE1E), 1, 1)])
            pen.fill("M-15.500 -2Q0 4 15.500 -2L15.200 2.600Q0 8.600 -15.200 2.600Z", deep)
            pen.stroke("M-14 -9L-12.500 -4M-6.500 -5L0 -15", pale, 2)
            pen.oval(-18, -15, 2.8, 2.8, pale)
            pen.oval(18, -15, 2.8, 2.8, pale)
            pen.oval(0, -20.5, 3.3, 3.3, ruby)
            pen.oval(-0.9, -21.4, 1, 1, Self.white, 0.9)
            pen.oval(-8, 2.1, 1.6, 1.6, Self.white, 0.85)
            pen.oval(0, 3.3, 2.1, 2.1, ruby)
            pen.oval(8, 2.1, 1.6, 1.6, Self.white, 0.85)
        }
    }

    private var cap: JellySprite {
        JellySprite(CGRect(x: -36, y: -20, width: 58, height: 33), pivot: CGPoint(x: 0, y: 5), placement: onHead) { pen in
            let dome = "M-20 3C-21 -21 21 -21 20 3Q0 9 -20 3Z"
            pen.linear(JellyPath.make(dome), from: CGPoint(x: -6, y: -16), to: CGPoint(x: 8, y: 6),
                       [(accent.light.mixed(accent.base, 0.55), 1, 0), (accent.base, 1, 0.5), (accent.dark.mixed(accent.base, 0.4), 1, 1)])
            pen.stroke("M-15 -5C-12 -12 -6 -15 1 -15", accent.light, 2.4)
            pen.stroke("M7 -14.500Q13 -7 12 4.500", accent.dark, 1.3, 0.55)
            pen.oval(0, -15.5, 2.4, 2.4, accent.dark)
            pen.fill("M-20 1C-31 1 -37 6 -33 10C-24 11 -9 14 8 7Q-6 7 -20 1Z", accent.dark)
            pen.fill("M-20 1C-30 1.200 -35 4.500 -33.500 7.500C-23 7.500 -9 10 8 6.500Q-6 7 -20 1Z", accent.light)
        }
    }

    private var bow: JellySprite {
        JellySprite(CGRect(x: -18, y: -14, width: 36, height: 25), pivot: .zero, placement: onSide) { pen in
            for side: CGFloat in [-1, 1] {
                let loop = JellyPath.make("M0 0C\(side * 5) -10 \(side * 15) -13 \(side * 16) -7C\(side * 17) -1 \(side * 16) 6 \(side * 13) 8C\(side * 9) 9 \(side * 4) 5 0 0Z")
                pen.linear(loop, from: CGPoint(x: 0, y: -11), to: CGPoint(x: 0, y: 9),
                           [(accent.light.mixed(accent.base, 0.6), 1, 0), (accent.base, 1, 0.45), (accent.dark.mixed(accent.base, 0.5), 1, 1)])
                pen.stroke("M\(side * 2) -0.500Q\(side * 8) -3 \(side * 12) -1", accent.dark, 1.7)
                pen.stroke("M\(side * 13) -7Q\(side * 10) -8.500 \(side * 7) -6", accent.light, 2)
            }
            pen.pill(-4.2, -4.7, 8.4, 9.4, 3.8, accent.dark)
            pen.pill(-2.7, -3.4, 3.4, 3.2, 1.6, accent.light)
        }
    }

    private var star: JellySprite {
        JellySprite(CGRect(x: -14, y: -14, width: 28, height: 27), pivot: .zero, placement: onSide) { pen in
            let shape = "M0 -10L3 -3.600L10 -2.800L4.900 2L6.200 9L0 5.500L-6.200 9L-4.900 2L-10 -2.800L-3 -3.600Z"
            pen.stroke(shape, JellyPalette.hex(0xF0960C), 5)
            pen.stroke(shape, JellyPalette.hex(0xFFE25A), 1.8)
            pen.fill(shape, JellyPalette.hex(0xFFE25A))
            pen.stroke("M-6 -1.800L-2 -2.300L0 -6.500", JellyPalette.hex(0xFFFBE0), 1.9)
        }
    }

    /// Halfway up the forehead, but always clear of the eyes.
    private var bandHeight: CGFloat { min((spec.hat.y + spec.eyes.y) / 2 - 2, spec.eyes.y - 18) }

    /// The headband itself is painted on the body, so it follows the outline exactly.
    func band(_ body: CGPath, _ pen: JellyPen) {
        func arc(_ dy: CGFloat) -> String { "M0 \(bandHeight + dy)Q50 \(bandHeight + dy + 9) 100 \(bandHeight + dy)" }
        pen.clipped(to: body) {
            pen.stroke(arc(0.4), accent.dark, 10.5)
            pen.stroke(arc(-0.6), accent.base, 8.4)
            pen.stroke(arc(-2.8), accent.light, 1.8, 0.85)
        }
    }

    private var knot: JellySprite {
        let x = spec.ears.right - (spec.eyes.y - bandHeight) * 0.28
        return JellySprite(CGRect(x: -6, y: -11, width: 27, height: 25), pivot: .zero, placement: .place(x, bandHeight + 2.5)) { pen in
            pen.fill("M0 0C6 -5 11 -4 17 -8L18 -1C12 1 7 3 0 2Z", accent.base)
            pen.fill("M0 1C6 1 10 5 16 6L13 11.500C8 9 4 7 -1 4Z", accent.dark)
            pen.oval(-0.5, 1, 4.4, 4.4, accent.dark)
            pen.oval(-0.8, 0.6, 3.8, 3.8, accent.base)
            pen.oval(-1.8, -0.6, 1.4, 1.4, accent.light)
        }
    }

    private var headphones: JellySprite {
        let left = spec.ears.left, right = spec.ears.right, ear = spec.eyes.y - 1, top = spec.hat.y - 9
        // A cubic peaks at a quarter of its ends plus three quarters of its handles.
        let handle = (top - 0.25 * (ear - 6)) / 0.75
        let band = "M\(left) \(ear - 6)C\(left - 1) \(handle) \(right + 1) \(handle) \(right) \(ear - 6)"
        return JellySprite(CGRect(x: left - 9, y: top - 5, width: right - left + 18, height: ear - top + 18),
                           pivot: CGPoint(x: (left + right) / 2, y: ear)) { pen in
            pen.stroke(band, accent.dark, 6.4)
            pen.stroke(band, accent.base, 3.6)
            for x in [left, right] {
                pen.pill(x - 7, ear - 11, 14, 22, 7, accent.dark)
                pen.pill(x - 5.6, ear - 10, 10.6, 18.8, 5.3, accent.base)
                pen.pill(x - 3.4, ear - 7.4, 2.9, 7.8, 1.45, accent.light)
            }
        }
    }

    /// Drawn around the point between the eyes, so it follows the gaze.
    var eyewear: JellySprite {
        let gap = spec.eyes.gap
        let left = (spec.ears.left - spec.eyes.x) / zoom + 2, right = (spec.ears.right - spec.eyes.x) / zoom - 2
        let isDark = look.accessory == .shades
        let frame = JellyPalette.hex(isDark ? 0x15131C : 0x2A2536)
        let area = CGRect(x: min(left, -gap - 13) - 2, y: -14, width: max(right, gap + 13) - min(left, -gap - 13) + 4, height: 28)
        return JellySprite(area, pivot: .zero, placement: onFace) { pen in
            guard wearsGlasses else { return }
            let lens = isDark ? 10.5 : min(11, gap - 1.6)
            pen.stroke("M\(min(left, -gap - lens)) -4L\(-gap - lens) -2.500M\(gap + lens) -2.500L\(max(right, gap + lens)) -4", frame, 2.8)
            if isDark { pen.stroke("M\(-gap - 8) -6H\(gap + 8)", frame, 4.2) }
            else { pen.stroke("M\(-gap + lens) -1Q0 -4.500 \(gap - lens) -1", frame, 2.6) }
            for x in [-gap, gap] {
                pen.at(x, 0) { isDark ? dark(frame, pen) : clear(lens, frame, pen) }
            }
        }
    }

    private func dark(_ frame: NSColor, _ pen: JellyPen) {
        let lens = "M-10.500 -6.500H10.500Q12 9.500 0.500 9.500Q-11.500 9.500 -10.500 -6.500Z"
        pen.stroke(lens, frame, 2.6)
        pen.linear(JellyPath.make(lens), from: CGPoint(x: 0, y: -7), to: CGPoint(x: 0, y: 10),
                   [(JellyPalette.hex(0x1B1824), 1, 0), (JellyPalette.hex(0x4A4460), 1, 1)])
        pen.stroke("M-6.500 -3L-3 4.200M-1.800 -3.500L-0.400 -0.600", Self.white, 2.3, 0.9)
    }

    private func clear(_ radius: CGFloat, _ frame: NSColor, _ pen: JellyPen) {
        pen.oval(0, 0, radius, radius, Self.white, 0.16)
        pen.stroke(CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2), transform: nil), frame, 2.7)
        pen.stroke("M\(radius * 0.35) \(-radius * 0.65)Q\(radius * 0.7) \(-radius * 0.35) \(radius * 0.68) 0", Self.white, 1.8, 0.9)
    }
}
