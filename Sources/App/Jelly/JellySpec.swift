import CoreGraphics

/// The outline of a body and the points everything else hangs on.
/// Drawn in a 100 by 100 box with y pointing down. Feet stand on y = 95.
struct JellySpec {
    let body: String
    /// Highest point, where stems grow from.
    let tip: CGPoint
    /// Where a hat brim rests. `half` is half the head width at that height.
    let hat: (x: CGFloat, y: CGFloat, half: CGFloat, tilt: CGFloat)
    /// Side of the head, for a bow or a hair clip.
    let clip: (x: CGFloat, y: CGFloat, tilt: CGFloat)
    /// Point between the eyes. `gap` is the distance from it to each eye.
    let eyes: (x: CGFloat, y: CGFloat, gap: CGFloat)
    /// Body edges at eye height.
    let ears: (left: CGFloat, right: CGFloat)
    /// Body edges at arm height.
    let arms: (left: CGFloat, right: CGFloat, y: CGFloat)
    let feet: (left: CGFloat, right: CGFloat)
    /// Centre of the main highlight.
    let shine: (x: CGFloat, y: CGFloat, tilt: CGFloat)

    static func of(_ shape: JellyShape) -> JellySpec {
        switch shape {
        case .gumdrop: gumdrop
        case .bun: bun
        case .drop: drop
        case .cube: cube
        case .bean: bean
        }
    }

    private static let gumdrop = JellySpec(
        body: "M50 21C70 21 79 37 84 57C88.5 77 85 89 68 89H32C15 89 11.5 77 16 57C21 37 30 21 50 21Z",
        tip: CGPoint(x: 50, y: 21), hat: (49, 29, 20, -6), clip: (71, 34, 24),
        eyes: (50, 60, 14.5), ears: (15.5, 84.5), arms: (14, 86, 74), feet: (35, 65), shine: (35, 36.5, -52))

    private static let bun = JellySpec(
        body: "M50 34C77 34 95 50 95 69C95 83 85 89 69 89H31C15 89 5 83 5 69C5 50 23 34 50 34Z",
        tip: CGPoint(x: 50, y: 34), hat: (48, 39, 20, -5), clip: (76, 42, 28),
        eyes: (50, 64, 16), ears: (5.5, 94.5), arms: (6.5, 93.5, 77), feet: (32, 68), shine: (26, 47, -33))

    private static let drop = JellySpec(
        body: "M60 10C57 26 84 40 84 63C84 80 70 89.5 50 89.5C30 89.5 16 80 16 63C16 40 46 38 53 13C54.5 8 60.5 6 60 10Z",
        tip: CGPoint(x: 57, y: 10), hat: (52, 36, 17, -4), clip: (74, 43, 36),
        eyes: (50, 64, 14), ears: (16, 84), arms: (18, 82, 75), feet: (38, 62), shine: (32.5, 47, -46))

    private static let cube = JellySpec(
        body: "M35 25Q50 23.5 65 25C78 25.5 83 31 83.5 43Q85 57 83.5 71C83 84 78 88.5 65 89H35C22 88.5 17 84 16.5 71Q15 57 16.5 43C17 31 22 25.5 35 25Z",
        tip: CGPoint(x: 50, y: 24.5), hat: (49, 28, 20, -5), clip: (74, 30, 18),
        eyes: (50, 58, 14.5), ears: (16, 84), arms: (16.5, 83.5, 74), feet: (34, 66), shine: (28.5, 36, -42))

    private static let bean = JellySpec(
        body: "M38 13C56 8 69 18 69 33C69 44 73 48 78 58C85 74 74 89.5 55 89.5C34 89.5 19 74 17.5 49C16.5 29 23 17 38 13Z",
        tip: CGPoint(x: 44, y: 11.5), hat: (43, 18, 18, -11), clip: (62, 21, 26),
        eyes: (43, 45, 12.5), ears: (17.5, 70), arms: (24, 81, 72), feet: (42, 67), shine: (30.5, 23.5, -48))
}

enum JellyPath {
    /// Builds a path from the absolute SVG commands M, L, H, V, C, Q, T and Z.
    static func make(_ data: String) -> CGPath {
        let path = CGMutablePath()
        var command: Character = " "
        var numbers: [CGFloat] = []
        var digits = ""
        var handle = CGPoint.zero

        func endNumber() {
            if let value = Double(digits) { numbers.append(value) }
            digits = ""
        }
        func draw() {
            var i = 0
            func next() -> CGFloat {
                i += 1
                return numbers[i - 1]
            }
            func point() -> CGPoint { CGPoint(x: next(), y: next()) }
            if command == "Z" { path.closeSubpath() }
            while i < numbers.count {
                switch command {
                case "M":
                    path.move(to: point())
                    command = "L"
                case "L": path.addLine(to: point())
                case "H": path.addLine(to: CGPoint(x: next(), y: path.currentPoint.y))
                case "V": path.addLine(to: CGPoint(x: path.currentPoint.x, y: next()))
                case "C":
                    let first = point(), second = point()
                    path.addCurve(to: point(), control1: first, control2: second)
                case "Q":
                    handle = point()
                    path.addQuadCurve(to: point(), control: handle)
                case "T":
                    let from = path.currentPoint
                    handle = CGPoint(x: 2 * from.x - handle.x, y: 2 * from.y - handle.y)
                    path.addQuadCurve(to: point(), control: handle)
                default: preconditionFailure("Unknown path command \(command)")
                }
            }
            numbers.removeAll(keepingCapacity: true)
        }

        for character in data {
            switch character {
            case "0"..."9", ".": digits.append(character)
            case "-":
                endNumber()
                digits = "-"
            case " ": endNumber()
            default:
                endNumber()
                draw()
                command = character
            }
        }
        endNumber()
        draw()
        return path
    }
}
