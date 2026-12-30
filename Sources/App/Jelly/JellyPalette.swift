import AppKit

struct JellyColors {
    let base, light, dark: NSColor
    /// Eyes, mouth and other lines on the body.
    let ink: NSColor
    let blush: NSColor
    /// The light that shines through the middle.
    let glow: NSColor
}

/// Hats, bands and flags, picked to stand out against the body they sit on.
struct JellyAccent {
    let base, light, dark: NSColor
}

enum JellyPalette {
    static func colors(for color: JellyColor) -> JellyColors { colors[color]! }
    static func accent(for color: JellyColor) -> JellyAccent { accents[color]! }

    static func hex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    private static let colors = Dictionary(uniqueKeysWithValues: JellyColor.allCases.map { ($0, make($0)) })
    private static let accents = Dictionary(uniqueKeysWithValues: JellyColor.allCases.map { ($0, makeAccent($0)) })

    private static func make(_ color: JellyColor) -> JellyColors {
        let tones: [UInt32] = switch color {
        case .mint: [0x2FD79B, 0xB4FBDC, 0x0B8465, 0x06332A, 0xFFB0B0, 0x8BFFD8]
        case .grape: [0x8E66F7, 0xD3C2FF, 0x5230C0, 0x1E0D4D, 0xFF86D2, 0xC6ABFF]
        case .peach: [0xFF8440, 0xFFD6AD, 0xCB421A, 0x451306, 0xFF4F5E, 0xFFC084]
        case .berry: [0x3A88FF, 0xB3D9FF, 0x154BC4, 0x081A4D, 0xFF8CC4, 0x84CBFF]
        case .taffy: [0xFF62AD, 0xFFCBE5, 0xC6287C, 0x4B0A30, 0xFF2F74, 0xFFABDA]
        case .mocha: [0xBF6C30, 0xFFD6A0, 0x74300F, 0x2B0F06, 0xFF7C5C, 0xFFB960]
        case .lemon: [0xFFCB24, 0xFFF4AE, 0xD88405, 0x472703, 0xFF7F45, 0xFFF08A]
        case .cherry: [0xF4354C, 0xFFB0B2, 0xA30C31, 0x3D030D, 0xFF9D96, 0xFF8580]
        case .biscuit: [0xF1D5A8, 0xFFFAEC, 0xBF8C53, 0x42260D, 0xFF9475, 0xFFF5DA]
        case .pebble: [0x95A1BC, 0xE9EFFA, 0x545E7D, 0x171C30, 0xFF9AB2, 0xD0DCF5]
        }
        let c = tones.map(hex)
        return JellyColors(base: c[0], light: c[1], dark: c[2], ink: c[3], blush: c[4], glow: c[5])
    }

    private static func makeAccent(_ color: JellyColor) -> JellyAccent {
        let tones: [UInt32] = switch color {
        case .mint: [0xFF7D7D, 0xFFC0B8, 0xC9434F]
        case .grape: [0xFFC83D, 0xFFEBA0, 0xD18A0C]
        case .peach: [0x4CC3F5, 0xB5EBFF, 0x1A83BB]
        case .berry: [0xFFD95E, 0xFFF2B8, 0xD99A1A]
        case .taffy: [0x8A7BFF, 0xCDC6FF, 0x5344C9]
        case .mocha: [0x4C93FF, 0xB1D3FF, 0x1F5DC4]
        case .lemon: [0xFF6FA6, 0xFFC2DA, 0xCC3573]
        case .cherry: [0xFFF0DB, 0xFFFFFF, 0xD9B38C]
        case .biscuit: [0xFF8552, 0xFFC7A6, 0xC94D20]
        case .pebble: [0x62E0B0, 0xC0F9E1, 0x239A72]
        }
        let c = tones.map(hex)
        return JellyAccent(base: c[0], light: c[1], dark: c[2])
    }
}
