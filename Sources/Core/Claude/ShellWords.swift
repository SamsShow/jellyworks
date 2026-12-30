/// Reads a shell command well enough to say "this only looks at things". It understands the simple forms and
/// says so when it does not. The sandbox is what keeps commands in. This only decides who is asked.
nonisolated struct ShellWords: Sendable {
    /// The simple commands in it, each as a list of words.
    var commands: [[String]] = []
    /// Files that output goes to.
    var writes: [String] = []
    /// Something in it cannot be judged by reading: a substitution, a here document, an odd character.
    var isUnclear = false
    /// It uses the exit code of the command before, as in `echo "exit=$?"`. That is always a number.
    var hasExitCode = false

    init(_ text: String) {
        let exitCode = /\$\?|\$\{PIPESTATUS\[[0-9@*]\]\}/
        hasExitCode = text.contains(exitCode)
        let text = text.replacing(exitCode, with: "0")
        var words: [String] = [], word = "", hasWord = false, redirect = false
        var rest = Array(text)[...]
        func next(_ character: Character) -> Bool { rest.first == character }
        func endWord() {
            guard hasWord else { return }
            if redirect { writes.append(word) } else { words.append(word) }
            (word, hasWord, redirect) = ("", false, false)
        }
        func endCommand() {
            endWord()
            if redirect { isUnclear = true }
            if !words.isEmpty { commands.append(words) }
            (words, redirect) = ([], false)
        }
        while let character = rest.popFirst() {
            switch character {
            case "'":
                guard let end = rest.firstIndex(of: "'") else { isUnclear = true; break }
                word += String(rest[..<end])
                hasWord = true
                rest = rest[(end + 1)...]
            case "\"":
                hasWord = true
                var isClosed = false
                while let inner = rest.popFirst() {
                    if inner == "\"" { isClosed = true; break }
                    if inner == "\\", let escaped = rest.popFirst() { word.append(escaped); continue }
                    if inner == "$" || inner == "`" { isUnclear = true }
                    word.append(inner)
                }
                if !isClosed { isUnclear = true }
            case "\\":
                guard let escaped = rest.popFirst() else { isUnclear = true; break }
                if escaped != "\n" { word.append(escaped); hasWord = true }
            case " ", "\t": endWord()
            case "\n", ";": endCommand()
            case "|": endCommand(); if next("|") || next("&") { rest.removeFirst() }
            case "&":
                if next(">") { isUnclear = true }
                // A single one starts something in the background, which this does not follow
                if next("&") { rest.removeFirst() } else { isUnclear = true }
                endCommand()
            case ">":
                // 2>&1 and 2>/dev/null: the digit in front belongs to the arrow
                if hasWord, word.allSatisfy(\.isNumber) { (word, hasWord) = ("", false) } else { endWord() }
                if next(">") { rest.removeFirst() }
                if next("&") {
                    rest.removeFirst()
                    guard let digit = rest.first, digit.isNumber || digit == "-" else { isUnclear = true; break }
                    rest.removeFirst()
                } else {
                    redirect = true
                }
            case "(" where !hasWord && words.isEmpty, ")": endCommand()
            case "#" where !hasWord: rest = rest.drop { $0 != "\n" }
            case "$", "`", "<", "(", "{", "}", "*", "?", "[", "~":
                // Patterns and the home folder are fine to read with, but the words are not what they seem
                if "$`<({}".contains(character) { isUnclear = true }
                word.append(character)
                hasWord = true
            default:
                if character.isNewline || character.asciiValue.map({ $0 < 32 }) ?? false { isUnclear = true }
                word.append(character)
                hasWord = true
            }
        }
        endCommand()
    }

    /// The program and its words, without what stands in front: `env`, `NAME=value`, `time`.
    static func core(of command: [String]) -> [String] {
        var words = command[...]
        while let first = words.first {
            let isAssignment = first.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*=.*/.dotMatchesNewlines()) != nil
            if isAssignment || ["command", "time", "nohup", "exec", "builtin", "noglob"].contains(first) {
                words.removeFirst()
            } else if first == "env" {
                words.removeFirst()
                while let option = words.first, option.hasPrefix("-") {
                    words.removeFirst()
                    if ["-u", "-C", "-S", "-P"].contains(option), !words.isEmpty { words.removeFirst() }
                }
            } else {
                break
            }
        }
        guard let program = words.first else { return [] }
        return [program.split(separator: "/").last.map(String.init) ?? program] + words.dropFirst()
    }
}
