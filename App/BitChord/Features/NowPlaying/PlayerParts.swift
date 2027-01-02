import BitChordCore
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import SwiftUI

// The pieces both layouts of the player share: the "Playing from" strip, the credits with the like
// and menu discs, the menu itself, and the deck of controls under the artwork.

// MARK: - Caption

extension PlaybackOrigin {
    /// The name alone, as the top of the player shows it; who queued it or that it is a station
    /// still has to be said.
    var shortCaption: String {
        if case .playingFrom(let name) = self { return name }
        return caption
    }

    /// "Played by …", "Playing … Radio", "Playing from …".
    var caption: String {
        switch self {
        case .playedBy(let name): return L10n.playedBy(name)
        case .radio(let name): return L10n.playingRadio(name)
        case .playingFrom(let name): return L10n.playingFrom(name)
        }
    }
}

/// Both layouts hide only the fill so the Close button keeps its size and tap target.
struct PlayerHandle: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Capsule()
            .fill(settings.hidePlayerHandle ? Color.clear : Color.white.opacity(0.7))
            .frame(width: 38, height: 5)
    }
}

/// The way out, where the music is playing from, and the song's menu, across the top.
struct PlayerTopStrip: View {
    static let height: CGFloat = 48

    let model: NowPlayingModel
    /// The playlist, album or station by its name alone.
    var caption: String?
    var captionVisible = true
    var onCaption: () -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                PlayerCircleGlyph(symbol: "chevron.down")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.close)
            .accessibilityIdentifier("nowPlaying.close")
            ZStack {
                if let caption, captionVisible {
                    Button(action: onCaption) {
                        Text(caption)
                            .font(.app(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                    .accessibilityIdentifier("nowPlaying.playingFrom")
                }
            }
            .frame(maxWidth: .infinity)
            PlayerMenuButton(model: model)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .contentShape(Rectangle())
    }
}

/// Where the "Playing from" caption leads, in both layouts (NowPlayingScreen.kt's
/// `openPlaybackOrigin`): the party for a track someone else queued, the queue itself for a
/// queue-built session, otherwise back to the album or playlist the session started from.
@MainActor
enum PlayerPlaybackOrigin {
    static func open(song: Song, player: PlayerController, router: AppRouter, model: NowPlayingModel) {
        Haptics.shared.play(.tap)
        if case .playedBy = player.playingFrom {
            router.nowPlaying.close()
            router.open(.listenTogether)
        } else if song.playbackSourceType == .queue {
            withAnimation(NowPlayingMotion.collapse) { model.panes.openQueue() }
        } else if let source = player.playingFromSource {
            router.openPlaybackSource(source)
        }
    }
}

// MARK: - Credits

/// Title and artists, the heart, and the menu. The title opens the album and each artist opens their page
/// when YouTube gave ids for them. Liking is about this song, so it sits by the credits; guests
/// get nothing to tap, and neither does a local file, which has no YouTube identity to rate.
struct PlayerCredits: View {
    let song: Song
    let model: NowPlayingModel
    /// The collapsed header over the lyrics or the queue: smaller, and it doesn't crawl.
    var compact = false
    /// The sideways player has no top strip to hold the menu.
    var showsMenu = false

    @Environment(\.playerControlScale) private var controlScale
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @State private var titleOverflowing = false
    @State private var pendingArtist: String?
    /// The song whose album is being looked up after a tap on its name.
    @State private var findingAlbum: String?

    var body: some View {
        let titleFont: Font = compact ? .app(size: 17, weight: .bold) : .app(size: 23 * controlScale, weight: .bold)
        let artistFont: Font = .app(size: compact ? 14 : 15 * controlScale)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                PlayerMarqueeText(text: song.title, font: titleFont, enabled: !compact,
                                  onOverflowChange: { titleOverflowing = $0 })
                    .accessibilityIdentifier("nowPlaying.title")
                    .opacity(findingAlbum == nil ? 1 : 0.6)
                    .contentShape(Rectangle())
                    .onTapGesture { openAlbum() }
                    .accessibilityAddTraits(.isLink)
                    .task(id: findingAlbum) {
                        guard let videoId = findingAlbum else { return }
                        await findAlbum(of: videoId)
                    }
                    .dockFlight(.title, font: compact ? 17 : 23 * controlScale)
                HStack(spacing: 6) {
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit)
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.66))
                            .fixedSize()
                            .accessibilityHidden(true)
                            .dockPiece()
                    }
                    PlayerMarqueeText(
                        text: song.artist, font: artistFont,
                        color: .white.opacity(0.66), enabled: !compact,
                        startDelay: titleOverflowing ? PlayerMarqueeText.artistStagger : 0,
                        credits: PlayerArtistSegment.line(for: song), onArtist: openArtist
                    )
                    .dockFlight(.artist, font: compact ? 14 : 15 * controlScale)
                }
                .task(id: pendingArtist) {
                    guard let name = pendingArtist else { return }
                    await resolveArtist(named: name)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .artworkInk()
            .id("\(song.title)\u{1F}\(song.artist)")
            .onChange(of: song.videoId) { _, _ in
                pendingArtist = nil
                findingAlbum = nil
            }
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.3), value: "\(song.title)\u{1F}\(song.artist)")
            if LocalPlaylistStore.isDeviceSong(song) || (app.accounts.isSignedIn && song.localUri == nil) {
                let liked = player.likeStatus(of: song) == .like
                Button {
                    Haptics.shared.play(liked ? .toggleOff : .toggleOn)
                    player.toggleLike(song)
                } label: {
                    PlayerSavedGlyph(saved: liked, size: compact ? 25 : 29 * controlScale)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(liked ? L10n.removeFromLiked : L10n.like)
                .accessibilityIdentifier("nowPlaying.like")
                .dockPiece()
            }
            if showsMenu { PlayerMenuButton(model: model, size: 34) }
        }
        .frame(height: compact ? NowPlayingLayout.thumbSize : NowPlayingLayout.headerHeight * controlScale)
    }

    private func openArtist(_ artist: ArtistCredit.Reference) {
        Haptics.shared.play(.tap)
        if let id = artist.browseId, !id.isEmpty {
            pendingArtist = nil
            let seed = BrowseItem(browseId: id, title: artist.name, subtitle: L10n.artist, thumbnailUrl: nil, type: .artist)
            router.nowPlaying.close()
            router.open(.artist(browseId: id, seed: seed))
        } else {
            pendingArtist = artist.name
        }
    }

    /// A fuzzy search hit can be another artist entirely. Only accept the credited name.
    private func resolveArtist(named name: String) async {
        defer { if !Task.isCancelled && pendingArtist == name { pendingArtist = nil } }
        do {
            let results = try await app.repository.search(query: name, filter: .artists)
            guard !Task.isCancelled, router.nowPlaying.isPresented, player.currentSong?.videoId == song.videoId else { return }
            for case .browse(let artist) in results where artist.type == .artist && !artist.browseId.isEmpty {
                if artist.title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame {
                    router.nowPlaying.close()
                    router.open(.item(artist))
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            DebugLog.w("PlayerCredits", "Artist page lookup failed", error: error)
        }
        guard router.nowPlaying.isPresented, player.currentSong?.videoId == song.videoId else { return }
        player.notice = QueueNotice(message: L10n.couldntFind(name), symbol: nil)
    }

    /// The song's album, at once when it is known: from the song, or from what was found for it
    /// earlier. Otherwise YouTube is asked, as the menu's "Open album" does.
    private func openAlbum() {
        guard findingAlbum == nil else { return }
        Haptics.shared.play(.tap)
        if showAlbum(of: song, how: "already known") { return }
        if let links = app.trackLinks.links(for: song.videoId) {
            if !showAlbum(of: links, how: "found earlier") { noAlbum() }
            return
        }
        guard song.localUri == nil, BestPartStore.isYouTubeVideoID(song.videoId), app.network.status.isOnline else {
            noAlbum()
            return
        }
        findingAlbum = song.videoId
    }

    private func findAlbum(of videoId: String) async {
        let started = ContinuousClock.now
        let links = try? await app.trackLinks.find(videoId)
        guard !Task.isCancelled, findingAlbum == videoId else { return }
        findingAlbum = nil
        guard router.nowPlaying.isPresented, player.currentSong?.videoId == videoId else { return }
        if let links, showAlbum(of: links, how: "found in \(TrackLog.ms(since: started)) ms") { return }
        noAlbum()
    }

    /// Opens the album `links` names; false when it names none.
    private func showAlbum(of links: Song, how: String) -> Bool {
        guard let id = links.albumId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return false }
        let name = links.albumName ?? song.albumName ?? song.title
        TrackLog.d("Player", "name tapped: opening the album '\(name)' (\(how))", about: song.videoId)
        let seed = BrowseItem(browseId: id, title: name, subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, type: .album)
        router.nowPlaying.close()
        router.open(.album(browseId: id, seed: seed))
        return true
    }

    private func noAlbum() {
        TrackLog.d("Player", "name tapped: no album was found for '\(song.title)'", about: song.videoId)
        player.notice = QueueNotice(message: "No album found for this song", symbol: nil)
    }
}

// MARK: - Menu

/// What the disc beside the credits is, and what pressing it does (Android's `CircleGlyph` in
/// NowPlayingScreen.kt, commit 89912638).
///
/// While the lyrics are up the menu glyph becomes the share entry: the same pick mode a long press
/// on a line opens, only on a player whose panel actually has lines to pick. While picking it
/// becomes the way back out — the bar below already holds Share. The revert cue keeps the glyph it
/// always had, because it is about the recording that is playing rather than about the page.
struct PlayerMenuEntry: Equatable {
    enum Action: Equatable {
        /// The song's menu, the disc's usual job.
        case menu
        /// Enter the pick mode with nothing chosen: the header names no line.
        case startPick
        /// Leave the pick mode.
        case cancelPick
    }

    var action: Action
    /// What the disc draws.
    var symbol: String
    /// What VoiceOver reads, and what the glyph means.
    var label: String
    /// The press that goes with it. Android gives the share glyph `Select` and the menu `Tap`.
    var haptic: Haptic

    static func entry(showsRevertCue: Bool, lyricsShareVisible: Bool, picking: Bool) -> PlayerMenuEntry {
        if showsRevertCue {
            return PlayerMenuEntry(action: .menu, symbol: "arrow.uturn.backward", label: L10n.more, haptic: .tap)
        }
        guard lyricsShareVisible else {
            return PlayerMenuEntry(action: .menu, symbol: AppSymbol.more, label: L10n.more, haptic: .tap)
        }
        if picking {
            return PlayerMenuEntry(action: .cancelPick, symbol: "xmark", label: L10n.cancel, haptic: .select)
        }
        return PlayerMenuEntry(action: .startPick, symbol: AppSymbol.share, label: L10n.share, haptic: .select)
    }
}

/// The disc beside the credits: opens the song's menu with the player's own rows in it (which
/// recording is playing, the sleep timer, the lyrics offset), as MainActivity's `onOpenMenu` does
/// with `menuFromPlayer` — and, while the lyrics are up, the way into and out of the pick mode.
struct PlayerMenuButton: View {
    let model: NowPlayingModel
    var size: CGFloat = 44
    @Environment(LyricsShareController.self) private var share: LyricsShareController?

    /// Android's `lyricsShareGlyphVisible`: the page has to be the lyrics, there has to be a card
    /// to make here, and the panel has to hold something to pick.
    private var lyricsShareVisible: Bool {
        guard share != nil else { return false }
        return model.panes.lyricsOpen && model.lyrics.allowsExport && !(model.lyrics.lines?.isEmpty ?? true)
    }

    private var entry: PlayerMenuEntry {
        PlayerMenuEntry.entry(showsRevertCue: model.showsRevertCue,
                              lyricsShareVisible: lyricsShareVisible,
                              picking: share?.picking ?? false)
    }

    var body: some View {
        let entry = self.entry
        Button {
            Haptics.shared.play(entry.haptic)
            switch entry.action {
            case .menu: model.sheet = .songActions
            case .startPick: share?.beginPicking()
            case .cancelPick: share?.cancel()
            }
        } label: {
            PlayerCircleGlyph(symbol: entry.symbol, size: size)
        }
        .buttonStyle(.plain)
        // The identifier stays the same handle for the disc wherever it leads; the label is what
        // says which of the three it is.
        .accessibilityLabel(entry.label)
        .accessibilityIdentifier("nowPlaying.more")
    }
}

// MARK: - Deck

/// The controls pinned to the foot of the player: the scrubber, the transport, and the lyrics /
/// output / queue row. Measured at its natural height, so the controls sit in the same place on
/// every screen and the artwork gets what's left. The sideways player keeps the volume bar and has
/// the last row elsewhere.
struct PlayerDeck: View {
    let song: Song
    let model: NowPlayingModel
    var showsActions = true
    var compact = false

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 0) {
            if let restriction = player.playbackRestriction {
                Label(restriction, systemImage: "exclamationmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("nowPlaying.restriction")
                    .dockPiece()
            }
            PlayerScrubberView(
                scrub: model.scrub, loading: player.isSwappingVersion,
                audioLine: PlayerNerdStatsText.line(PlayerQuality.snapshot(player: player)),
                onAudioLine: { model.sheet = .pipeline }
            )
            Spacer().frame(height: compact ? 0 : 5)
            PlayerTransport(compact: compact)
            if showsActions {
                Spacer().frame(height: 21)
                PlayerActions(song: song, model: model)
                    .padding(.horizontal, 37)
                    .dockPiece()
            } else {
                Spacer().frame(height: compact ? 0 : 12)
                if settings.hideVolumeBar {
                    // The slot keeps its footprint: a display preference shouldn't move the controls.
                    Color.clear.frame(height: 32)
                } else {
                    PlayerVolumeRow { model.volumeDragging = $0 }
                }
            }
        }
    }
}

/// The transport, reading the playhead in a scope of its own: back is lit once the track is far
/// enough in to restart, and that check ticks with the position inside a zero-size probe view.
struct PlayerTransport: View {
    var compact = false

    @Environment(PlayerController.self) private var player
    @State private var canRestartCurrent = false

    var body: some View {
        let locked = player.controlsLocked
        PlayerTransportRow(
            isPlaying: player.playWhenReady,
            isLoading: player.pipelineStatus == .resolving || player.isSwappingVersion,
            previousEnabled: !locked && (player.hasPrevious || canRestartCurrent),
            nextEnabled: PlayerTransportState.nextEnabled(controlsLocked: locked, hasNext: player.hasNext),
            compact: compact,
            flanks: PlayerTransportFlanks(
                shuffleEnabled: player.shuffleEnabled,
                repeatMode: player.repeatMode,
                onToggleShuffle: { player.toggleShuffle() },
                onCycleRepeat: { player.cycleRepeatMode() }
            ),
            onPrevious: { player.previous() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() }
        )
        .background {
            TransportPositionProbe(player: player, canRestartCurrent: $canRestartCurrent)
        }
    }
}

private struct TransportPositionProbe: View {
    let player: PlayerController
    @Binding var canRestartCurrent: Bool

    var body: some View {
        let restart = player.position > AudioPlayerEngine.backRestartsAfter
        Color.clear
            .onChange(of: restart, initial: true) { _, value in
                if canRestartCurrent != value { canRestartCurrent = value }
            }
            .accessibilityHidden(true)
    }
}

/// The lyrics / output / queue row and the output name under it.
struct PlayerActions: View {
    let song: Song
    let model: NowPlayingModel

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(spacing: 12) {
            PlayerActionRow(
                panes: model.panes,
                shuffleEnabled: player.shuffleEnabled,
                repeatMode: player.repeatMode,
                autoplayEnabled: player.isAutoplayEnabled,
                party: model.party,
                onToggleLyrics: { withAnimation(NowPlayingMotion.collapse) { model.panes.toggleLyrics() } },
                onToggleQueue: { withAnimation(NowPlayingMotion.collapse) { model.panes.toggleQueue() } },
                onToggleShuffle: { player.toggleShuffle() },
                onCycleRepeat: { player.cycleRepeatMode() },
                onToggleAutoplay: { player.toggleAutoplay() },
                onOpenOutput: { model.sheet = .output },
                onParty: openListenTogether,
                controlsLocked: player.controlsLocked
            )
            // Where the sound goes is the middle button's sheet; a party says who else is listening.
            if model.party.inParty {
                PlayerOutputCaption(party: model.party, action: openListenTogether)
            }
        }
    }

    private func openListenTogether() {
        router.nowPlaying.close()
        router.open(.listenTogether)
    }
}

// MARK: - Quality

@MainActor
enum PlayerQuality {
    static func snapshot(player: PlayerController) -> NerdStats.Snapshot? {
        PlayerNerdStatsText.snapshot(
            stats: player.stats,
            stream: player.currentStream,
            itemID: playingItemID(player),
            sourceOnDisk: player.sourceOnDisk
        )
    }

    /// The id the engine plays the current row under, rendition tag included: a quality upgrade
    /// reopens the row as `<id>#<tag>`, and the stats measured on that copy are the ones to show.
    static func playingItemID(_ player: PlayerController) -> String? {
        player.currentSong.map(player.sources.engineItemID(for:))
    }

    /// Whether any configured source above YouTube is currently enabled under the playback ceiling.
    static func hasUpgradeSources(app: AppModel) -> Bool {
        // Read the observable config list so SwiftUI updates when sources are toggled or reordered.
        _ = app.sourceRegistry.configs
        return app.sourceResolver.canSubstituteForYouTube(app.qualityCeiling.currentRequest)
    }

    /// Whether an initial load of the current track can still be substituted or upgraded by a
    /// higher-ranked source.
    static func canUpgrade(player: PlayerController, app: AppModel) -> Bool {
        guard let song = player.currentSong,
              !song.isVideo,
              song.localUri == nil,
              PlaybackSourceFactory.localFileURL(of: song) == nil,
              player.sources.savedFile(song) == nil,
              player.sources.networkSource(song) == nil,
              SourceRegistry.parseTrackKey(song.videoId) == nil,
              !OriginalVersion.shared.isPinned(song.videoId),
              !player.sources.streamChoice.substitutesRefused(for: song.videoId) else {
            return false
        }
        return hasUpgradeSources(app: app)
    }

    /// Both players use the same measured quality. Only the full player shows pending upgrades.
    static func badge(player: PlayerController, app: AppModel) -> PlaybackQualityBadge? {
        guard let song = player.currentSong, player.playbackRestriction == nil else { return nil }
        let stats = snapshot(player: player)
        let ceiling = app.qualityCeiling.effectiveQuality
        // Seeking a measured stream or opening a cached copy is not an upgrade search.
        let initialLoad = stats == nil && player.isBuffering && !player.sources.playingFromCache(for: song.videoId)
        let badge = PlaybackQualityBadge.resolve(
            isLoading: initialLoad,
            stillRacing: player.qualityUpgrade?.isUpgrading == true || NerdStats.shared.isRacing(song.videoId),
            effectiveQuality: ceiling,
            stats: stats,
            renderingAtmos: stats?.mimeType == "audio/eac3" && AudioOutputStatus.shared.current.renderingMode == .dolbyAtmos
        )
        switch badge {
        case .dataSaver, .mediumQuality: return nil
        default: return badge
        }
    }
}

enum NowPlayingMotion {
    /// The sleeve collapsing into the header and back: one 420 ms curve for both panels.
    static let collapseDuration = 0.42
    static let collapse = Animation.timingCurve(0.4, 0, 0.2, 1, duration: collapseDuration)
}
