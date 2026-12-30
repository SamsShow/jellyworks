import AppKit

/// Draws the whole cast into one PNG, to check the drawings without opening a window.
enum JellySheet {
    private static let sizes: [CGFloat] = [28, 44, 72, 160]
    private static let gap: CGFloat = 26
    private static let ground = JellyPalette.hex(0x17161B)

    /// One block per size: colours, shapes, every accessory on every shape, moods, tools, ghosts.
    static func png(pixelsPerPoint: CGFloat = 2) -> Data {
        let blocks = sizes.map { size in rows.map { $0.map { cast in resized(cast, size) } } }
        let columns = CGFloat(rows.map(\.count).max() ?? 0)
        let width = columns * (sizes.last! + gap) + gap
        let height = zip(sizes, blocks).reduce(gap) { $0 + CGFloat($1.1.count) * ($1.0 + gap) }
        let context = CGContext(data: nil, width: Int(width * pixelsPerPoint), height: Int(height * pixelsPerPoint),
                                bitsPerComponent: 8, bytesPerRow: 0, space: JellySprite.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: pixelsPerPoint, y: pixelsPerPoint)
        context.setFillColor(ground.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        var y = height - gap
        for (size, block) in zip(sizes, blocks) {
            for row in block {
                y -= size
                for (column, pose) in row.enumerated() {
                    draw(pose, at: CGPoint(x: gap + CGFloat(column) * (size + gap), y: y), context, pixelsPerPoint)
                }
                y -= gap
            }
        }
        return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    }

    /// Draws one still jelly with its lower left corner at a point.
    static func draw(_ pose: JellyPose, at corner: CGPoint, _ context: CGContext, _ pixelsPerPoint: CGFloat) {
        let rig = JellyRig()
        rig.show(pose, seed: "sheet", pixelsPerPoint: pixelsPerPoint)
        context.saveGState()
        context.translateBy(x: corner.x, y: corner.y)
        rig.root.render(in: context)
        context.restoreGState()
    }

    private static let rows: [[JellyPose]] = {
        let shapes = JellyShape.allCases, colors = JellyColor.allCases, accessories = JellyAccessory.allCases
        func pose(_ index: Int, _ mood: JellyMood = .idle, _ prop: JellyProp = .none, ghost: Bool = false) -> JellyPose {
            JellyPose(look: JellyLook(color: colors[index % colors.count], shape: shapes[index % shapes.count],
                                      accessory: accessories[index % accessories.count]), mood: mood, prop: prop, isGhost: ghost)
        }
        let cast = colors.map { JellyPose(look: JellyLook(color: $0, shape: .gumdrop, accessory: .none)) }
        let wardrobe = shapes.enumerated().map { row, shape in
            accessories.enumerated().map { column, accessory in
                JellyPose(look: JellyLook(color: colors[(row * 3 + column) % colors.count], shape: shape, accessory: accessory))
            }
        }
        let moods = JellyMood.allCases.enumerated().map { pose($0 + 2, $1) }
        let work: [(JellyMood, JellyProp)] = [(.focused, .laptop), (.curious, .magnifier), (.focused, .wrench), (.happy, .pencil),
                                              (.focused, .clipboard), (.celebrate, .flag)]
        let tools = shapes.indices.map { row in
            work.enumerated().map { column, job in
                var pose = pose(row * 2 + column + 1, job.0, job.1)
                pose.look.shape = shapes[row]
                return pose
            }
        }
        return [cast] + wardrobe + [moods] + tools + [(0..<10).map { pose($0, ghost: true) }]
    }()

    private static func resized(_ pose: JellyPose, _ size: CGFloat) -> JellyPose {
        var pose = pose
        pose.size = size
        return pose
    }
}
