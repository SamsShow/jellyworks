import AppKit

// What a jelly holds, and the little arms that hold it.

extension JellyArt {
    func paw(_ x: CGFloat, _ y: CGFloat, _ pen: JellyPen) {
        pen.at(x, y) {
            pen.oval(0, 0, 7, 6.2, colors.dark)
            pen.oval(0, -0.4, 5.9, 5.1, colors.base)
            pen.oval(-1.5, -2.2, 2.8, 1.6, colors.light)
        }
    }

    /// An arm in the air, from the shoulder up. It grows from behind the body.
    func arm(_ side: CGFloat) -> JellySprite {
        let shoulder = side < 0 ? spec.arms.left + 4 : spec.arms.right - 4
        return JellySprite(CGRect(x: side < 0 ? -17 : -8, y: -23, width: 25, height: 31), pivot: .zero,
                           placement: .place(shoulder, spec.arms.y - 4)) { reach(side, $0) }
    }

    private func reach(_ side: CGFloat, _ pen: JellyPen) {
        let path = "M0 0Q\(side * 9) -3 \(side * 9) -13"
        pen.stroke(path, colors.dark, 12)
        pen.stroke(path, colors.base, 9.4)
        pen.oval(side * 9 - 1.6, -15, 1.9, 1.9, colors.light)
    }

    // MARK: Laptop

    private var laptopX: CGFloat { max(spec.eyes.x, 47) }

    /// Screen light on the belly.
    var light: JellySprite {
        JellySprite(CGRect(x: -26, y: -11, width: 52, height: 22), pivot: .zero, placement: .place(laptopX, 76)) { pen in
            let glow = JellyPalette.hex(0xEAF6FF)
            pen.radial(0, 0, 26, 11, [(glow, 0.95, 0), (glow, 0.5, 0.5), (glow, 0, 1)])
        }
    }

    var laptop: JellySprite {
        JellySprite(CGRect(x: -29, y: -23, width: 58, height: 27), pivot: .zero, placement: .place(laptopX, 95)) { pen in
            let lid = JellyPath.make("M-20.800 -1L-22.200 -17.200Q-22.200 -19 -20.500 -19H20.500Q22.200 -19 22.200 -17.200L20.800 -1Z")
            pen.stroke(lid, JellyPalette.hex(0xA6ACC2), 2.6)
            pen.linear(lid, from: CGPoint(x: -14, y: -19), to: CGPoint(x: 12, y: 0),
                       [(JellyPalette.hex(0x7C839D), 1, 0), (JellyPalette.hex(0x565C75), 1, 0.55), (JellyPalette.hex(0x454A60), 1, 1)])
            pen.radial(0, -9.5, 11, 9, [(colors.glow, 0.5, 0), (colors.glow, 0, 1)])
            pen.fill("M0 -15C4.200 -15 5.400 -10.300 5.400 -8.200Q5.400 -5.500 2.900 -5.500H-2.900Q-5.400 -5.500 -5.400 -8.200C-5.400 -10.300 -4.200 -15 0 -15Z", colors.glow)
            pen.oval(-1.7, -11.2, 1, 1.5, Self.white, 0.9)
            pen.pill(-27, -2, 54, 5, 2.5, JellyPalette.hex(0xC6CCDD))
            pen.pill(-27, 0.6, 54, 2.4, 1.2, JellyPalette.hex(0x767C93))
        }
    }

    func typingPaw(_ side: CGFloat) -> JellySprite {
        JellySprite(CGRect(x: -8, y: -7, width: 16, height: 14), pivot: CGPoint(x: side * 7, y: 0),
                    placement: .place(laptopX + side * 25, 88)) { paw(0, 0, $0) }
    }

    /// Bits of code that float up while typing. Lines, not text, so they stay crisp and need no font.
    func glyph(_ index: Int) -> JellySprite {
        let shapes = ["M-4 -6Q-7 -6 -7 -3V-1.500Q-7 0 -9 0Q-7 0 -7 1.500V3Q-7 6 -4 6M4 -6Q7 -6 7 -3V-1.500Q7 0 9 0Q7 0 7 1.500V3Q7 6 4 6",
                      "M-5 -4.500L-9.500 0L-5 4.500M5 -4.500L9.500 0L5 4.500M1.800 -6L-1.800 6"]
        let spots = [(-30.0, -2.0), (-6.0, -10.0)]
        return JellySprite(CGRect(x: -12, y: -9, width: 24, height: 18), pivot: .zero,
                           placement: .place(spec.hat.x + spots[index].0, spec.hat.y + spots[index].1)) { pen in
            pen.stroke(shapes[index], colors.glow, 2.4)
        }
    }

    // MARK: Magnifier

    /// The enlarged face of a small jelly needs a larger glass.
    var glassScale: CGFloat { isSmall ? 1.2 : 1 }

    var magnifier: JellySprite {
        JellySprite(CGRect(x: -27, y: -18, width: 45, height: 45), pivot: CGPoint(x: -17, y: 18.5),
                    placement: .place(spec.eyes.x - spec.eyes.gap * zoom, spec.eyes.y, scale: glassScale)) { pen in
            pen.stroke("M-10 11L-19 21", JellyPalette.hex(0x7A4A24), 6.8)
            pen.stroke("M-10.500 10.500L-18 19", JellyPalette.hex(0xC98545), 3.4)
            pen.oval(0, 0, 14.5, 14.5, colors.light)
            pen.radial(3, 4, 14, 14, [(Self.white, 0.55, 0), (Self.white, 0, 1)])
            let ring = CGPath(ellipseIn: CGRect(x: -14.5, y: -14.5, width: 29, height: 29), transform: nil)
            pen.stroke(ring, JellyPalette.hex(0xA8691C), 4.8)
            pen.stroke(ring, JellyPalette.hex(0xFFD271), 2.7)
            pen.stroke("M-10 -4Q-8 -9.300 -3 -10.800", Self.white, 2.3, 0.95)
            paw(-17, 18.5, pen)
        }
    }

    // MARK: Wrench

    private var atNut: CGAffineTransform { .place(max(spec.arms.left, 12), 81) }

    var nut: JellySprite {
        JellySprite(CGRect(x: -8, y: -8, width: 16, height: 16), pivot: .zero, placement: atNut) { pen in
            let shape = "M0 -6.500L5.600 -3.200V3.200L0 6.500L-5.600 3.200V-3.200Z"
            pen.stroke(shape, JellyPalette.hex(0xB97A12), 3.2)
            pen.fill(shape, JellyPalette.hex(0xFFCF55))
            pen.oval(0, 0, 2.3, 2.3, JellyPalette.hex(0x8A560A))
        }
    }

    var wrench: JellySprite {
        JellySprite(CGRect(x: -13, y: -49, width: 26, height: 58), pivot: .zero,
                    placement: CGAffineTransform(rotationAngle: -24 * .pi / 180).concatenating(atNut)) { pen in
            let steel = JellyPalette.hex(0x7D869D), bright = JellyPalette.hex(0xD6DDEB)
            let jaw = CGMutablePath()
            jaw.addArc(center: CGPoint(x: 0, y: -1.6), radius: 8.8, startAngle: 148 * .pi / 180, endAngle: 392 * .pi / 180, clockwise: false)
            pen.stroke("M0 -12V-42", steel, 8.4)
            pen.stroke(jaw, steel, 6.6)
            pen.stroke("M0 -12V-42", bright, 4.8)
            pen.stroke(jaw, bright, 3.8)
            pen.stroke("M-0.900 -14V-41", Self.white, 1.4, 0.8)
            pen.oval(0, -41.5, 1.7, 1.7, steel)
            paw(0, -30, pen)
        }
    }

    // MARK: Pencil and pad

    private var onPad: CGAffineTransform { .place(max(spec.eyes.x - 12, 32), 91) }

    var pad: JellySprite {
        JellySprite(CGRect(x: -22, y: -14, width: 44, height: 23), pivot: .zero, placement: onPad) { pen in
            pen.pill(-20, -10, 40, 17, 3.5, JellyPalette.hex(0xC9B893))
            pen.pill(-20, -12.5, 40, 17.5, 3.5, JellyPalette.hex(0xFFF8E8))
        }
    }

    func scrawl(_ line: Int) -> JellySprite {
        JellySprite(CGRect(x: -16, y: line == 0 ? -10 : -4, width: 23, height: 6), pivot: .zero, placement: onPad) { pen in
            pen.stroke(line == 0 ? "M-14 -7Q-11 -9.500 -8 -7T-2 -7T4 -7" : "M-14 -1Q-11 -3.500 -8 -1T-2 -1", JellyPalette.hex(0x8A83A0), 2)
        }
    }

    var pencil: JellySprite {
        let tilt = CGAffineTransform.place(3, -3, turn: 52).concatenating(onPad)
        return JellySprite(CGRect(x: -9, y: -47, width: 18, height: 48), pivot: .zero, placement: tilt) { pen in
            pen.fill("M0 0L-3.800 -8H3.800Z", JellyPalette.hex(0xFFE3BD))
            pen.fill("M0 0L-1.400 -2.900H1.400Z", colors.ink)
            pen.pill(-3.8, -37, 7.6, 29.7, 0.6, JellyPalette.hex(0xFFB52E))
            pen.pill(-3.8, -37, 2.6, 29.7, 0.6, JellyPalette.hex(0xFFDC7D))
            pen.pill(-3.8, -45.5, 7.6, 7, 2.8, JellyPalette.hex(0xFF8FA0))
            pen.pill(-3.8, -40.5, 7.6, 4, 0.6, JellyPalette.hex(0xC3C9D8))
            paw(0, -14, pen)
        }
    }

    // MARK: Clipboard

    private var onBoard: CGAffineTransform { .place(spec.arms.left + 6, 81, turn: -9, scale: 0.84) }
    private func row(_ index: Int) -> CGFloat { [-7, 1, 9][index] }

    var clipboard: JellySprite {
        JellySprite(CGRect(x: -22, y: -22, width: 44, height: 41), pivot: .zero, placement: onBoard) { pen in
            pen.pill(-14, -17, 28, 34, 4, JellyPalette.hex(0xA4683A))
            pen.pill(-11.5, -13, 23, 27.5, 2, JellyPalette.hex(0xFFFAF0))
            pen.pill(-6, -20, 12, 7, 2.5, JellyPalette.hex(0xC3C9D8))
            pen.pill(-3, -18.5, 6, 2.4, 1.2, accent.base)
            for index in 0..<3 { pen.stroke("M0 \(row(index))H8", JellyPalette.hex(0xBEB6CC), 2.5) }
            paw(-14, 7, pen)
            paw(14, 9, pen)
        }
    }

    func tick(_ index: Int) -> JellySprite {
        JellySprite(CGRect(x: -11, y: row(index) - 5, width: 11, height: 10), pivot: CGPoint(x: -6, y: row(index)), placement: onBoard) { pen in
            pen.at(0, row(index)) { pen.stroke("M-8.500 0L-6.500 2.200L-3 -2.600", JellyPalette.hex(0x27A86C), 2.8) }
        }
    }

    // MARK: Flag

    /// Leans in, so that the cloth stays inside the card behind it while it waves.
    private var atFlag: CGAffineTransform { .place(spec.arms.right - 4, spec.arms.y - 4, turn: -8) }

    /// The arm and the pole in one piece. The cloth hangs from it as a separate layer.
    var pole: JellySprite {
        JellySprite(CGRect(x: -8, y: -56, width: 25, height: 64), pivot: .zero, placement: atFlag) { pen in
            pen.stroke("M9 -7V-48", JellyPalette.hex(0xE8DCC4), 3.2)
            pen.oval(9, -50, 3, 3, JellyPalette.hex(0xFFD45C))
            reach(1, pen)
        }
    }

    var cloth: JellySprite {
        JellySprite(CGRect(x: -1, y: -5, width: 29, height: 27), pivot: CGPoint(x: 0, y: 8.5),
                    placement: CGAffineTransform.place(10, -47, scale: 0.86).concatenating(atFlag)) { pen in
            pen.fill("M0 0Q7 -4 13 0T26 -1L22 8L26 17Q19 21 13 17T0 17Z", accent.base)
            pen.fill("M13 0Q19 3.500 26 -1L22 8L26 17Q19 21 13 17Z", accent.dark, 0.4)
            pen.stroke("M6 8.500L9.500 12L16 4.500", look.color == .cherry ? colors.base : Self.white, 3)
        }
    }
}
