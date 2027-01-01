// Top-right frosted dark-glass song menu overlay presented over the Now Playing screen.
import BitChordCore
import CoreImage
import Downloads
import OSLog
import Playback
import PlaybackPolicy
import SwiftUI
import Theming
import UIKit

private let playerMenuLog = Logger(subsystem: "com.music.bitchord", category: "PlayerSongMenu")

private struct BackdropSnapshot {
    let image: UIImage
    let canvasSize: CGSize
}

/// Captures a single downscaled, saturated, and CoreImage pre-blurred still of the paused player
/// window so opening and closing the menu runs as a pure fade with zero GPU blur halo or zoom.
@MainActor
private enum MenuBackdropRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let captureScale: CGFloat = 0.35

    static func capture(window: UIWindow?, blurPoints: CGFloat, saturation: CGFloat) -> BackdropSnapshot? {
        guard let targetWindow = window ?? activeKeyWindow(), !targetWindow.bounds.isEmpty else { return nil }
        let bounds = targetWindow.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = captureScale
        format.opaque = true
        let raw = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
            targetWindow.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        let processed = preBlur(image: raw, scale: captureScale, blurPoints: blurPoints, saturation: saturation)
        return BackdropSnapshot(image: processed, canvasSize: bounds.size)
    }

    static func preBlur(image raw: UIImage, scale: CGFloat, blurPoints: CGFloat, saturation: CGFloat) -> UIImage {
        guard let input = CIImage(image: raw) else { return raw }
        var current = input
        if let controls = CIFilter(name: "CIColorControls") {
            controls.setValue(current, forKey: kCIInputImageKey)
            controls.setValue(saturation, forKey: kCIInputSaturationKey)
            controls.setValue(0.0, forKey: kCIInputBrightnessKey)
            controls.setValue(1.0, forKey: kCIInputContrastKey)
            if let out = controls.outputImage { current = out }
        }
        let clamped = current.clampedToExtent()
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return raw }
        blur.setValue(clamped, forKey: kCIInputImageKey)
        blur.setValue(max(1, blurPoints * scale), forKey: kCIInputRadiusKey)
        guard let blurred = blur.outputImage?.cropped(to: input.extent),
              let cgImage = ciContext.createCGImage(blurred, from: input.extent) else {
            return raw
        }
        return UIImage(cgImage: cgImage, scale: scale, orientation: raw.imageOrientation)
    }

    private static func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
    }
}

/// Animates and anchors the top-right frosted song menu overlay above Now Playing without UIKit's bottom sheet chrome.
struct PlayerSongMenuOverlayHost: View {
    let song: Song?
    let artworkImage: UIImage?
    let size: CGSize
    let insets: EdgeInsets
    let isOpen: Bool
    let onDismiss: () -> Void

    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var presentedSong: Song?
    @State private var isExpanded = false
    @State private var dismissTask: Task<Void, Never>?
    @State private var hostWindow: UIWindow?
    @State private var snapshot: BackdropSnapshot?

    private var reduceAnimation: Bool { reduceMotion || settings.reduceAnimation }

    var body: some View {
        ZStack {
            if let presentedSong {
                PlayerSongMenuOverlay(
                    song: presentedSong,
                    artworkImage: artworkImage,
                    snapshot: snapshot,
                    size: size,
                    insets: insets,
                    isExpanded: isExpanded,
                    reduceBlur: settings.reduceDynamicBlur || reduceTransparency,
                    reduceMotion: reduceAnimation,
                    onRequestDismiss: { immediately, completion in
                        close(immediately: immediately, completion: completion)
                    }
                )
            }
        }
        .background(MenuHostWindowFinder { window in
            if hostWindow !== window { hostWindow = window }
        })
        .task(id: "\(isOpen)|\(song?.videoId ?? "")") {
            if isOpen {
                dismissTask?.cancel()
                dismissTask = nil
                guard let current = song else { return }
                let reduceBlur = settings.reduceDynamicBlur || reduceTransparency
                let alreadyShowing = presentedSong != nil && isExpanded
                if !alreadyShowing && snapshot == nil, !reduceBlur {
                    // Wait for the Now Playing sheet to finish docking before screenshotting so the
                    // backdrop never captures the underlying Home tab mid-slide, and give Canvas a
                    // beat to settle its paused frame.
                    for _ in 0..<24 where router.nowPlaying.isMoving {
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    try? await Task.sleep(for: .milliseconds(32))
                    guard !Task.isCancelled else { return }
                    snapshot = MenuBackdropRenderer.capture(
                        window: hostWindow,
                        blurPoints: 22.0,
                        saturation: settings.disableBlendEffects ? 0 : 1.25
                    )
                }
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
            snapshot = nil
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
            snapshot = nil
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
            snapshot = nil
            completion?()
        }
    }
}

/// Top-right frosted dark-glass panel displaying Android-aligned Now Playing quick tiles, grouped rows, and sub-panels.
private struct PlayerSongMenuOverlay: View {
    let song: Song
    let artworkImage: UIImage?
    let snapshot: BackdropSnapshot?
    let size: CGSize
    let insets: EdgeInsets
    let isExpanded: Bool
    let reduceBlur: Bool
    let reduceMotion: Bool
    let onRequestDismiss: (_ immediately: Bool, _ completion: (() -> Void)?) -> Void

    private enum SubPanel: Equatable {
        case main, artists, playbackSpeed, songInfo
    }

    @Environment(AppModel.self) private var app
    @Environment(PlayerController.self) private var player
    @State private var loader = SongActionsLoader()
    @State private var subPanel: SubPanel = .main
    /// Whether the sources are dropped down under "Play from".
    @State private var showsSources = false
    @State private var overlayGlobalOrigin: CGPoint = .zero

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
        isRegularWidth ? max(insets.top + 32, 46) : insets.top + 36
    }

    private var bottomPadding: CGFloat {
        max(insets.bottom, 12) + 12
    }

    private var maxPanelHeight: CGFloat {
        max(240, size.height - topPadding - bottomPadding)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        let trailingMargin: CGFloat = isRegularWidth ? 24 : 14
        let panelOrigin = CGPoint(
            x: max(0, size.width - trailingMargin - panelWidth),
            y: topPadding
        )

        ZStack(alignment: .topTrailing) {
            Color.black
                .opacity(isExpanded ? 0.30 : 0)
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
                .background {
                    MenuFrostedBackdrop(
                        shape: shape,
                        origin: panelOrigin,
                        overlayGlobalOrigin: overlayGlobalOrigin,
                        canvasSize: size,
                        snapshot: snapshot,
                        artworkImage: artworkImage,
                        reduceBlur: reduceBlur
                    )
                    .allowsHitTesting(false)
                }
                .clipShape(shape)
                .contentShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.65))
                .compositingGroup()
                .shadow(color: .black.opacity(0.48), radius: 26, y: 14)
                .padding(.top, topPadding)
                .padding(.trailing, trailingMargin)
                .opacity(isExpanded ? 1 : 0)
        }
        .onGeometryChange(for: CGPoint.self, of: { $0.frame(in: .global).origin }) { origin in
            if abs(origin.x - overlayGlobalOrigin.x) > 0.5 || abs(origin.y - overlayGlobalOrigin.y) > 0.5 {
                overlayGlobalOrigin = origin
            }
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
            .onChange(of: showsSources) { _, shown in
                guard shown else { return }
                // On a small screen the list opens below the fold: brought into view.
                Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    withAnimation(.snappy(duration: 0.24)) { scroller.scrollTo(Self.listEnd, anchor: .bottom) }
                }
            }
        }
    }

    private static let listEnd = "playFrom.end"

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

    @ViewBuilder
    private var menuContent: some View {
        let canAdd = (store.service.isSignedIn && !isOffline) || LocalPlaylistStore.isDeviceSong(song)
        // A music video only: the way back to the song.
        let offersSong = song.isVideo && !player.isInParty && !isOffline

        if offersSong {
            FrostedMenuRow(symbol: AppSymbol.musicNote, label: L10n.convertToAudio) {
                onRequestDismiss(false) {
                    Task { await player.switchVersion() }
                }
            }
        }
        if canAdd {
            FrostedMenuRow(symbol: AppSymbol.playlistAdd, label: L10n.addToPlaylist, identifier: "songActions.addToPlaylist") {
                onRequestDismiss(true) {
                    app.router.present(.playlistPicker([song]))
                }
            }
        }

        if canAdd || offersSong { FrostedMenuGroupDivider() }
        FrostedMenuRow(symbol: AppSymbol.playNext, label: L10n.playNext, identifier: "songActions.playNext") {
            onRequestDismiss(false) { player.playNext([song]) }
        }
        FrostedMenuRow(symbol: AppSymbol.addToQueue, label: L10n.addToQueue, identifier: "songActions.addToQueue") {
            onRequestDismiss(false) { player.addToQueue([song]) }
        }
        SongDownloadRow(song: song, isOffline: isOffline, accent: .white)

        FrostedMenuGroupDivider()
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

        FrostedMenuGroupDivider()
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
        FrostedMenuRow(symbol: "slider.horizontal.3", label: L10n.lyricsOffset, identifier: "songActions.lyricsOffset") {
            onRequestDismiss(true) {
                app.router.present(.lyricsOffset)
            }
        }
        if let playFrom = player.playFrom, playFrom.isOffered(for: song) {
            playFromRows(playFrom)
        }
    }

    /// The last row and, under it, the sources: the menu above stays as it is.
    @ViewBuilder
    private func playFromRows(_ playFrom: PlayFrom) -> some View {
        FrostedMenuRow(
            symbol: "arrow.left.arrow.right",
            label: "Play from",
            value: showsSources ? nil : playFrom.playingName(of: song),
            trailingSymbol: showsSources ? "chevron.up" : "chevron.down",
            identifier: "songActions.playFrom"
        ) {
            Haptics.shared.play(.select)
            withAnimation(.snappy(duration: 0.24)) { showsSources.toggle() }
        }
        .accessibilityValue(showsSources ? "Open" : playFrom.playingName(of: song) ?? "")
        if showsSources {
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
            Color.clear.frame(height: 1).id(Self.listEnd)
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

struct FrostedMenuQuickTile: View {
    let symbol: String
    let label: String
    let highlighted: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(highlighted ? ink : ink.opacity(0.90))
                .artworkInk(darkMenu: true)
                .frame(height: 22)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(highlighted ? 0.96 : 0.80))
                .artworkInk(darkMenu: true)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(ink.opacity(highlighted ? 0.14 : 0))
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct FrostedMenuTileButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = colorScheme == .dark ? .white : .black
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(ink.opacity(configuration.isPressed ? 0.12 : 0))
            )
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
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(ink.opacity(enabled ? 0.92 : 0.38))
                        .artworkInk(darkMenu: true)
                        .lineLimit(labelLines)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 13, weight: .regular))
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
                        .font(.system(size: 14, weight: .regular))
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
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(ink.opacity(0.45))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13, weight: .regular))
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

/// Static CoreImage pre-blurred smoked-glass backdrop locked to window coordinates so opening or
/// closing the menu fades smoothly with zero blur halo or background zoom.
private struct MenuFrostedBackdrop: View {
    @Environment(AppSettings.self) private var settings
    let shape: RoundedRectangle
    let origin: CGPoint
    let overlayGlobalOrigin: CGPoint
    let canvasSize: CGSize
    let snapshot: BackdropSnapshot?
    let artworkImage: UIImage?
    let reduceBlur: Bool

    var body: some View {
        let veilOpacity: Double = settings.disableBlendEffects ? 0.70 : 0.56

        if reduceBlur {
            shape.fill(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.96))
        } else {
            Color.clear
                .overlay(alignment: .topLeading) {
                    Group {
                        if let snapshot {
                            Image(uiImage: snapshot.image)
                                .resizable()
                                .interpolation(.medium)
                                .frame(width: snapshot.canvasSize.width, height: snapshot.canvasSize.height)
                                .offset(
                                    x: -(origin.x + overlayGlobalOrigin.x),
                                    y: -(origin.y + overlayGlobalOrigin.y)
                                )
                        } else if let artworkImage {
                            Image(uiImage: artworkImage)
                                .resizable()
                                .interpolation(.medium)
                                .scaledToFill()
                                .frame(width: canvasSize.width, height: canvasSize.height)
                                .offset(x: -origin.x, y: -origin.y)
                                .saturation(settings.disableBlendEffects ? 0 : 1.3)
                                .blur(radius: 24, opaque: true)
                        } else {
                            Color(red: 0.08, green: 0.08, blue: 0.09)
                        }
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                }
                .overlay {
                    shape.fill(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(veilOpacity))
                }
                .clipShape(shape)
        }
    }
}

private struct MenuHostWindowFinder: UIViewRepresentable {
    let onWindow: (UIWindow?) -> Void

    func makeUIView(context: Context) -> WindowProbeView {
        let view = WindowProbeView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onWindow = onWindow
        return view
    }

    func updateUIView(_ uiView: WindowProbeView, context: Context) {
        uiView.onWindow = onWindow
        if let window = uiView.window {
            DispatchQueue.main.async { onWindow(window) }
        }
    }

    final class WindowProbeView: UIView {
        var onWindow: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let current = window
            DispatchQueue.main.async { [onWindow] in onWindow?(current) }
        }
    }
}
