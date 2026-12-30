import QuartzCore

// Every loop a jelly plays, as data. The rig turns these into Core Animation keyframes
// that run in the render server. Lengths are in the 100 by 100 box with y pointing down,
// angles are clockwise degrees, times are seconds.

enum JellyEase {
    case linear, inOut, launch, fall, soft

    var function: CAMediaTimingFunction {
        switch self {
        case .linear: CAMediaTimingFunction(name: .linear)
        case .inOut: CAMediaTimingFunction(name: .easeInEaseOut)
        case .launch: CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.4, 1)
        case .fall: CAMediaTimingFunction(controlPoints: 0.6, 0, 0.8, 0.5)
        case .soft: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        }
    }
}

struct JellyBeat {
    var at: Double
    var x = 0.0, y = 0.0
    var sx = 1.0, sy = 1.0
    var turn = 0.0
    var alpha: Double?
    /// How the loop travels from this beat to the next.
    var ease = JellyEase.inOut

    func transform(unit: CGFloat) -> CATransform3D {
        var t = CATransform3DMakeTranslation(x * unit, -y * unit, 0)
        t = CATransform3DRotate(t, -turn * .pi / 180, 0, 0, 1)
        return CATransform3DScale(t, sx, sy, 1)
    }
}

struct JellyLoop {
    let length: Double
    let beats: [JellyBeat]
    /// Plays forwards, then backwards.
    var swings = false

    static func swing(_ length: Double, from: JellyBeat, to: JellyBeat) -> JellyLoop {
        var end = to
        end.at = length
        return JellyLoop(length: length, beats: [from, end], swings: true)
    }

    /// One animation for the movement, and one for the opacity if any beat sets it.
    func animations(unit: CGFloat, begin: CFTimeInterval) -> [CAKeyframeAnimation] {
        let move = CAKeyframeAnimation(keyPath: "transform")
        move.values = beats.map { NSValue(caTransform3D: $0.transform(unit: unit)) }
        move.isAdditive = true
        guard beats.contains(where: { $0.alpha != nil }) else { return [prepare(move, begin)] }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = beats.map { $0.alpha ?? 1 }
        return [prepare(move, begin), prepare(fade, begin)]
    }

    private func prepare(_ animation: CAKeyframeAnimation, _ begin: CFTimeInterval) -> CAKeyframeAnimation {
        animation.keyTimes = beats.map { NSNumber(value: $0.at / length) }
        animation.timingFunctions = beats.dropLast().map(\.ease.function)
        animation.duration = length
        animation.autoreverses = swings
        animation.repeatCount = .infinity
        animation.beginTime = begin
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        // Slow loops look the same at half the rate and cost the window server half as much.
        let rate: Float = length < 1.2 ? 60 : 30
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        return animation
    }
}

/// Which layer of the rig a loop drives.
enum JellySlot: Hashable {
    /// Carries the whole character. Turns and squashes around the feet.
    case puppet
    case shadow, feet, body, gloss, hat, face, eyes, mouth, eyewear
    case extra(JellyPart)
}

struct JellyCue {
    let slot: JellySlot
    let loop: JellyLoop
    /// Seconds behind the rest, for follow-through.
    var lag = 0.0

    init(_ slot: JellySlot, _ loop: JellyLoop, lag: Double = 0) {
        self.slot = slot
        self.loop = loop
        self.lag = lag
    }
}

/// Loop lengths and a starting point drawn from a seed, so no two jellies blink or hop together.
struct JellyRhythm {
    let phase, blink, glance, hop, breath: Double

    init(seed: String) {
        // FNV-1a, because Swift's own hashes change on every launch.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        func draw() -> Double {
            hash ^= hash >> 33
            hash = hash &* 0xFF51_AFD7_ED55_8CCD
            hash ^= hash >> 29
            return Double(hash >> 11) / Double(1 << 53)
        }
        phase = draw() * 40
        blink = 5.8 + draw() * 3.4
        glance = 8 + draw() * 5
        hop = 9 + draw() * 6
        breath = 1.5 + draw() * 0.5
    }
}

enum JellyMotion {
    static func cues(for pose: JellyPose, _ rhythm: JellyRhythm) -> [JellyCue] {
        common(pose, rhythm) + mood(pose, rhythm) + tool(pose, rhythm)
    }

    // MARK: In every mood

    private static func common(_ pose: JellyPose, _ rhythm: JellyRhythm) -> [JellyCue] {
        // Width times height stays close to 1, so the jelly never seems to gain or lose any.
        let breath: JellyLoop = pose.mood == .sleepy
            ? .swing(2.2, from: JellyBeat(at: 0, sx: 1.055, sy: 0.94), to: JellyBeat(at: 0, sx: 0.98, sy: 1.025))
            : .swing(rhythm.breath, from: JellyBeat(at: 0, sx: 1.02, sy: 0.98), to: JellyBeat(at: 0, sx: 0.982, sy: 1.02))
        var cues = [
            JellyCue(.puppet, breath),
            JellyCue(.gloss, .swing(rhythm.breath * 1.3, from: JellyBeat(at: 0, x: -0.9, y: 0.7, sx: 0.985, sy: 1.02),
                                    to: JellyBeat(at: 0, x: 0.9, y: -0.9, sx: 1.015, sy: 0.985)), lag: 0.25),
        ]
        if pose.eyesOpen { cues.append(JellyCue(.eyes, blinks(rhythm.blink))) }
        switch pose.look.accessory {
        case .sprout:
            cues.append(JellyCue(.hat, .swing(2.3, from: JellyBeat(at: 0, turn: -8), to: JellyBeat(at: 0, turn: 8))))
        case .antenna:
            cues.append(JellyCue(.hat, .swing(1.3, from: JellyBeat(at: 0, turn: -9), to: JellyBeat(at: 0, turn: 9))))
        case .headband:
            cues.append(JellyCue(.hat, .swing(1.1, from: JellyBeat(at: 0, turn: -8), to: JellyBeat(at: 0, sx: 0.92, turn: 10))))
        case .headphones where pose.mood == .focused:
            cues.append(JellyCue(.hat, .swing(0.28, from: JellyBeat(at: 0), to: JellyBeat(at: 0, sx: 1.025, sy: 1.02))))
        default:
            cues.append(JellyCue(.hat, .swing(rhythm.breath, from: JellyBeat(at: 0, y: 0.4), to: JellyBeat(at: 0, y: -1, turn: 1.2)), lag: 0.18))
        }
        return cues
    }

    private static func blinks(_ length: Double) -> JellyLoop {
        let starts = [length * 0.18, length * 0.51, length * 0.51 + 0.24, length * 0.86]
        let blinks = starts.flatMap { start in
            [JellyBeat(at: start), JellyBeat(at: start + 0.06, sx: 1.06, sy: 0.08), JellyBeat(at: start + 0.17)]
        }
        return JellyLoop(length: length, beats: [JellyBeat(at: 0)] + blinks + [JellyBeat(at: length)])
    }

    // MARK: Moods

    private static func mood(_ pose: JellyPose, _ rhythm: JellyRhythm) -> [JellyCue] {
        switch pose.mood {
        case .idle: idle(pose, rhythm)
        case .sleepy: [JellyCue(.mouth, .swing(2.2, from: JellyBeat(at: 0, sx: 0.7, sy: 0.5), to: JellyBeat(at: 0, sx: 1.2, sy: 1.25)))]
            + [0, 1].map { JellyCue(.extra(.zed($0)), drift, lag: Double($0) * 2.2) }
        case .happy: [
            JellyCue(.puppet, .swing(0.34, from: JellyBeat(at: 0, sx: 1.06, sy: 0.94), to: JellyBeat(at: 0, y: -5, sx: 0.965, sy: 1.045))),
            JellyCue(.hat, .swing(0.34, from: JellyBeat(at: 0, y: 1), to: JellyBeat(at: 0, y: -3, turn: 2.5)), lag: 0.09),
            // Little legs paddling in the air.
            JellyCue(.feet, .swing(0.19, from: JellyBeat(at: 0, turn: -7), to: JellyBeat(at: 0, turn: 7))),
        ]
        case .focused: [
            JellyCue(.puppet, .swing(0.46, from: JellyBeat(at: 0, sx: 1.012, sy: 0.988, turn: -0.7),
                                     to: JellyBeat(at: 0, y: -0.8, sx: 0.99, sy: 1.012, turn: 0.7))),
            JellyCue(.eyes, reading),
        ]
        case .curious: [JellyCue(.puppet, .swing(1.9, from: JellyBeat(at: 0, turn: -4), to: JellyBeat(at: 0, y: -1, turn: 3)))]
        case .worried: [
            JellyCue(.puppet, .swing(0.75, from: JellyBeat(at: 0, x: -1.6, turn: -2.6), to: JellyBeat(at: 0, x: 1.6, turn: 2.6))),
            JellyCue(.extra(.question), .swing(0.9, from: JellyBeat(at: 0), to: JellyBeat(at: 0, y: -2.6, turn: 5))),
        ]
        case .celebrate: celebrate(pose)
        }
    }

    private static func idle(_ pose: JellyPose, _ rhythm: JellyRhythm) -> [JellyCue] {
        let length = rhythm.hop, start = length - 1
        let hop = JellyLoop(length: length, beats: [
            JellyBeat(at: 0), JellyBeat(at: start, ease: .launch),
            JellyBeat(at: start + 0.15, sx: 1.12, sy: 0.86, ease: .launch),
            JellyBeat(at: start + 0.36, y: -11, sx: 0.94, sy: 1.09, ease: .fall),
            JellyBeat(at: start + 0.53, sx: 1.11, sy: 0.88),
            JellyBeat(at: start + 0.70, sx: 0.965, sy: 1.045),
            JellyBeat(at: start + 0.85, sx: 1.015, sy: 0.985),
            JellyBeat(at: length),
        ])
        let hat = JellyLoop(length: length, beats: [
            JellyBeat(at: 0), JellyBeat(at: start + 0.2, ease: .launch),
            JellyBeat(at: start + 0.42, y: -7, turn: 6, ease: .fall),
            JellyBeat(at: start + 0.58, y: 1.4, turn: -2),
            JellyBeat(at: start + 0.74, y: -1.6, turn: 1),
            JellyBeat(at: length),
        ])
        let shadow = JellyLoop(length: length, beats: [
            JellyBeat(at: 0), JellyBeat(at: start + 0.15, sx: 1.06), JellyBeat(at: start + 0.36, sx: 0.78),
            JellyBeat(at: start + 0.53, sx: 1.06), JellyBeat(at: length),
        ])
        let lean = JellyLoop.swing(rhythm.breath * 2.3, from: JellyBeat(at: 0, turn: -1.2), to: JellyBeat(at: 0, turn: 1.2))
        return [
            JellyCue(.puppet, lean), JellyCue(.puppet, hop), JellyCue(.hat, hat), JellyCue(.shadow, shadow),
            // The face turns a little less than the eyes, which reads as a turning head.
            JellyCue(.face, glance(rhythm.glance, by: 0.5)), JellyCue(.eyes, glance(rhythm.glance, by: 0.8)),
        ]
    }

    private static func glance(_ length: Double, by amount: Double) -> JellyLoop {
        let left = (x: -3.4 * amount, y: 0.4 * amount), up = (x: 2.8 * amount, y: -1.2 * amount), right = (x: 3.4 * amount, y: 0.8 * amount)
        let moves: [(Double, (x: Double, y: Double))] = [
            (0, (0, 0)), (0.14, (0, 0)), (0.17, left), (0.28, left), (0.31, up), (0.37, up), (0.40, (0, 0)),
            (0.58, (0, 0)), (0.61, right), (0.78, right), (0.82, (0, 0)), (1, (0, 0)),
        ]
        return JellyLoop(length: length, beats: moves.map { JellyBeat(at: $0.0 * length, x: $0.1.x, y: $0.1.y, ease: .soft) })
    }

    /// Along the line in small steps, then back to its start.
    private static let reading = JellyLoop(length: 2.6, beats: [
        JellyBeat(at: 0, x: -1.4), JellyBeat(at: 0.45, x: -1.4, ease: .soft), JellyBeat(at: 0.7, x: 0, ease: .soft),
        JellyBeat(at: 1.15, x: 0, ease: .soft), JellyBeat(at: 1.4, x: 1.5, ease: .soft), JellyBeat(at: 2.3, x: 1.5, ease: .soft),
        JellyBeat(at: 2.6, x: -1.4),
    ])

    private static let drift = JellyLoop(length: 4.4, beats: [
        JellyBeat(at: 0, x: -3, y: 5, sx: 0.5, sy: 0.5, alpha: 0), JellyBeat(at: 0.8, x: 0, y: 0, sx: 0.75, sy: 0.75, alpha: 0.95),
        JellyBeat(at: 2.6, x: 5, y: -10, turn: 9, alpha: 0.8), JellyBeat(at: 4.4, x: 1, y: -22, sx: 1.15, sy: 1.15, turn: -6, alpha: 0),
    ])

    private static func celebrate(_ pose: JellyPose) -> [JellyCue] {
        let length = 0.78
        let leap = JellyLoop(length: length, beats: [
            JellyBeat(at: 0, sx: 1.13, sy: 0.85, ease: .launch), JellyBeat(at: 0.12, sx: 0.93, sy: 1.1, ease: .launch),
            JellyBeat(at: 0.37, y: -16, sx: 1.01, sy: 0.99, ease: .fall), JellyBeat(at: 0.65, sx: 0.95, sy: 1.07, ease: .launch),
            JellyBeat(at: length, sx: 1.13, sy: 0.85),
        ])
        let shadow = JellyLoop(length: length, beats: [
            JellyBeat(at: 0, alpha: 1), JellyBeat(at: 0.12, alpha: 1), JellyBeat(at: 0.37, sx: 0.7, alpha: 0.45),
            JellyBeat(at: 0.65, alpha: 1), JellyBeat(at: length, alpha: 1),
        ])
        let hat = JellyLoop(length: length, beats: [
            JellyBeat(at: 0), JellyBeat(at: 0.16, ease: .launch), JellyBeat(at: 0.45, y: -6, turn: 6, ease: .fall),
            JellyBeat(at: 0.69, y: 1.5), JellyBeat(at: length),
        ])
        func wave(_ turn: Double) -> JellyLoop { .swing(0.39, from: JellyBeat(at: 0, turn: -turn), to: JellyBeat(at: 0, turn: turn)) }
        let right: JellyPart = pose.prop == .flag ? .pole : .armRight
        return [
            JellyCue(.puppet, leap), JellyCue(.shadow, shadow), JellyCue(.hat, hat, lag: 0.07),
            JellyCue(.extra(.armLeft), wave(-13)), JellyCue(.extra(right), wave(pose.prop == .flag ? 9 : 13)),
        ]
    }

    // MARK: Tools

    private static func tool(_ pose: JellyPose, _ rhythm: JellyRhythm) -> [JellyCue] {
        switch pose.prop {
        case .flag: return [JellyCue(.extra(.cloth), .swing(0.42, from: JellyBeat(at: 0, turn: -5), to: JellyBeat(at: 0, sx: 0.9, sy: 1.04, turn: 6)))]
        case .magnifier where pose.isLookingThroughGlass:
            // The eye behind the glass drifts the other way, as it would through a lens.
            return [JellyCue(.extra(.magnifier), .swing(1.9, from: JellyBeat(at: 0, x: -3, y: 1, turn: -3), to: JellyBeat(at: 0, x: 4, y: -2, turn: 4))),
                    JellyCue(.extra(.lens), .swing(1.9, from: JellyBeat(at: 0, x: 3, y: -0.8), to: JellyBeat(at: 0, x: -3, y: 1.4))),
                    JellyCue(.extra(.lens), blinks(rhythm.blink))]
        default: break
        }
        guard pose.mood == .focused || pose.prop == .pencil else { return [] }
        switch pose.prop {
        case .laptop:
            let left = JellyLoop(length: 0.72, beats: taps([0.09, 0.27, 0.62], side: -1, length: 0.72))
            let right = JellyLoop(length: 0.9, beats: taps([0.18, 0.40, 0.55, 0.80], side: 1, length: 0.9))
            return [JellyCue(.extra(.pawLeft), left), JellyCue(.extra(.pawRight), right),
                    JellyCue(.extra(.light), flicker), JellyCue(.extra(.laptop), .swing(0.18, from: JellyBeat(at: 0), to: JellyBeat(at: 0, y: 0.4))),
                    JellyCue(.extra(.glyph(0)), rise), JellyCue(.extra(.glyph(1)), rise, lag: 1.3)]
        case .wrench:
            return [JellyCue(.extra(.wrench), JellyLoop(length: 1.15, beats: [
                JellyBeat(at: 0, turn: -21), JellyBeat(at: 0.14, turn: -23), JellyBeat(at: 0.52, turn: 21, ease: .linear),
                JellyBeat(at: 0.66, turn: 20), JellyBeat(at: 1.15, turn: -21),
            ])), JellyCue(.extra(.nut), JellyLoop(length: 1.15, beats: [
                JellyBeat(at: 0), JellyBeat(at: 0.14), JellyBeat(at: 0.52, turn: 44), JellyBeat(at: 1.15, turn: 60),
            ]))]
        case .pencil:
            return [JellyCue(.extra(.pencil), scribble), JellyCue(.extra(.scrawl(0)), written(at: 0.2)), JellyCue(.extra(.scrawl(1)), written(at: 1.1))]
        case .clipboard:
            return [JellyCue(.extra(.clipboard), .swing(1.33, from: JellyBeat(at: 0, turn: -2), to: JellyBeat(at: 0, y: -1.5, turn: 2)))]
                + (0..<3).map { JellyCue(.extra(.tick($0)), ticking(at: 0.5 + Double($0) * 1.05)) }
        case .none, .magnifier, .flag: return []
        }
    }

    /// Quick uneven key presses, up between them.
    private static func taps(_ times: [Double], side: Double, length: Double) -> [JellyBeat] {
        let up = JellyBeat(at: 0, y: -4.6, turn: 7 * side)
        var beats = [up]
        for time in times {
            beats.append(JellyBeat(at: time, y: 1))
            if time + 0.09 < length { beats.append(JellyBeat(at: time + 0.09, y: up.y, turn: up.turn)) }
        }
        beats.append(JellyBeat(at: length, y: up.y, turn: up.turn))
        return beats
    }

    private static let flicker = JellyLoop(length: 2.7, beats: [
        (0, 0.5), (0.32, 0.72), (0.6, 0.5), (0.63, 0.28), (0.68, 0.5), (1.27, 0.75), (1.57, 0.5), (1.62, 0.26), (1.7, 0.55), (2.7, 0.5),
    ].map { JellyBeat(at: $0.0, alpha: $0.1, ease: .linear) })

    private static let rise = JellyLoop(length: 2.6, beats: [
        JellyBeat(at: 0, y: 8, sx: 0.55, sy: 0.55, turn: -8, alpha: 0), JellyBeat(at: 0.5, y: 1, sx: 0.8, sy: 0.8, turn: -5, alpha: 1),
        JellyBeat(at: 1.7, y: -13, turn: 4, alpha: 0.85), JellyBeat(at: 2.6, y: -23, turn: 8, alpha: 0),
    ])

    private static let scribble: JellyLoop = {
        let points: [(Double, Double)] = [(-15, -3), (-12, -6), (-9, -3), (-6, -6), (-3, -3), (1, -5), (-15, 3), (-12, 0), (-9, 3), (-6, 0), (-3, 3), (-15, -3)]
        return JellyLoop(length: 1.8, beats: points.enumerated().map { index, point in
            JellyBeat(at: 1.8 * Double(index) / Double(points.count - 1), x: point.0, y: point.1, ease: .linear)
        })
    }()

    private static func written(at time: Double) -> JellyLoop {
        JellyLoop(length: 3.6, beats: [
            JellyBeat(at: 0, alpha: 0), JellyBeat(at: time, alpha: 0), JellyBeat(at: time + 0.6, alpha: 1),
            JellyBeat(at: 3.2, alpha: 1), JellyBeat(at: 3.6, alpha: 0),
        ])
    }

    private static func ticking(at time: Double) -> JellyLoop {
        JellyLoop(length: 4.2, beats: [
            JellyBeat(at: 0, sx: 0.1, sy: 0.1, alpha: 0), JellyBeat(at: time, sx: 0.1, sy: 0.1, alpha: 0, ease: .launch),
            JellyBeat(at: time + 0.16, sx: 1.35, sy: 1.35, alpha: 1), JellyBeat(at: time + 0.32, alpha: 1),
            JellyBeat(at: 3.8, alpha: 1), JellyBeat(at: 4.2, alpha: 0),
        ])
    }
}
