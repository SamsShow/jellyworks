import Foundation

/// What the user chose for every project at once, and how each project is merged. Kept in `choices.json` in the
/// app's data folder. A file that cannot be read only means that the defaults are back.
struct SavedChoices: Codable, Equatable {
    /// Model, thinking and compacting. nil until somebody chooses, and then a new board's own.
    var brain: Brain?
    /// The way each project was merged the last time, by project.
    var methods: [String: MergeMethod] = [:]

    private static func file(in folder: URL) -> URL { folder.appending(path: "choices.json") }

    static func load(from folder: URL) -> SavedChoices {
        (try? Data(contentsOf: file(in: folder))).flatMap { try? JSONDecoder().decode(SavedChoices.self, from: $0) } ?? SavedChoices()
    }

    func save(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.file(in: folder), options: .atomic)
    }
}
