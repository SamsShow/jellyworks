import Foundation

/// Text from an agent, made safe to look at. What the user sees is what will happen: characters that hide,
/// reorder or imitate other text are written out as their number.
nonisolated enum Visible {
    /// Keeps line breaks, for a command the user has to judge.
    static func text(_ text: String) -> String {
        var result = "", word = String.UnicodeScalarView(), spaces = 0, breaks = 0
        func flushWord() {
            result += Self.word(word)
            word = String.UnicodeScalarView()
        }
        func flushGap() {
            // A long gap can push the important part out of sight.
            if spaces > 0 { result += spaces > 12 ? " ⟨\(spaces) spaces⟩ " : String(repeating: " ", count: spaces) }
            if breaks > 0 { result += breaks > 3 ? "\n⟨\(breaks) line breaks⟩\n" : String(repeating: "\n", count: breaks) }
            (spaces, breaks) = (0, 0)
        }
        for scalar in text.unicodeScalars {
            switch scalar {
            case " ", "\t":
                if spaces == 0 { flushWord() }
                spaces += scalar == "\t" ? 4 : 1
            case "\n":
                flushWord()
                // Spaces at the end of a line say nothing
                spaces = 0
                breaks += 1
            default:
                if breaks > 0, spaces > 0 {
                    let indent = spaces
                    spaces = 0
                    flushGap()
                    spaces = indent
                }
                flushGap()
                word.append(scalar)
            }
        }
        flushWord()
        return result
    }

    /// One short line, for status lines and the log.
    static func line(_ text: String, limit: Int = 200) -> String {
        let flat = Self.text(text.split(whereSeparator: \.isNewline).joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
        return flat.count > limit ? flat.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : flat
    }

    /// A web address: everything that is not plain is written out, because one odd letter is another site.
    static func host(_ host: String) -> String {
        host.unicodeScalars.map { (33...126).contains($0.value) ? String($0) : code($0) }.joined()
    }

    private static func word(_ word: String.UnicodeScalarView) -> String {
        // A Cyrillic or Greek letter between Latin ones is there to look like one of them.
        let isLatin = word.contains { $0.isASCII && $0.properties.isAlphabetic }
        return word.map { isHidden($0) || isLatin && isLookalike($0) ? code($0) : String($0) }.joined()
    }

    private static func isLookalike(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x370...0x3FF, 0x400...0x52F, 0x530...0x58F, 0x13A0...0x13FF, 0x1F00...0x1FFF, 0x2010...0x2015, 0x2044, 0x2212, 0x2215, 0xFF01...0xFF5E: true
        default: false
        }
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned, .spaceSeparator: return true
        default: break
        }
        switch scalar.value {
        // Letters and marks that are drawn as nothing
        case 0x034F, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x2800, 0x3164, 0xFFA0, 0xFE00...0xFE0F, 0xE0100...0xE01EF: return true
        default: return false
        }
    }

    private static func code(_ scalar: Unicode.Scalar) -> String {
        let number = String(scalar.value, radix: 16, uppercase: true)
        return "⟨U+\(String(repeating: "0", count: max(0, 4 - number.count)))\(number)⟩"
    }
}
