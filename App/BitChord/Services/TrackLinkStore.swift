import BitChordCore
import Foundation

/// The album and artist pages each song leads to, remembered while the app is open.
///
/// A Home card or a queue row often names neither, so they are asked of YouTube. The listening
/// history asks as a song starts; the song menu asked the same thing again every time it was opened,
/// and "Open album" and "Open artist" sat grey for a second or more each time. Both ask here now: a
/// song is looked up once, and two asking at the same moment share the one answer.
@MainActor
final class TrackLinkStore {
    /// Plenty for a day's listening; past it the memory starts over.
    private static let kept = 500

    private var known: [String: Song] = [:]
    private var asking: [String: Task<Song, Error>] = [:]
    private let ask: @Sendable (String) async throws -> Song

    init(ask: @escaping @Sendable (String) async throws -> Song) {
        self.ask = ask
    }

    /// What is known now, for a menu that is being drawn.
    func links(for videoId: String) -> Song? { known[videoId] }

    func find(_ videoId: String) async throws -> Song {
        if let links = known[videoId] { return links }
        if let running = asking[videoId] { return try await running.value }
        let ask = self.ask
        // Its own task: a menu closed before the answer still leaves it for the next one.
        let task = Task { try await ask(videoId) }
        asking[videoId] = task
        defer { asking[videoId] = nil }
        let started = ContinuousClock.now
        let links = try await task.value
        if known.count >= Self.kept { known.removeAll() }
        known[videoId] = links
        TrackLog.i("SongMenu", "album and artist links found in \(TrackLog.ms(since: started)) ms, and kept", about: videoId)
        return links
    }
}

extension Song {
    /// The name of the artist `browseId` opens: one of a song's several, not all of them, which a
    /// page titled with the whole credit showed until it had loaded.
    func nameOfArtist(opening browseId: String, links: Song?) -> String {
        let credited = artists + (links?.artists ?? [])
        if let name = credited.first(where: { $0.browseId == browseId })?.name, !name.isEmpty { return name }
        return artist.components(separatedBy: ", ").first ?? artist
    }
}
