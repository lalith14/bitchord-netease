// Saves Home section order and visibility in the layout format shared with Android.
import Foundation

public struct HomeLayout: Codable, Equatable, Sendable {
    public struct Section: Codable, Equatable, Identifiable, Sendable {
        public let key: String
        public let title: String
        public var visible: Bool
        public var id: String { key }

        public init(key: String, title: String, visible: Bool = true) {
            self.key = key
            self.title = title
            self.visible = visible
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            key = try values.decode(String.self, forKey: .key)
            title = try values.decode(String.self, forKey: .title)
            // Android omits fields whose values match their defaults.
            visible = try values.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        }
    }

    public static let topPicks = "top_picks"
    public static let recents = "recents"
    public static let moods = "find_your_mood"

    /// Sections YouTube names after somebody, a different one each time: arranged and hidden as one.
    private static let families = ["similar to", "more from", "because you listened to", "because you like", "fans also like"]

    public static func shelfKey(_ title: String, subtitle: String = "") -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name == recents { return recents }
        // "SIMILAR TO" stands over the artist's name, or in front of it.
        let above = subtitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let family = families.first(where: { above == $0 || name.hasPrefix($0 + " ") }) { return familyPrefix + family }
        return "shelf:" + name.replacingOccurrences(of: "favorites", with: "favourites")
    }

    private static let familyPrefix = "shelf:family:"

    /// "Similar to…", for a key that stands for every section of its kind; nil for any other.
    public static func familyTitle(_ key: String) -> String? {
        guard key.hasPrefix(familyPrefix) else { return nil }
        let name = key.dropFirst(familyPrefix.count)
        return name.prefix(1).uppercased() + name.dropFirst() + "…"
    }

    public var sections: [Section]

    public init(sections: [Section] = []) {
        self.sections = sections
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(sections: try values.decodeIfPresent([Section].self, forKey: .sections) ?? [])
    }

    public func isVisible(_ key: String) -> Bool {
        sections.first { $0.key == key }?.visible ?? true
    }

    /// Only the editor retains absent shelves. A shelf that isn't in the saved order yet goes where
    /// the feed has it: after the one it follows there, not to the foot of the page.
    public func arranged(_ natural: [Section], editing: Bool = false) -> [Section] {
        let current = Dictionary(natural.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result: [Section] = []
        for saved in sections where seen.insert(saved.key).inserted {
            guard editing || (saved.visible && current[saved.key] != nil) else { continue }
            var row = current[saved.key] ?? saved
            row.visible = saved.visible
            result.append(row)
        }
        for (index, row) in natural.enumerated() where seen.insert(row.key).inserted {
            guard editing || row.visible else { continue }
            let before = natural[..<index].reversed().lazy.compactMap { earlier in result.firstIndex { $0.key == earlier.key } }.first
            let after = natural[(index + 1)...].lazy.compactMap { later in result.firstIndex { $0.key == later.key } }.first
            result.insert(row, at: before.map { $0 + 1 } ?? after ?? result.count)
        }
        return result
    }

    /// The order after the rows on the page were moved about: a section away today keeps its place.
    public static func reordered(_ all: [Section], shown: [Section]) -> [Section] {
        let moving = Set(shown.map(\.key))
        var next = shown.makeIterator()
        return all.map { moving.contains($0.key) ? (next.next() ?? $0) : $0 }
    }
}
