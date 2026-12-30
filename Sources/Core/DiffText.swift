import Foundation

/// A change as git writes it, taken apart so it can be shown file by file.
nonisolated struct DiffText: Equatable, Sendable {
    enum Kind: Sendable { case added, removed, same, place, note }

    struct Line: Equatable, Sendable {
        var kind: Kind
        var text: String
    }

    struct File: Equatable, Sendable {
        var name: String
        var lines: [Line] = []
        var added = 0
        var removed = 0
    }

    var files: [File] = []
    /// There is more than what is here.
    var isCut = false

    init(_ text: String) {
        var isInside = false
        for part in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = String(part)
            if line.hasPrefix("diff --git ") {
                files.append(File(name: Self.name(in: line)))
                isInside = false
            } else if files.isEmpty {
                // The list at the top, which the files repeat
                continue
            } else if line.hasPrefix("@@") {
                isInside = true
                add(.place, line)
            } else if isInside, let first = line.first, "+- ".contains(first) {
                add(first == "+" ? .added : first == "-" ? .removed : .same, String(line.dropFirst()))
            } else if line.hasPrefix("[Cut off here.") {
                isCut = true
            } else if isInside {
                if line.hasPrefix("\\") { add(.note, String(line.dropFirst(2))) }
            } else if line.hasPrefix("+++ ") || line.hasPrefix("--- ") {
                // Names with odd signs are only certain here
                if let name = Self.plain(String(line.dropFirst(4))) { files[files.count - 1].name = name }
            } else if ["new file", "deleted file", "Binary files", "old mode", "new mode", "rename "].contains(where: line.hasPrefix) {
                add(.note, line)
            }
        }
    }

    private mutating func add(_ kind: Kind, _ text: String) {
        files[files.count - 1].lines.append(Line(kind: kind, text: text))
        if kind == .added { files[files.count - 1].added += 1 }
        if kind == .removed { files[files.count - 1].removed += 1 }
    }

    /// "diff --git a/one b/one"
    private static func name(in line: String) -> String {
        let rest = line.dropFirst("diff --git ".count)
        return rest.range(of: " b/", options: .backwards).map { String(rest[$0.upperBound...]) } ?? String(rest)
    }

    private static func plain(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"\t"))
        return name.hasPrefix("a/") || name.hasPrefix("b/") ? String(name.dropFirst(2)) : nil
    }
}

extension Factory {
    /// The ticket's commits as text. Only reads, so it need not wait for whatever else is going on in the folder.
    func change(of ticket: Ticket) async throws -> DiffText {
        guard let place = ticket.place else { throw WorkshopError(message: "Its folder is gone.") }
        let text = try await workshop.diff(of: place, limit: 600_000)
        return await Task.detached { DiffText(text) }.value
    }
}
