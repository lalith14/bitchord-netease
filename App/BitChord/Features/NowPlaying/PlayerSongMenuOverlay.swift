// The song's menu, opened from the three dots at the top right of the player: three quick actions,
// the player's own choices as lists that open in place (Lock Screen Style, Background Style, Lyrics
// Background Blur, Lyrics Source, Play from), and the rest under More.
import BitChordCore
import Downloads
import Lyrics
import OSLog
import Playback
import PlaybackPolicy
import SwiftUI
import Theming
import UIKit

private let playerMenuLog = Logger(subsystem: "com.music.bitchord", category: "PlayerSongMenu")

/// Shows and hides the menu over Now Playing, without UIKit's bottom sheet chrome.
struct PlayerSongMenuOverlayHost: View {
    let song: Song?
    let size: CGSize
    let insets: EdgeInsets
    let isOpen: Bool
    let onDismiss: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentedSong: Song?
    @State private var isExpanded = false
    @State private var dismissTask: Task<Void, Never>?

    private var reduceAnimation: Bool { reduceMotion || settings.reduceAnimation }

    var body: some View {
        ZStack {
            if let presentedSong {
                PlayerSongMenuOverlay(
                    song: presentedSong,
                    size: size,
                    insets: insets,
                    isExpanded: isExpanded,
                    onRequestDismiss: { immediately, completion in
                        close(immediately: immediately, completion: completion)
                    }
                )
            }
        }
        .task(id: "\(isOpen)|\(song?.videoId ?? "")") {
            if isOpen {
                dismissTask?.cancel()
                dismissTask = nil
                guard let current = song else { return }
                let alreadyShowing = presentedSong != nil && isExpanded
                if presentedSong?.videoId != current.videoId {
                    presentedSong = current
                }
                guard !alreadyShowing else { return }
                isExpanded = false
                await Task.yield()
                guard !Task.isCancelled else { return }
                let anim: Animation = reduceAnimation
                    ? .linear(duration: 0.14)
                    : .easeOut(duration: 0.20)
                withAnimation(anim) { isExpanded = true }
            } else if presentedSong != nil {
                collapseOut(immediately: false, completion: nil)
            }
        }
    }

    private func close(immediately: Bool, completion: (() -> Void)?) {
        dismissTask?.cancel()
        if immediately {
            isExpanded = false
            presentedSong = nil
            onDismiss()
            completion?()
        } else {
            collapseOut(immediately: false) {
                onDismiss()
                completion?()
            }
        }
    }

    private func collapseOut(immediately: Bool, completion: (() -> Void)?) {
        dismissTask?.cancel()
        if immediately {
            isExpanded = false
            presentedSong = nil
            completion?()
            return
        }
        let duration: Double = reduceAnimation ? 0.10 : 0.18
        withAnimation(.easeOut(duration: duration)) {
            isExpanded = false
        }
        dismissTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(Int(duration * 1000) + 15))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            presentedSong = nil
            completion?()
        }
    }
}

/// The dark panel itself. It doesn't show what is behind it, so a background picked in it changes
/// around it at once.
private struct PlayerSongMenuOverlay: View {
    let song: Song
    let size: CGSize
    let insets: EdgeInsets
    let isExpanded: Bool
    let onRequestDismiss: (_ immediately: Bool, _ completion: (() -> Void)?) -> Void

    private enum SubPanel: Equatable {
        case main, artists, playbackSpeed, songInfo
    }

    @Environment(AppModel.self) private var app
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsSession.self) private var lyrics: LyricsSession?
    @State private var loader = SongActionsLoader()
    @State private var subPanel: SubPanel = .main
    /// The one list that is open, under its own row.
    @State private var opened: Choice?

    /// The rows that open a list in place.
    private enum Choice: Hashable { case lockScreen, background, lyricsBlur, lyricsSource, playFrom, more }

    private var store: CollectionsStore { CollectionsStore.shared(for: app) }
    private var isOffline: Bool { song.localUri != nil || LocalPlaylistStore.isDeviceSong(song) }
    private var isRegularWidth: Bool { size.width >= 680 }
    private var effectiveSong: Song {
        loader.resolvedSong(for: song, known: app.trackLinks.links(for: song.videoId))
    }
    private var albumId: String? { nonEmpty(effectiveSong.albumId) }
    private var creditedArtists: [ArtistCredit.Reference] { effectiveSong.openableArtists }
    /// The links are still being looked up: their rows are there from the start, at their full
    /// height, so nothing in the menu moves when the answer comes.
    private var awaitsLinks: Bool { !isOffline && loader.linksSettledFor != song.videoId }

    private var panelWidth: CGFloat {
        let horizontalMargin: CGFloat = isRegularWidth ? 24 : 14
        let available = max(220, size.width - horizontalMargin * 2)
        if subPanel == .songInfo {
            return min(340, available)
        }
        let target: CGFloat = isRegularWidth ? 290 : 272
        return min(target, available)
    }

    private var topPadding: CGFloat {
        isRegularWidth ? max(insets.top + 32, 46) : insets.top + 2
    }

    private var bottomPadding: CGFloat {
        max(insets.bottom, 12) + 12
    }

    private var maxPanelHeight: CGFloat {
        max(240, size.height - topPadding - bottomPadding)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        let trailingMargin: CGFloat = isRegularWidth ? 24 : 14

        ZStack(alignment: .topTrailing) {
            Color.black
                .opacity(isExpanded ? 0.36 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onRequestDismiss(false, nil) }
                // Swallow larger drags without stealing light taps from empty space around the menu.
                .gesture(DragGesture(minimumDistance: 16))
                .accessibilityAction(.escape) { onRequestDismiss(false, nil) }

            panelBody(shape: shape)
                .frame(width: panelWidth)
                .frame(maxHeight: maxPanelHeight)
                .fixedSize(horizontal: false, vertical: true)
                .background(shape.fill(Color(red: 0.11, green: 0.11, blue: 0.118).opacity(0.97)))
                .clipShape(shape)
                .contentShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5))
                .compositingGroup()
                .shadow(color: .black.opacity(0.48), radius: 26, y: 14)
                .padding(.top, topPadding)
                .padding(.trailing, trailingMargin)
                .opacity(isExpanded ? 1 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songActions")
        .task(id: song.videoId) {
            subPanel = .main
            await loadMenuData()
        }
        .task(id: "\(song.videoId)|\(song.localPath ?? "")|\(song.downloadFormat ?? "")") {
            await loader.loadAudioQualityIfAvailable(for: song, downloadLibrary: app.downloadLibrary)
        }
    }

    @ViewBuilder
    private func panelBody(shape: RoundedRectangle) -> some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical, showsIndicators: false) {
                panelRows
            }
            .scrollBounceBehavior(.basedOnSize)
            .clipShape(shape)
            .onChange(of: opened) { _, choice in
                guard choice == .playFrom || choice == .more else { return }
                // On a small screen the list opens below the fold: brought into view.
                Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    withAnimation(.snappy(duration: 0.24)) { scroller.scrollTo(Self.listEnd, anchor: .bottom) }
                }
            }
        }
    }

    private static let listEnd = "menu.end"

    private var panelRows: some View {
            VStack(spacing: 0) {
                switch subPanel {
                case .main:
                    menuContent
                case .artists:
                    if creditedArtists.count > 1 {
                        ArtistPickerPanel(
                            subtitle: nonEmpty(effectiveSong.artist),
                            artists: creditedArtists,
                            dividerColor: Color.white.opacity(0.12),
                            onBack: {
                                withAnimation(.snappy(duration: 0.24)) { subPanel = .main }
                            }
                        ) { artist, portraitURL in
                            guard let id = artist.browseId else { return }
                            openPage(.artist(
                                browseId: id,
                                seed: SongMenuActions.artistSeed(for: artist, portraitURL: portraitURL)
                            ))
                        }
                        .padding(.vertical, 8)
                    } else {
                        menuContent
                    }
                case .playbackSpeed:
                    PlaybackSpeedPicker {
                        withAnimation(.snappy(duration: 0.24)) { subPanel = .main }
                    }
                    .padding(.vertical, 8)
                case .songInfo:
                    SongInfoPanel(
                        song: song,
                        details: loader.mediaDetails,
                        isLoading: loader.loadingMediaDetails,
                        isOffline: isOffline,
                        audioSpecs: loader.resolvedAudioSpecs(for: song, downloadLibrary: app.downloadLibrary),
                        sourceLabel: loader.audioSourceLabel(for: song, downloadLibrary: app.downloadLibrary),
                        accent: .white,
                        labelColor: Color.white.opacity(0.65),
                        valueColor: .white,
                        dividerColor: Color.white.opacity(0.12)
                    ) {
                        withAnimation(.snappy(duration: 0.24)) { subPanel = .main }
                    }
                    .padding(.vertical, 8)
                }
            }
            .padding(.vertical, 8)
    }

    private var canAdd: Bool {
        (store.service.isSignedIn && !isOffline) || LocalPlaylistStore.isDeviceSong(song)
    }

    @ViewBuilder
    private var menuContent: some View {
        quickActions
        FrostedMenuGroupDivider()
        choice(.lockScreen, symbol: "star", label: "Lock Screen Style", value: settings.lockScreenStyle.menuLabel) {
            ForEach(LockScreenStyle.allCases, id: \.self) { style in
                option(style.menuLabel, picked: settings.lockScreenStyle == style) {
                    settings.lockScreenStyle = style
                    TrackLog.i("Player", "Lock Screen style: \(style.rawValue)", about: nil)
                }
            }
        }
        choice(.background, symbol: "circle.lefthalf.filled", label: "Background Style", value: settings.playerBackground.menuLabel) {
            ForEach(PlayerBackground.allCases, id: \.self) { style in
                option(style.menuLabel, picked: settings.playerBackground == style) {
                    settings.playerBackground = style
                    TrackLog.i("Player", "background style picked: \(style.rawValue)", about: nil)
                }
            }
        }
        // The moving colours have nothing sharp in them to blur.
        if !settings.playerBackground.moves {
            let blurs = settings.lyricsCanvasBlurRadius > 0
            choice(.lyricsBlur, symbol: "drop.halffull", label: "Lyrics Background Blur", value: blurs ? "On" : L10n.off) {
                option("On", picked: blurs) { settings.lyricsCanvasBlurRadius = AppSettings.defaultLyricsCanvasBlurRadius }
                option(L10n.off, picked: !blurs) { settings.lyricsCanvasBlurRadius = 0 }
            }
        }
        if let lyrics, settings.syncedLyrics { lyricsSource(lyrics) }
        if let playFrom = player.playFrom, playFrom.isOffered(for: song) { playFromRows(playFrom) }

        FrostedMenuGroupDivider()
        choice(.more, symbol: "ellipsis.circle", label: "More", value: nil) { moreRows }
        Color.clear.frame(height: 1).id(Self.listEnd)
    }

    // MARK: The three at the top

    private var quickActions: some View {
        HStack(alignment: .top, spacing: 0) {
            if canAdd {
                quickAction("songActions.addToPlaylist", action: {
                    onRequestDismiss(true) { app.router.present(.playlistPicker([song])) }
                }) { quickLabel(symbol: AppSymbol.playlistAdd, "Add to\nplaylist") }
            }
            quickAction("songActions.addToQueue", action: {
                onRequestDismiss(false) { player.addToQueue([song]) }
            }) { quickLabel(symbol: AppSymbol.addToQueue, "Add to\nQueue") }
            if !isOffline, let url = DetailText.shareURL(videoId: song.videoId) {
                ShareLink(item: url, subject: Text(song.title)) { quickLabel(symbol: AppSymbol.share, L10n.share) }
                    .buttonStyle(FrostedMenuRowButtonStyle())
                    .accessibilityIdentifier("songActions.share")
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
    }

    private func quickAction<Content: View>(_ identifier: String, action: @escaping () -> Void,
                                            @ViewBuilder label: () -> Content) -> some View {
        Button(action: action, label: label)
            .buttonStyle(FrostedMenuRowButtonStyle())
            .accessibilityIdentifier(identifier)
    }

    private func quickLabel(symbol: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .regular))
                .frame(height: 26)
            Text(text)
                .font(.app(size: 12.5))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .foregroundStyle(.white.opacity(0.92))
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }

    // MARK: Lists that open in place

    /// A row with its present value under its name; its list opens under it, and closes any other.
    @ViewBuilder
    private func choice<Options: View>(_ id: Choice, symbol: String, label: String, value: String?,
                                       @ViewBuilder options: () -> Options) -> some View {
        let isOpen = opened == id
        VStack(spacing: 0) {
            FrostedMenuRow(
                symbol: symbol, label: label, subtitle: value,
                trailingSymbol: isOpen ? "chevron.up" : "chevron.down",
                identifier: "songActions.\(id)"
            ) {
                Haptics.shared.play(.select)
                withAnimation(.snappy(duration: 0.26)) { opened = isOpen ? nil : id }
            }
            .background(Color.white.opacity(isOpen ? 0.05 : 0))
            if isOpen { options().transition(.opacity) }
        }
    }

    private func option(_ label: String, picked: Bool, action: @escaping () -> Void) -> some View {
        FrostedMenuRow(symbol: nil, label: label, labelLines: 1, trailingSymbol: picked ? AppSymbol.check : nil,
                       identifier: "songActions.option.\(label)") {
            Haptics.shared.play(.select)
            action()
        }
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func lyricsSource(_ lyrics: LyricsSession) -> some View {
        choice(.lyricsSource, symbol: "text.quote", label: "Lyrics Source",
               value: lyrics.selectedSource?.label ?? lyrics.source.map { "Automatic · \($0.label)" } ?? "Automatic") {
            ForEach(LyricsProviderRowState.orderedSources(settings.lyricsSourceOrder).filter {
                $0 != .spicyLyrics || BetterLyricsConnection.shared.isConnected
            }, id: \.self) { source in
                let row = LyricsProviderRowState(source: source, state: lyrics.providerStates[source] ?? .notFetched,
                                                 current: source == lyrics.source)
                FrostedMenuRow(
                    symbol: row.current ? AppSymbol.check : nil,
                    label: source.label,
                    labelLines: 1,
                    value: row.current ? nil : row.status,
                    isBusy: row.mark == .spinner,
                    identifier: "songActions.lyrics.\(source.rawValue)"
                ) {
                    guard row.enabled else { return }
                    Haptics.shared.play(.select)
                    lyrics.selectProvider(source)
                }
                .accessibilityAddTraits(row.current ? .isSelected : [])
            }
        }
    }

    /// The sources this song can be played from.
    private func playFromRows(_ playFrom: PlayFrom) -> some View {
        choice(.playFrom, symbol: "arrow.left.arrow.right", label: "Play from", value: playFrom.playingName(of: song)) {
            ForEach(playFrom.rows(for: song)) { row in
                FrostedMenuRow(
                    symbol: row.isPlaying ? AppSymbol.check : nil,
                    label: row.name,
                    labelLines: 1,
                    value: row.note ?? row.label,
                    isBusy: row.isBusy,
                    identifier: "playFrom.\(row.id)"
                ) {
                    Haptics.shared.play(.select)
                    playFrom.play(song, from: row.id)
                }
                .accessibilityAddTraits(row.isPlaying ? .isSelected : [])
            }
            if playFrom.isPicked(song) || playFrom.busy == PlayFrom.orderRow {
                FrostedMenuRow(
                    symbol: "arrow.uturn.backward",
                    label: "Use my order",
                    isBusy: playFrom.busy == PlayFrom.orderRow,
                    identifier: "playFrom.useMyOrder"
                ) {
                    Haptics.shared.play(.select)
                    playFrom.useMyOrder(for: song)
                }
            }
        }
    }

    // MARK: More

    @ViewBuilder
    private var moreRows: some View {
        // A music video only: the way back to the song.
        if song.isVideo && !player.isInParty && !isOffline {
            FrostedMenuRow(symbol: AppSymbol.musicNote, label: L10n.convertToAudio) {
                onRequestDismiss(false) {
                    Task { await player.switchVersion() }
                }
            }
        }
        FrostedMenuRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "songActions.playNext") {
            onRequestDismiss(false) { player.playNext([song]) }
        }
        SongDownloadRow(song: song, isOffline: isOffline, accent: .white)
        if let albumId {
            FrostedMenuRow(
                symbol: AppSymbol.album,
                label: L10n.openAlbum,
                subtitle: nonEmpty(effectiveSong.albumName),
                identifier: "songActions.openAlbum"
            ) {
                openPage(.album(
                    browseId: albumId,
                    seed: BrowseItem(browseId: albumId, title: effectiveSong.albumName ?? effectiveSong.title,
                                     subtitle: effectiveSong.artist, thumbnailUrl: effectiveSong.thumbnailUrl, type: .album)
                ))
            }
        } else if awaitsLinks {
            FrostedMenuLoadingRow(symbol: AppSymbol.album, label: L10n.openAlbum, subtitle: nonEmpty(song.albumName))
        }
        SongOpenArtistMenuRow(
            creditedArtists: creditedArtists,
            resolvingLinks: awaitsLinks,
            waitingFor: nonEmpty(song.artist),
            onOpenSingle: { id, _ in
                // One of a song's several singers, never all of them as the page's title.
                let only = ArtistCredit.Reference(name: song.nameOfArtist(opening: id, links: effectiveSong), browseId: id)
                openPage(.artist(browseId: id, seed: SongMenuActions.artistSeed(for: only)))
            },
            onOpenChooser: {
                withAnimation(.snappy(duration: 0.24)) { subPanel = .artists }
            }
        )
        FrostedMenuRow(
            symbol: "info.circle",
            label: "Song Info",
            value: loader.mediaDetails?.year,
            identifier: "songActions.songInfo"
        ) {
            withAnimation(.snappy(duration: 0.24)) { subPanel = .songInfo }
        }
        FrostedMenuRow(symbol: "slider.horizontal.3", label: L10n.lyricsOffset, identifier: "songActions.lyricsOffset") {
            onRequestDismiss(true) {
                app.router.present(.lyricsOffset)
            }
        }
        // Not a row of the menu any more. A speed set in an earlier build still needs its way back.
        if player.settings.playbackSpeed != 1, !player.settings.pureAudio {
            FrostedMenuRow(
                symbol: "speedometer",
                label: L10n.playbackSpeed,
                value: PlaybackSpeedPicker.label(for: player.settings.playbackSpeed),
                identifier: "songActions.playbackSpeed"
            ) {
                withAnimation(.snappy(duration: 0.24)) { subPanel = .playbackSpeed }
            }
        }
    }

    private func loadMenuData() async {
        do {
            try Task.checkCancellation()
            async let refreshMenu: Void = store.loadSongMenu(song.videoId)
            async let links: Void = loader.resolveLinksIfNeeded(for: song, fromPlayer: true, isOffline: isOffline, store: app.trackLinks)
            async let details: Void = loader.loadMediaDetailsIfNeeded(for: song, isOffline: isOffline, repository: app.repository)
            _ = await (refreshMenu, links, details)
        } catch is CancellationError {
            return
        } catch {
            playerMenuLog.error("Failed loading player song menu metadata for \(song.videoId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func openPage(_ route: AppRoute) {
        onRequestDismiss(true) {
            app.router.nowPlaying.close()
            app.router.open(route)
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

private struct PlaybackSpeedPicker: View {
    let onBack: () -> Void

    @Environment(PlayerController.self) private var player
    private static let presets: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    static func label(for speed: Float) -> String {
        speed.formatted(.number.locale(LanguageBundle.locale).precision(.fractionLength(1...2))) + "×"
    }

    var body: some View {
        let speed = player.settings.playbackSpeed
        let currentLabel = Self.label(for: speed)
        VStack(spacing: 0) {
            SheetPanelHeader(title: L10n.playbackSpeed, subtitle: currentLabel, onBack: onBack)
            FrostedMenuGroupDivider()

            VStack(spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(Self.presets, id: \.self) { preset in
                        let selected = speed == preset
                        Button {
                            Haptics.shared.play(.select)
                            player.setSpeed(preset)
                        } label: {
                            Text(Self.label(for: preset))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(selected ? Color.black : Color.white)
                                .background(.white.opacity(selected ? 1 : 0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }

                Slider(value: Binding(
                    get: { player.settings.playbackSpeed },
                    set: { player.setSpeed(($0 * 100).rounded() / 100) }
                ), in: AppSettings.playbackSpeedRange, step: 0.05) {
                    Text(L10n.playbackSpeed)
                }
                .tint(.white)
                .accessibilityValue(currentLabel)
                .accessibilityIdentifier("playbackSpeed.slider")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)

            FrostedMenuRow(
                symbol: "arrow.counterclockwise",
                label: L10n.reset,
                value: Self.label(for: 1),
                enabled: speed != 1,
                identifier: "playbackSpeed.reset"
            ) {
                player.setSpeed(1)
            }
        }
    }
}

struct FrostedMenuGroupDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        Rectangle()
            .fill(ink.opacity(0.11))
            .frame(height: 0.5)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .accessibilityHidden(true)
    }
}

struct FrostedMenuRow: View {
    /// Nil leaves its place empty, so the label lines up with the rows that have one.
    let symbol: String?
    let label: String
    var labelLines: Int? = 2
    var subtitle: String?
    var value: String?
    var tint: Color?
    var valueColor: Color?
    var trailingSymbol: String?
    /// A spinner in the value's place.
    var isBusy = false
    var enabled = true
    var identifier: String?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle((tint ?? ink.opacity(0.90)).opacity(enabled ? 1 : 0.38))
                            .artworkInk(darkMenu: true)
                    } else {
                        Color.clear.frame(height: 1)
                    }
                }
                .frame(width: 24)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .font(.app(size: 16, weight: .regular))
                        .foregroundStyle(ink.opacity(enabled ? 0.92 : 0.38))
                        .artworkInk(darkMenu: true)
                        .lineLimit(labelLines)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.app(size: 13, weight: .regular))
                            .foregroundStyle(ink.opacity(enabled ? 0.58 : 0.30))
                            .artworkInk(darkMenu: true)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ink)
                } else if let value, !value.isEmpty {
                    Text(value)
                        .font(.app(size: 14, weight: .regular))
                        .foregroundStyle((valueColor ?? ink.opacity(0.62)).opacity(enabled ? 1 : 0.38))
                        .lineLimit(1)
                }
                if let trailingSymbol {
                    Image(systemName: trailingSymbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ink.opacity(0.62))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(FrostedMenuRowButtonStyle())
        .padding(.horizontal, 8)
        .disabled(!enabled)
        .accessibilityIdentifier(identifier ?? "")
    }
}

struct FrostedMenuLoadingRow: View {
    let symbol: String
    let label: String
    /// The line the finished row will carry, so the row is already its height.
    var subtitle: String?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(ink.opacity(0.45))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.app(size: 16, weight: .regular))
                    .foregroundStyle(ink.opacity(0.45))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.app(size: 13, weight: .regular))
                        .foregroundStyle(ink.opacity(0.30))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ProgressView()
                .controlSize(.small)
                .tint(ink)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .frame(minHeight: 42)
    }
}

struct FrostedMenuRowButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ink.opacity(configuration.isPressed ? 0.12 : 0))
            )
    }
}

// MARK: - Names

extension PlayerBackground {
    var menuLabel: String {
        switch self {
        case .still: return "Still"
        case .colors: return "Colors"
        case .fluid: return "Fluid"
        case .animated: return "Animated"
        case .visualiser: return "Visualiser"
        case .fill: return "Fill"
        }
    }

    var detail: String {
        switch self {
        case .still: return "The song's cover, blurred. It doesn't move."
        case .colors: return "The cover's main colours, moving slowly"
        case .fluid: return "The cover's strongest colours, flowing"
        case .animated: return "The song's video clip. Songs without one show Still."
        case .visualiser: return "Colours that swell with the beat. Songs played untouched only flow."
        case .fill: return "The cover from edge to edge"
        }
    }
}

extension LockScreenStyle {
    var menuLabel: String {
        switch self {
        case .canvas: return "Video clip"
        case .cover: return "Big cover"
        case .small: return "Small cover"
        }
    }
}
