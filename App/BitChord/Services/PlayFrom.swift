import AudioCache
import BitChordCore
import Foundation
import Observation
import PlaybackPolicy
import Sources

/// "Play from" in the player's three dots: which source the playing song comes from, and moving it
/// onto another one by hand. The pick stays with that song until "Use my order".
@MainActor
@Observable
final class PlayFrom {
    /// One source in the list.
    struct Row: Identifiable, Equatable {
        var id: String
        var name: String
        var isPlaying: Bool
        var isBusy: Bool
        /// What the source has, as far as it is known without asking it.
        var label: String?
        /// Why the last tap on it changed nothing.
        var note: String?
    }

    enum Outcome: Equatable { case playing, nextTime, didNotOpen, movedOn }

    @ObservationIgnored private let registry: SourceRegistry
    @ObservationIgnored private let resolver: SourceResolver
    @ObservationIgnored private let picks: SourcePicks
    @ObservationIgnored private let request: @Sendable () -> StreamRequest
    @ObservationIgnored weak var player: PlayerController? {
        didSet { player?.sources.strayCopies = { [picks] in Self.strays(among: $1, of: $0, picks) } }
    }
    @ObservationIgnored private var job: Task<Void, Never>?
    /// Which press the running job answers, so an older one ending can't clear a newer one's spinner.
    @ObservationIgnored private var press = 0

    /// The song the rest is about.
    private var videoId: String?
    /// The source being moved to; ``orderRow`` for "Use my order".
    private(set) var busy: String?
    private var notes: [String: String] = [:]
    /// Bumped when a pick changes: ``SourcePicks`` itself isn't observable.
    private var picksChanged = 0

    static let orderRow = "order"

    init(registry: SourceRegistry, resolver: SourceResolver, picks: SourcePicks, request: @escaping @Sendable () -> StreamRequest) {
        self.registry = registry
        self.resolver = resolver
        self.picks = picks
        self.request = request
    }

    // MARK: What the menu shows

    /// Whether `song` can be played from more than one place: not a file on this phone, a music
    /// video, a podcast, or a row out of a source's own catalogue.
    func isOffered(for song: Song) -> Bool {
        guard let player, player.currentSong?.videoId == song.videoId,
              !song.videoId.isEmpty, !song.isVideo, !song.isPodcast, song.localUri == nil,
              SourceRegistry.parseTrackKey(song.videoId) == nil,
              !PlaybackSourceFactory.isLocalDeviceTrack(song),
              player.sources.savedFile(song) == nil, player.sources.networkSource(song) == nil else { return false }
        return rowConfigs().count > 1
    }

    /// The sources in the listener's order, YouTube last.
    func rows(for song: Song) -> [Row] {
        let playing = playingSource(of: song)
        let mine = videoId == song.videoId
        return rowConfigs().map { config in
            let isPlaying = playing?.configId == config.id
            return Row(id: config.id, name: config.displayName, isPlaying: isPlaying,
                       isBusy: mine && busy == config.id,
                       label: isPlaying && config.kind != .youtube ? playing?.quality ?? Self.usualQuality(config) : Self.usualQuality(config),
                       note: mine ? notes[config.id] : nil)
        }
    }

    /// The source playing `song` now, by name.
    func playingName(of song: Song) -> String? {
        playingSource(of: song).flatMap { registry.config($0.configId)?.displayName }
    }

    /// Whether a source was picked for `song`, YouTube included.
    func isPicked(_ song: Song) -> Bool {
        _ = picksChanged
        return picks.pick(for: song.videoId) != nil || OriginalVersion.shared.isPinned(song.videoId)
    }

    /// Said without asking anybody, so opening the list costs nothing.
    private static func usualQuality(_ config: SourceConfig) -> String? {
        switch config.kind {
        case .jioSaavn: return "Up to 320k"
        case .youtube: return nil
        default:
            switch AddonCredits.shared.line(for: config) {
            case .left(let left, _, _): return left == 1 ? "1 credit" : "\(left) credits"
            case .usedUp: return "No credits left"
            case .notUsedYet, nil: return nil
            }
        }
    }

    static func quality(_ format: StreamFormat) -> String? {
        if format.isDolbyAtmos { return "Dolby Atmos" }
        if format.isLossless == true { return "Lossless" }
        return format.kbps.map { "\($0)k" }
    }

    private func rowConfigs() -> [SourceConfig] {
        // Read for the view, which redraws when the sources are switched or dragged.
        _ = registry.configs
        return registry.activeForPlayback(request()).compactMap { registry.config($0.configId) }
    }

    private func playingSource(of song: Song) -> SourcePicks.Entry? {
        guard let player, player.currentSong?.videoId == song.videoId else { return nil }
        let youTube = registry.configs.first { $0.kind == .youtube }?.id
        if let stream = player.currentStream {
            if stream.origin == .youtube { return youTube.map { SourcePicks.Entry(configId: $0) } }
            return stream.sourceConfigId.map { SourcePicks.Entry(configId: $0, quality: Self.quality(stream.format)) }
        }
        // Played whole off the disk, or a swap still opening: the copy it is read from says.
        guard let key = player.sources.playingCacheKey(for: song.videoId) else { return nil }
        guard let slot = Self.slot(of: key) else { return youTube.map { SourcePicks.Entry(configId: $0) } }
        return picks.served(song.videoId, rendition: slot)
    }

    /// The name a source's copy is filed under in ``SourcePicks``; nil for YouTube's.
    nonisolated private static func slot(of key: AudioCacheKey) -> String? {
        if PlaybackSourceFactory.isUpgradeCopy(key) { return key.rendition }
        return key.isSubstitute ? substituteSlot : nil
    }

    nonisolated private static let substituteSlot = "alt"

    /// See ``PlaybackSourceFactory/strayCopies``.
    nonisolated private static func strays(among keys: [AudioCacheKey], of videoId: String, _ picks: SourcePicks) -> [AudioCacheKey] {
        let undone = picks.takeUndone(videoId)
        let pick = picks.pick(for: videoId)
        guard undone || pick != nil else { return [] }
        return keys.filter { key in
            guard let slot = slot(of: key) else { return false }
            return pick == nil || picks.served(videoId, rendition: slot)?.configId != pick?.configId
        }
    }

    /// The player's stream was resolved: whose it is, kept for when the copy plays off the disk.
    func noteServing(_ stream: ResolvedStream, song: Song) {
        guard stream.origin != .youtube, let configId = stream.sourceConfigId, let player,
              SourceRegistry.parseTrackKey(song.videoId) == nil else { return }
        let slot = player.sources.forcedStream(for: song) != nil ? player.sources.renditionTag(for: song) : Self.substituteSlot
        picks.noteServed(SourcePicks.Entry(configId: configId, rendition: slot, quality: Self.quality(stream.format)), for: song.videoId)
    }

    // MARK: Moving a song

    /// Plays `song` from the source `id`, at the same spot; the copy playing carries on until the
    /// other one is ready, and if the source doesn't have the song, stays.
    func play(_ song: Song, from id: String) {
        guard let player, let config = registry.config(id), busy != id else { return }
        if playingSource(of: song)?.configId == id {
            log("'\(song.title)' already plays from \(config.displayName)", song)
            return
        }
        let press = begin(id, song)
        log("'\(song.title)' asked for from \(config.displayName) by hand", song)
        if config.kind == .youtube {
            picks.setPick(nil, for: song.videoId)
            job = Task { [weak self] in
                player.revertToOriginal(evenIfPinned: true)
                self?.picksChanged += 1
                let landed = await self?.waitForSwap(of: song) ?? false
                self?.log("'\(song.title)' " + (landed ? "now plays from YouTube, kept there until Use my order" : "didn't get onto YouTube's copy in time"), song)
                self?.end(press, id, note: landed ? nil : "Couldn't switch")
            }
            return
        }
        job = Task { [weak self] in
            guard let self else { return }
            switch await resolver.copy(of: TrackMatcher.targetOf(song), from: id, request: request()) {
            case .doesNotHaveIt:
                end(press, id, note: "Doesn't have it")
            case .noAnswer:
                end(press, id, note: "No answer")
            case .found(let stream):
                guard !Task.isCancelled else { return }
                let before = picks.pick(for: song.videoId)
                let pinned = OriginalVersion.shared.isPinned(song.videoId)
                // First, so nothing looks for a copy from another source meanwhile.
                picks.setPick(SourcePicks.Entry(configId: id), for: song.videoId)
                let outcome = await swap(song, onto: stream)
                guard !Task.isCancelled else {
                    // A newer press decides; this one never took.
                    return
                }
                switch outcome {
                case .playing: log("'\(song.title)' now plays from \(config.displayName) at \(stream.format.summary), kept for this song", song)
                case .nextTime: log("'\(song.title)' is too near its end to swap; it plays from \(config.displayName) next time", song)
                case .movedOn: log("the song changed first; '\(song.title)' plays from \(config.displayName) next time", song)
                case .didNotOpen:
                    log("\(config.displayName)'s copy of '\(song.title)' didn't open; staying on the one playing", song)
                    picks.setPick(before, for: song.videoId)
                    if pinned { OriginalVersion.shared.pin(song.videoId) }
                }
                end(press, id, note: outcome == .didNotOpen ? "Couldn't switch" : outcome == .nextTime ? "From the next play" : nil)
            }
        }
    }

    /// Undoes a pick: `song` goes back to whichever source comes first in the listener's order.
    func useMyOrder(for song: Song) {
        guard let player, busy != Self.orderRow else { return }
        let press = begin(Self.orderRow, song)
        let from = playingSource(of: song)?.configId
        picks.setPick(nil, for: song.videoId)
        OriginalVersion.shared.unpin(song.videoId)
        player.sources.streamChoice.allowSubstitutes(for: song.videoId)
        picksChanged += 1
        log("pick undone for '\(song.title)': asking the sources in order", song)
        job = Task { [weak self] in
            guard let self else { return }
            let found = await resolver.copyInOrder(of: TrackMatcher.targetOf(song), request: request())
            guard !Task.isCancelled else { return }
            if let found, found.sourceConfigId != from {
                let outcome = await swap(song, onto: found)
                guard !Task.isCancelled else { return }
                if outcome == .nextTime || outcome == .movedOn { picks.noteUndone(song.videoId) }
                log("'\(song.title)' in order: \(found.sourceConfigId.flatMap { self.registry.config($0)?.displayName } ?? "a source"), \(outcome)", song)
            } else {
                log("'\(song.title)' in order: " + (found == nil ? "no source answered with it" : "the same source") + "; nothing to swap", song)
            }
            end(press, Self.orderRow, note: nil)
        }
    }

    private func swap(_ song: Song, onto stream: ResolvedStream) async -> Outcome {
        guard let player, let upgrades = player.qualityUpgrades else { return .didNotOpen }
        OriginalVersion.shared.unpin(song.videoId)
        player.sources.streamChoice.allowSubstitutes(for: song.videoId)
        let outcome = await upgrades.swapIn(stream, for: song)
        // The next play must not open another source's copy off the disk (one still playing is
        // dropped as the song next opens, see ``PlaybackSourceFactory/strayCopies``).
        if outcome == .playing, !Task.isCancelled { await player.sources.keepOnlyPlayingCopy(of: song) }
        return outcome
    }

    /// Until the row plays the copy it was reopened on.
    private func waitForSwap(of song: Song) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(25)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            guard let player, let current = player.currentSong, current.videoId == song.videoId else { return true }
            if player.engine.currentItem?.id == player.sources.engineItemID(for: current), !player.engine.isLoadingItem { return true }
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return false }
        }
        return false
    }

    private func begin(_ id: String, _ song: Song) -> Int {
        job?.cancel()
        press += 1
        if videoId != song.videoId { notes = [:] }
        videoId = song.videoId
        notes[id] = nil
        busy = id
        return press
    }

    private func end(_ press: Int, _ id: String, note: String?) {
        guard press == self.press else { return }
        busy = nil
        notes[id] = note
        picksChanged += 1
    }

    private func log(_ message: String, _ song: Song) {
        TrackLog.i("PlayFrom", message, about: song.videoId)
    }
}
