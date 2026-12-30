import Foundation

/// Reads saved JSON that another version of the app wrote. What is missing gets its usual value, and what this version does
/// not understand is left out, piece by piece, until the rest can be read. So a new field never costs anybody a board.
enum Mending {
    /// nil when not even that helps. `usual` stands for a record in which nothing has been said yet.
    static func read<T: Codable>(_ data: Data, usual: @autoclosure () -> T) -> T? {
        if let fine = try? JSONDecoder.records.decode(T.self, from: data) { return fine }
        guard let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let plain = try? JSONEncoder.records.encode(usual()), let filler = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any]
        else { return nil }
        var mended = filled(saved, with: filler)
        for _ in 0..<60 {
            do {
                return try JSONDecoder.records.decode(T.self, from: JSONSerialization.data(withJSONObject: mended))
            } catch {
                guard let place = place(of: error), let next = leavingOut(place[...], of: mended, usual: filler) as? [String: Any] else { return nil }
                mended = next
            }
        }
        return nil
    }

    private static func filled(_ saved: [String: Any], with usual: [String: Any]) -> [String: Any] {
        saved.merging(usual) { mine, theirs in
            guard let mine = mine as? [String: Any], let theirs = theirs as? [String: Any] else { return mine }
            return filled(mine, with: theirs)
        }
    }

    private static func place(of error: any Error) -> [any CodingKey]? {
        switch error as? DecodingError {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .keyNotFound(_, let context), .dataCorrupted(let context): context.codingPath
        default: nil
        }
    }

    /// The same value with one piece less, or with its usual value in that place. nil when the whole of it has to go.
    private static func leavingOut(_ path: ArraySlice<any CodingKey>, of value: Any, usual: Any?) -> Any? {
        guard let key = path.first else { return nil }
        if let index = key.intValue, var list = value as? [Any], list.indices.contains(index) {
            if let less = leavingOut(path.dropFirst(), of: list[index], usual: nil) { list[index] = less } else { list.remove(at: index) }
            return list
        }
        guard var fields = value as? [String: Any], let old = fields[key.stringValue] else { return nil }
        let normal = (usual as? [String: Any])?[key.stringValue]
        if let less = leavingOut(path.dropFirst(), of: old, usual: normal) {
            fields[key.stringValue] = less
        } else if let normal, !(normal as AnyObject).isEqual(old) {
            fields[key.stringValue] = normal
        } else if normal == nil {
            fields[key.stringValue] = nil
        } else {
            return nil
        }
        return fields
    }
}
