import AppKit
import SwiftUI

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
            green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}

/// Every colour, font and spring the app uses. Dark only.
enum Theme {
    // Surfaces, from the back to the front
    static let floor = Color(hex: 0x0E0D11)
    static let rail = Color(hex: 0x131217)
    static let lane = Color(hex: 0x17161B)
    static let card = Color(hex: 0x212027)
    static let cardHover = Color(hex: 0x282730)
    static let raised = Color(hex: 0x2D2B36)
    static let line = Color(hex: 0x2B2933)

    // Text
    static let ink = Color(hex: 0xF1EFF5)
    static let ink2 = Color(hex: 0xB5B1C0)
    static let ink3 = Color(hex: 0x918D9D)

    // Meaning
    static let good = Color(hex: 0x62D69E)
    static let bad = Color(hex: 0xFF7F8B)
    static let warn = Color(hex: 0xFFC24B)
    /// Behind something that waits for the user, and behind something that is ready.
    static let warnBack = Color(hex: 0x262119)
    static let goodBack = Color(hex: 0x19231F)

    static func color(_ status: TicketStatus) -> Color {
        switch status {
        case .todo: Color(hex: 0x8F8B9B)
        case .working: Color(hex: 0xFF8F45)
        case .review: Color(hex: 0x6FB4FF)
        case .merged: Color(hex: 0xAB93FF)
        }
    }

    static func color(_ label: TicketLabel) -> Color {
        switch label {
        case .bug: Color(hex: 0xFF6B78)
        case .feature: Color(hex: 0xB48BFF)
        case .infra: Color(hex: 0x5CB8FF)
        }
    }

    static let cardRadius: CGFloat = 10
    static let laneRadius: CGFloat = 14
    static let controlRadius: CGFloat = 8

    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    // The same two for what draws its own text
    static func nsText(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: weight)
        return plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
    }

    static func nsMono(_ size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Cards making room for each other.
    static var reflow: Animation? { reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.2) }
    /// Panels and small things that appear.
    static var appear: Animation? { reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.14) }
    static var quick: Animation? { reduceMotion ? nil : .easeOut(duration: 0.16) }
}
