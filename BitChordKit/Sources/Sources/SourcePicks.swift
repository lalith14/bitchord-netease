import Foundation

/// The source the listener picked for a song under "Play from", and where each song last played from.
///
/// A pick outlives the play it was made in: it says which copy of this song is wanted, and stands
/// until "Use my order". YouTube's own copy is not in here; `OriginalVersion` pins that one.
public final class SourcePicks: @unchecked Sendable {
    public static let shared = SourcePicks(defaults: .standard)

    /// What a song plays from: the source's config id, the cache rendition its bytes are kept under,
    /// and its quality in a word ("Lossless", "320k").
    public struct Entry: Codable, Equatable, Sendable {
        public var configId: String
        public var rendition: String?
        public var quality: String?

        public init(configId: String, rendition: String? = nil, quality: String? = nil) {
            self.configId = configId
            self.rendition = rendition
            self.quality = quality
        }
    }

    private struct Row: Codable {
        var videoId: String
        var entry: Entry
    }

    static let mostPicks = 500
    static let mostServed = 1_000
    private static let picksKey = "bitchord_source_picks"
    private static let servedKey = "bitchord_source_served"

    private let defaults: UserDefaults?
    private let lock = NSLock()
    /// Oldest first, which is what the caps drop.
    private var picks: [Row]
    private var served: [Row]
    /// Songs whose pick was undone while its copy still played: that copy isn't for the next play.
    private var undone: Set<String> = []

    /// - Parameter defaults: where they are kept; nil keeps them for as long as the instance lives.
    public init(defaults: UserDefaults?) {
        self.defaults = defaults
        func read(_ key: String) -> [Row] {
            guard let data = defaults?.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([Row].self, from: data)) ?? []
        }
        picks = read(Self.picksKey)
        served = read(Self.servedKey)
    }

    public func pick(for videoId: String) -> Entry? {
        lock.withLock { picks.last { $0.videoId == videoId }?.entry }
    }

    public func setPick(_ entry: Entry?, for videoId: String) {
        lock.withLock {
            picks.removeAll { $0.videoId == videoId }
            if let entry { picks.append(Row(videoId: videoId, entry: entry)) }
            if picks.count > Self.mostPicks { picks.removeFirst(picks.count - Self.mostPicks) }
            write(picks, Self.picksKey)
        }
    }

    /// Where the copy of a song under a rendition came from. Kept because a song played whole off the
    /// disk asks nobody, and the menu still has to say whose copy it is.
    public func served(_ videoId: String, rendition: String?) -> Entry? {
        lock.withLock { served.last { $0.videoId == videoId && $0.entry.rendition == rendition }?.entry }
    }

    public func noteServed(_ entry: Entry, for videoId: String) {
        lock.withLock {
            if let last = served.last, last.videoId == videoId, last.entry == entry { return }
            served.removeAll { $0.videoId == videoId && $0.entry.rendition == entry.rendition }
            served.append(Row(videoId: videoId, entry: entry))
            if served.count > Self.mostServed { served.removeFirst(served.count - Self.mostServed) }
            write(served, Self.servedKey)
        }
    }

    public func noteUndone(_ videoId: String) {
        lock.withLock { _ = undone.insert(videoId) }
    }

    /// Whether ``noteUndone(_:)`` was called for a song since this was last asked.
    public func takeUndone(_ videoId: String) -> Bool {
        lock.withLock { undone.remove(videoId) != nil }
    }

    /// Called with the lock held.
    private func write(_ rows: [Row], _ key: String) {
        guard let defaults, let data = try? JSONEncoder().encode(rows) else { return }
        defaults.set(data, forKey: key)
    }
}
