import BitChordCore
import Canvas
import ListenTogether
import Lyrics
import Playback
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import Theming

/// The full player (ports ui/player/NowPlayingScreen.kt, PlayerControls.kt, PlayerDrawer.kt and
/// LandscapePlayer.kt).
///
/// A cover that shrinks back while paused, the line being sung under it, the credits, a thick
/// scrubber with the measured audio format between its times, the transport between shuffle and
/// repeat, and lyrics / output / queue along the bottom. Lyrics and the queue open in place: the
/// sleeve collapses into a header and the panel takes its room. What is behind it all is one of six
/// styles (``PlayerBackground``). A landscape window splits into two columns.
///
/// Swipe the artwork sideways to skip, down to close, up to open the queue; tap it to have it float
/// on its own (``CoverViewer``).
struct NowPlayingScreen: View {
    var onSearch: () -> Void = {}
    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase

    /// Handed the app's lyrics up front, so the first frame already shows what is loaded rather
    /// than a stand-in's loading state.
    @State private var model = NowPlayingModel(restoring: AppSettings.shared.lastPlayerScreen,
                                               lyrics: AppModel.current?.currentLyrics)
    /// The pick mode and the card it makes. Shared with the lyrics panel through the environment so
    /// the rows, the bar under them and the deck that stands down all read one state.
    @State private var lyricsShare = LyricsShareController()

    var body: some View {
        @Bindable var model = model
        GeometryReader { proxy in
            let fullSize = CGSize(
                width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            )
            ZStack {
                ZStack {
                    if let song = player.currentSong {
                        if NowPlayingLayout.isLandscape(proxy.size) {
                            LandscapePlayer(song: song, model: model, size: proxy.size)
                                .safeAreaPadding(proxy.safeAreaInsets)
                        } else {
                            PortraitPlayer(song: song, model: model, size: proxy.size, insets: proxy.safeAreaInsets)
                        }
                    }
                }
                // The window is claimed above the stage's offset, because SwiftUI resolves a safe area
                // against where a view is drawn. The portrait player takes the insets as values and has
                // no safe area below this line: ignoring one from inside the offset re-laid the player
                // out as its sheet crossed the top inset, a one-frame jump of up to 27 pt in the artwork
                // and 9 pt in the title, wherever the finger was (measured from a screen recording). The landscape
                // player still reads them as padding, for now.
                .dockStage()
                .overlay {
                    NowPlayingNotice(insets: proxy.safeAreaInsets)
                }
                .ignoresSafeArea()

                if model.coverOpen, let song = player.currentSong {
                    CoverViewer(
                        image: model.artwork.image ?? PlayerArtworkLoader.standIn(for: song),
                        from: model.coverFrame,
                        insets: proxy.safeAreaInsets,
                        aspect: settings.thumbnailAspect(isVideo: song.isVideo),
                        onClose: { model.coverOpen = false }
                    )
                    .ignoresSafeArea()
                }

                PlayerSongMenuOverlayHost(
                    song: player.currentSong,
                    size: fullSize,
                    insets: proxy.safeAreaInsets,
                    isOpen: model.sheet == .songActions,
                    onDismiss: {
                        if model.sheet == .songActions { model.sheet = nil }
                    }
                )
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(settings.hideStatusBarInPlayer)
        // Capped where the fixed-height strips (caption, lyric line, credits) still hold their text;
        // the sheets presented from here are outside the cap and scale fully.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.nowPlaying")
        .modifier(PlayerShortcuts(
            enabled: model.sheet == nil && !lyricsShare.picking,
            search: onSearch,
            lyrics: { withAnimation(NowPlayingMotion.collapse) { model.panes.toggleLyrics() } },
            escape: {
                if model.panes.panelOpen {
                    withAnimation(NowPlayingMotion.collapse) { model.panes.showMain() }
                } else {
                    router.nowPlaying.close()
                }
            }
        ))
        .accessibilityAction(.escape) {
            if model.sheet == .songActions {
                model.sheet = nil
            } else {
                router.nowPlaying.close()
            }
        }
        .sheet(item: modalSheetBinding) { sheet in
            sheetContent(sheet)
        }
        .environment(model.lyrics)
        .environment(lyricsShare)
        .onChange(of: router.sheet) { _, sheet in
            // A sheet the app asks for while the player is up (the song menu's "Add to playlist",
            // "Lyrics offset") would be presented under the player and never seen: it replaces the
            // player's own sheet instead, as it replaces the song menu everywhere else.
            guard let sheet else { return }
            router.sheet = nil
            model.sheet = .app(sheet)
        }
        .onChange(of: lyricsShare.request?.id) {
            // Share hands the passage over the moment it is confirmed: the sheet is drawn over the
            // panel, so backing out of it leaves the lyrics underneath exactly where they were.
            if lyricsShare.request != nil { model.sheet = .lyricsShare }
        }
        .onAppear {
            model.persistPane = { [settings] screen in settings.lastPlayerScreen = screen }
            router.nowPlaying.playerDidAppear()
        }
        // The lyrics were looked up when the track started (``CurrentTrackLyrics``, the app's);
        // the player only reads them, so reopening it finds them loaded.
        .onChange(of: ObjectIdentifier(app.currentLyrics), initial: true) {
            model.attachLyrics(app.currentLyrics)
        }
        .task(id: PlayerArtworkLoader.url(for: player.currentSong)) {
            await model.artwork.load(PlayerArtworkLoader.url(for: player.currentSong))
        }
        .task(id: PlayerArtworkLoader.url(for: player.currentSong)?.absoluteString ?? "") {
            await model.tint.load(PlayerArtworkLoader.url(for: player.currentSong), artPixels: ArtworkSize.player)
        }
        .task(id: canvasKey) {
            await model.canvas.load(
                for: player.currentSong,
                allowed: canvasAllowed,
                spotifyFirst: settings.spotifyClipsFirst,
                spotifyDisabled: settings.disableSpotifyCanvas,
                saved: savedCanvas(player.currentSong),
                lookup: app.canvas
            )
        }
        .task(id: bestPartKey) {
            await model.loadBestPart(
                for: player.currentSong,
                syncedLines: model.lyrics.lines,
                durationSeconds: player.duration,
                enabled: settings.showBestPart
            )
        }
        // Told when it changes, rather than asking every two seconds whether there is a party.
        .onChange(of: partyBadge, initial: true) { _, badge in
            if badge != model.party { model.party = badge }
        }
        .onChange(of: trackIdentity) {
            model.trackDidChange()
        }
        .onChange(of: router.nowPlaying.isPresented) { _, shown in
            if !shown { model.coverOpen = false }
        }
        // Initial too: opened mid-track, the stream already playing is what an upgrade is judged
        // against.
        .onChange(of: player.currentStream, initial: true) { _, stream in
            model.streamDidChange(stream, entry: player.currentSong?.queueEntryId)
        }
        .onChange(of: shouldKeepScreenOn, initial: true) { _, keepOn in
            UIApplication.shared.isIdleTimerDisabled = keepOn
        }
        .onChange(of: model.panes.lyricsOpen, initial: true) { _, open in
            // A pick belongs to the panel and its bar: leaving the lyrics takes both away, and the
            // deck that stands down while picking comes back with the pane. Android gets the same
            // from its back handler, which is what a closed pane is here.
            if !open { lyricsShare.cancel() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            router.nowPlaying.playerDidDisappear()
        }
        #if DEBUG
        .dockProbe()
        .task {
            // Screenshots and manual checks: `-nowPlayingOrientation landscape` turns the window
            // on its side (the simulator can't be rotated from the command line), and
            // `-nowPlayingNerdStats YES` / `-nowPlayingFullBleed NO` set those two switches.
            let arguments = UserDefaults.standard
            if arguments.object(forKey: "nowPlayingNerdStats") != nil {
                settings.showNerdStats = arguments.bool(forKey: "nowPlayingNerdStats")
            }
            if arguments.object(forKey: "nowPlayingFullBleed") != nil {
                settings.fullBleedArtwork = arguments.bool(forKey: "nowPlayingFullBleed")
            }
            guard arguments.string(forKey: "nowPlayingOrientation") == "landscape" else { return }
            try? await Task.sleep(for: .seconds(1))
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
            for window in scene.windows {
                var controller = window.rootViewController
                while let next = controller {
                    next.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = next.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
        #endif
    }

    private var modalSheetBinding: Binding<NowPlayingSheet?> {
        Binding(
            get: {
                guard let sheet = model.sheet, sheet != .songActions else { return nil }
                return sheet
            },
            set: { model.sheet = $0 }
        )
    }

    @ViewBuilder
    private func sheetContent(_ sheet: NowPlayingSheet) -> some View {
        let washTint = settings.disableBlendEffects ? nil : model.tint.currentSeed(for: PlayerArtworkLoader.url(for: player.currentSong))?
            .palette(dark: true)
            .wash
            .color

        switch sheet {
        case .output:
            AudioOutputSheet(
                accountName: app.accounts.activeProfile?.name,
                makePipeline: { AudioPipelineSheet.build(player: player, settings: settings) },
                isPlaying: player.isPlaying,
                tintWash: washTint
            )
            .presentationBackground { PlayerSheetGlassBackdrop(tintWash: washTint) }
            .preferredColorScheme(.dark)
        case .pipeline:
            AudioPipelineSheet(pipeline: AudioPipelineSheet.build(player: player, settings: settings), isPlaying: player.isPlaying)
                .presentationDetents([.large])
                .presentationBackground { PlayerSheetGlassBackdrop(tintWash: washTint) }
                .presentationCornerRadius(26)
                .preferredColorScheme(.dark)
        case .songActions:
            EmptyView()
        case .lyricsProvider:
            LyricsProviderSheet()
                .environment(model.lyrics)
                .presentationDetents([.medium, .large])
        case .lyricsShare:
            if let request = lyricsShare.request {
                // Keyed to the passage: a second share is a new card, and the sheet's own state —
                // the picture, whether it is saved, whether it is a story — belongs to this one
                // (Android's `remember(request)`).
                LyricsShareSheet(request: request)
                    .id(request.id)
            }
        case .app(let sheet):
            SheetDestination(sheet: sheet)
        }
    }

    private var shouldKeepScreenOn: Bool {
        settings.keepScreenOn && scenePhase == .active && router.nowPlaying.isPresented && player.isPlaying
    }

    private var trackIdentity: String {
        guard let song = player.currentSong else { return "" }
        return "\(song.id)|\(song.videoId)"
    }

    private var partyBadge: PlayerPartyBadge {
        let state = app.listenTogether.state
        return PlayerPartyBadge(
            inParty: state.inParty,
            members: state.members.count,
            hostFirstName: PlayerPartyBadge.firstName(of: state.members.first(where: \.isHost)?.displayName)
        )
    }

    private var canvasAllowed: Bool {
        // Only the Animated background shows a clip: no other style looks one up or downloads it.
        settings.playerBackground == .animated
            && app.network.status.isOnline && settings.animatedCanvasAllowed(on: app.network.status)
    }

    private struct CanvasKey: Equatable {
        let id: String?
        let album: String?
        let allowed: Bool
        let spotifyFirst: Bool
        let spotifyDisabled: Bool
        let saved: CanvasArtwork?
    }

    private var canvasKey: CanvasKey {
        let song = player.currentSong
        return CanvasKey(id: song?.videoId, album: song?.albumName, allowed: canvasAllowed,
                         spotifyFirst: settings.spotifyClipsFirst, spotifyDisabled: settings.disableSpotifyCanvas,
                         saved: savedCanvas(song))
    }

    private func savedCanvas(_ song: Song?) -> CanvasArtwork? {
        settings.playerBackground == .animated ? app.currentCanvas.saved.artwork(for: song) : nil
    }

    private var bestPartKey: String {
        "\(player.currentSong?.videoId ?? "")|\(model.lyrics.lines?.count ?? -1)|\(settings.showBestPart)"
    }
}

/// Observe notices inside the overlay so their arrival and dismissal cannot resize the player.
private struct NowPlayingNotice: View {
    let insets: EdgeInsets
    @Environment(PlayerController.self) private var player

    var body: some View {
        let isError = player.notice?.symbol == AppSymbol.error
        let clearance: CGFloat = 78
        Color.clear
            .overlay(alignment: isError ? .top : .bottom) {
                QueueNoticeOverlay(bottomPadding: 0)
                    .padding(.top, isError ? insets.top + 42 : 0)
                    .padding(.bottom, isError ? 0 : max(insets.bottom, 12) + clearance)
                    .opacity(isError && player.playbackRestriction == player.notice?.message ? 0 : 1)
            }
            .allowsHitTesting(false)
    }
}

// MARK: - Portrait

/// One tall column that is the player, the lyrics and the queue in turn.
private struct PortraitPlayer: View {
    let song: Song
    let model: NowPlayingModel
    let size: CGSize
    let insets: EdgeInsets

    @Environment(\.scenePhase) private var portraitScenePhase
    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsShareController.self) private var lyricsShare: LyricsShareController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Namespace private var namespace

    @State private var sleeveFrame: CGRect = .zero
    /// The deck is still sliding away: Android's `mounted` in `SlidingPlayerDeck`.
    @State private var deckMounted = false
    @State private var dragAxis: Axis?
    /// True while each drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState private var artworkDragging = false
    @GestureState private var dismissDragging = false

    private static let space = "nowPlaying.portrait"
    /// How far the clip reaches past the cover's place: to just above the title.
    private static let clipReach: CGFloat = 108
    /// The cover stands a little wider than the text and the controls.
    private static let coverBleed: CGFloat = 5
    /// The same with the lyric line switched off, when it has the room to be bigger.
    private static let bigCoverBleed: CGFloat = 18

    var body: some View {
        let main = model.panes.pane == .main
        let moving = router.nowPlaying.isMoving
        let hero = fillsWindow && router.nowPlaying.isBanner(live: heroMode)
        let clip = hero && settings.playerBackground == .animated && model.canvas.canvas != nil
        let clipShown = clip && model.canvas.rendered
        let heroHeight = self.heroHeight(clip: clipShown)
        let heroFade: ClosedRange<CGFloat>? = clipShown ? nil : NowPlayingLayout.fillFade
        let heroGrowth: Animation? = reduceAnimation ? nil : Animation.easeInOut(duration: 0.36)
        let deckShown = model.panes.deckShown(picking: lyricsShare?.picking ?? false)
        ZStack(alignment: .top) {
            backdrop(main: main, hero: hero)
                .dockMelt()
                .dockFade()
            if hero, heroHeight > 0 {
                PlayerHeroBanner(
                    image: artworkImage,
                    shadesFoot: false,
                    melts: true,
                    canvas: main && clip ? model.canvas.canvas?.fullScreenClip : nil,
                    // Intent, not the audio's every stall: read here, those flips re-ran the whole
                    // layout's body while a song loaded.
                    isPlaying: player.playWhenReady,
                    pausedForTransition: moving || sheetCovers,
                    onCanvasRendered: { model.canvas.rendered = $0 },
                    onCanvasAspect: {
                        model.canvas.aspect = $0
                        logClip(aspect: $0)
                    }
                )
                .docked(
                    open: CGRect(x: 0, y: 0, width: size.width, height: heroHeight),
                    shape: ArtworkShape(corner: 0, castsShadow: false, dissolves: true,
                                        fadeFraction: NowPlayingLayout.fillFadeFraction,
                                        fadeBetween: heroFade)
                )
                .animation(heroGrowth, value: clipShown)
                .opacity(main ? 1 : 0)
                .animation(NowPlayingMotion.collapse, value: main)
                // Under the handle and the scrim until the player has faded out, then over it: raised
                // as soon as the sheet moved, the handle, the caption and the scrim vanished at once
                // and came back on landing. A zIndex change keeps the view, so the clip's player
                // layer survives the flip.
                .zIndex(router.nowPlaying.bannerOverPlayer ? 3 : 1)
            }
            topScrim(main: main, hero: hero)
                .dockPiece()
                .dockFade()
                .zIndex(2)
            VStack(spacing: 0) {
                PlayerTopStrip(
                    model: model,
                    caption: settings.hideSongStatus ? nil : (player.playingFrom?.shortCaption ?? song.albumName),
                    captionVisible: main,
                    onCaption: openPlaybackOrigin,
                    onClose: { router.nowPlaying.close() }
                )
                .gesture(dismissDrag)
                .dockPiece()
                Group {
                    if main {
                        mainBlock(hero: hero)
                    } else {
                        panelBlock
                    }
                }
                .frame(maxWidth: columnWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, NowPlayingLayout.gutter)
                // Away while the lyrics are being read (``PlayerPaneState/deckShown(picking:)``).
                // A pick owns the screen: the transport is hidden for as long as it is on, and a
                // scroll that would reveal it is refused (see the panel's lower-half tap), so
                // nothing brings the player back under somebody choosing lines.
                if deckShown || deckMounted {
                    PlayerDeck(song: song, model: model)
                        .frame(maxWidth: columnWidth)
                        .padding(.horizontal, NowPlayingLayout.gutter)
                        // Back on the artwork with the deck away, it arrives at its full height and
                        // fades up instead: the sleeve sizes itself against the deck's room, and
                        // sliding the deck up under it squeezed the artwork over the whole trip.
                        // Slower than the slide, and linear: eased, it was nearly up within a few
                        // frames and read as simply being there (Android's PLAYER_DECK_FADE_IN_MS).
                        // Leaving, it stays in the layout until it has no height left, as Android's
                        // does. Removed at the start, it stopped taking room at once: the lyrics
                        // grew down under a deck still on screen.
                        .modifier(PlayerDeckReveal(reveal: deckShown ? 1 : 0))
                        .animation(NowPlayingMotion.collapse, value: deckShown)
                        .transition(.asymmetric(
                            insertion: main ? AnyTransition.opacity.animation(.linear(duration: 0.7)) : .playerDeckSlide,
                            removal: .identity
                        ))
                }
            }
            .padding(.top, insets.top)
            .padding(.bottom, max(insets.bottom, 12) - 2)
            .dockFade()
            .zIndex(2)
            // On the backdrop, under the banner and the artwork overlay: the artwork stays sharp, and
            // the handle and caption above it are cut by the same edge instead of being shaded.
            DockEdgeShade()
                .zIndex(0.5)
        }
        .coordinateSpace(.named(Self.space))
        // The one real artwork, drawn over the faded player and placed by the dock.
        .overlayPreferenceValue(ArtworkSlotKey.self) { slots in
            artworkOverlay(slots, main: main, hero: hero)
        }
        .overlay { DockStandIns(controlsAway: !deckShown && !deckMounted) }
        .dockCard()
        .onChange(of: layoutDirection, initial: true) { _, direction in
            router.nowPlaying.opensAsCard = fillsWindow && direction == .leftToRight
                && UIDevice.current.userInterfaceIdiom == .phone
        }
        .onChange(of: heroMode, initial: true) { _, now in
            router.nowPlaying.reportBanner(now)
        }
        // A trip starting locks in the layout on screen at that moment.
        .onChange(of: router.nowPlaying.isMoving) { _, moving in
            if moving { router.nowPlaying.reportBanner(heroMode) }
        }
        .task(id: deckShown) {
            if deckShown {
                deckMounted = true
                return
            }
            try? await Task.sleep(for: .seconds(NowPlayingMotion.collapseDuration))
            if !Task.isCancelled { deckMounted = false }
        }
        .task(id: model.lyricsControlsIdleKey) {
            await model.hideLyricsControlsWhenIdle()
        }
        // Turned on with the deck away, VoiceOver would find no transport and no way to it.
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            if UIAccessibility.isVoiceOverRunning { model.setLyricsControls(open: true) }
        }
        .onChange(of: artworkDragging) { _, now in
            if !now { cancelArtworkDrag() }
        }
        .onChange(of: dismissDragging) { _, now in
            if !now { router.nowPlaying.abandonHold(settlingOpen: true) }
        }
        // The banner settles — and stays settled — once the cover has loaded or the clip has
        // painted a frame (NowPlayingScreen.kt's `LaunchedEffect(art.loaded, canvasRendered)`).
        // Fed from both so a clip that drops out does not fold the banner back into the sleeve.
        .onChange(of: model.artwork.loaded, initial: true) { _, loaded in
            model.hero.settle(artworkLoaded: loaded, canvasRendered: model.canvas.rendered)
        }
        .onChange(of: model.canvas.rendered, initial: true) { _, rendered in
            model.hero.settle(artworkLoaded: model.artwork.loaded, canvasRendered: rendered)
        }
    }

    // MARK: Geometry

    private var fillsWindow: Bool { NowPlayingLayout.fillsWindow(width: size.width) }

    // Keep the full-bleed cutoff independent of the room available for tablet artwork.
    private var artworkWidth: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 680 : NowPlayingLayout.maxWidth
    }

    private var columnWidth: CGFloat {
        model.panes.queueOpen && UIDevice.current.userInterfaceIdiom == .pad ? 720 : artworkWidth
    }

    /// The whole window: ``size`` leaves the status bar and the home bar out.
    private var screen: CGSize {
        CGSize(width: size.width + insets.leading + insets.trailing, height: size.height + insets.top + insets.bottom)
    }

    /// How far down the cover or the clip across the top reaches. The cover ends where Fill's does;
    /// a clip goes on to just above the title.
    private func heroHeight(clip: Bool) -> CGFloat {
        let cover = (screen.height * NowPlayingLayout.fillHeight).rounded()
        guard clip, sleeveFrame != .zero else { return cover }
        return min(sleeveFrame.maxY + Self.clipReach, (screen.height * NowPlayingLayout.clipHeight).rounded())
    }

    /// Whether the cover or the clip is across the top of the screen rather than in its square: Fill
    /// and Animated, once there is a cover. The banner stays once it has settled for this track, so
    /// the screen does not flip between the two.
    private var heroMode: Bool {
        guard fillsWindow, !song.isVideo else { return false }
        switch settings.playerBackground {
        case .fill, .animated:
            // The mini player's cover counts: the banner draws it until the player's own arrives.
            return model.hero.isHero(fullBleedArtwork: true, fillsWindow: true,
                                     artworkLoaded: model.artwork.loaded || artworkImage != nil,
                                     canvasRendered: false)
        case .still, .colors, .fluid, .visualiser: return false
        }
    }

    /// A sheet is over the player. The song's menu is not one: the background goes on behind it, so
    /// the styles picked there are seen at once.
    private var sheetCovers: Bool { model.sheet != nil && model.sheet != .songActions }

    private var artworkAspect: CGFloat {
        settings.thumbnailAspect(isVideo: song.isVideo)
    }

    // MARK: Backdrop

    private func backdrop(main: Bool, hero: Bool) -> some View {
        let style = settings.playerBackground
        let blurs = settings.lyricsCanvasBlurRadius > 0
        let lyrics = !main && model.panes.lyricsOpen
        let clip = lyrics && style == .animated ? model.canvas.canvas : nil
        return ZStack {
            PlayerBackgroundView(
                style: fillsWindow ? style : .still,
                url: PlayerArtworkLoader.url(for: song),
                image: artworkImage,
                screen: screen,
                hero: main && hero,
                sharpCover: lyrics && !blurs && !style.moves,
                // Held still on the way between the mini player and here.
                moving: moves && !router.nowPlaying.isMoving,
                bass: hearsBass
                    ? BassBeatFeed(listen: { player.setBassListening($0) }, latest: { player.latestBassEvent })
                    : nil,
                onMade: { logBackground($0, ms: $1) }
            )
            if let clip {
                PlayerCanvasBlurBackdrop(
                    canvas: clip.lyricsBackdropCanvas,
                    // The listener's intent, not whether audio is moving this instant: that flips
                    // with every stall while a song loads, and each flip redrew the backdrop and
                    // paused and restarted its clip.
                    isPlaying: player.playWhenReady,
                    pausedForTransition: router.nowPlaying.isMoving || sheetCovers,
                    blurRadius: CGFloat(settings.lyricsCanvasBlurRadius)
                )
                .transition(.opacity.animation(.easeInOut(duration: 0.36)))
            }
        }
        .onChange(of: moves, initial: true) { _, on in
            guard style.moves else { return }
            TrackLog.d("Player", on ? "the \(style.rawValue) background is moving"
                : "the \(style.rawValue) background is standing still", about: nil)
        }
        .onChange(of: hearsBass) { _, hears in
            guard style == .visualiser, player.signalPath != nil else { return }
            TrackLog.d("Player", hears ? "Visualiser: this song passes through the sound tools, so its beat is heard"
                : "Visualiser: this song's sound is left untouched, so there is no beat to read and it only flows", about: song.videoId)
        }
    }

    /// The beat detector sits in the sound tools. A lossless song that needs none of them plays
    /// around them, and asking the detector for beats 36 times a second then found nothing.
    private var hearsBass: Bool { player.signalPath == .processed }

    /// Whether a moving background moves right now: music playing, the player in front, and nothing
    /// asking the app to take it easy.
    private var moves: Bool {
        settings.playerBackground.moves && player.isPlaying && portraitScenePhase == .active && !reduceAnimation
            && !model.coverOpen && !sheetCovers
            && !DeviceStrain.shared.isHot && !DeviceStrain.shared.lowPowerMode
    }

    /// One line per song and style: what was behind the player, and what it was made of.
    private func logBackground(_ made: CoverBackdrop, ms: Int64) {
        router.nowPlaying.ground = made.ground
        let style = settings.playerBackground
        let key = "\(song.videoId)|\(style.rawValue)"
        guard Self.loggedBackground != key else { return }
        Self.loggedBackground = key
        let clip = style == .animated ? (model.canvas.canvas == nil ? ", no clip yet: Fill shows" : ", with its clip") : ""
        let took = ms > 0 ? "made in \(ms) ms" : "already made"
        TrackLog.d("Player", "player background: \(style.rawValue)\(clip) for '\(song.title)', \(took): \(made.summary)", about: song.videoId)
    }

    /// One line per clip: whose it is and its shape, so a log shows where the picture came from.
    private func logClip(aspect: CGFloat) {
        guard aspect > 0, let clip = model.canvas.canvas?.fullScreenClip, Self.loggedClip != clip.url else { return }
        Self.loggedClip = clip.url
        let shape: String = aspect < 0.95 ? "tall" : (aspect > 1.05 ? "wide" : "square")
        TrackLog.d("Player", "Animated background: clip from \(clip.origin), \(shape) (\(String(format: "%.2f", Double(aspect))) wide to 1 tall)",
                   about: song.videoId)
    }

    @MainActor private static var loggedClip: String?

    /// The last song and style ``logBackground(_:)`` wrote, across player openings.
    @MainActor private static var loggedBackground: String?

    /// The status bar always sits on light glyphs; this gradient gives them their contrast,
    /// following the cover's top band rather than flipping the glyphs per cover. A panel gets a
    /// modest floor.
    private func topScrim(main: Bool, hero: Bool) -> some View {
        let luminance = model.tint.topBandLuminance(for: PlayerArtworkLoader.url(for: song))
        let base = StatusBarContrast.topBandScrimAlpha(artworkLuminance: luminance)
        // The square cover's backgrounds are dark enough by themselves up there.
        let alpha = main ? (hero ? base : 0) : max(base, 0.25)
        let stops = (0..<8).map { index -> Gradient.Stop in
            let progress = Double(index) / 7
            return Gradient.Stop(color: .black.opacity(alpha * pow(1 - progress, 1.5)), location: progress)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: insets.top + PlayerTopStrip.height)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.3), value: alpha)
    }

    private var reduceAnimation: Bool { reduceMotion || settings.reduceAnimation }

    // MARK: Main block

    private func mainBlock(hero: Bool) -> some View {
        GeometryReader { geo in
            // With the lyric line switched off the cover takes its room: bigger, and midway between the
            // strip above and the title. Only the switch does it, so the cover keeps one size from song
            // to song whether or not a song has lyrics.
            let lined = settings.syncedLyrics && settings.playerLyricsLine
            let wide = geo.size.width + (lined ? Self.coverBleed : Self.bigCoverBleed) * 2
            let text = (lined ? PlayerLyricStrip.height : 0) + NowPlayingLayout.headerHeight + 4
            let tallest = max(geo.size.height - text - 34, NowPlayingLayout.thumbSize)
            let side = min(wide, tallest * artworkAspect)
            // What is left over goes above the cover, under it and under the lyric line.
            let spare = max(geo.size.height - side / artworkAspect - text, 0)
            VStack(spacing: 0) {
                Color.clear.frame(height: spare * (lined ? 0.34 : 0.5))
                sleeve(side: side)
                Color.clear.frame(height: spare * (lined ? 0.30 : 0.5))
                PlayerLyricStrip(session: model.lyrics, covered: hero) {
                    withAnimation(NowPlayingMotion.collapse) { model.panes.openLyrics() }
                }
                .frame(height: lined ? PlayerLyricStrip.height : 0)
                .dockPiece()
                .padding(.horizontal, -Self.coverBleed)
                Color.clear.frame(height: lined ? spare * 0.36 : 0)
                PlayerCredits(song: song, model: model)
                    .matchedGeometryEffect(id: "credits", in: namespace)
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .contentShape(Rectangle())
        .gesture(artworkDrag)
        // The title here and the one in the panel's header are two views: one has gone before the
        // other is up, or the name was read twice, one over the other, all the way across.
        .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.22).delay(0.14)),
                                removal: .opacity.animation(.linear(duration: 0.09))))
    }

    /// The card's place in the layout. The artwork itself is drawn by ``artworkOverlay``.
    private func sleeve(side: CGFloat) -> some View {
        Color.clear
            .frame(width: side, height: side / artworkAspect)
            .artworkSlot(.card)
            .contentShape(Rectangle())
            .onTapGesture { openCover() }
            .accessibilityElement()
            .accessibilityLabel("Cover")
            .accessibilityHint("Shows the cover on its own")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("nowPlaying.cover")
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(Self.space)) }) { frame in
                if frame != sleeveFrame { sleeveFrame = frame }
            }
            .overlay(alignment: .bottom) { skipHint(side: side) }
    }

    private func openCover() {
        guard !router.nowPlaying.isMoving, artworkImage != nil else { return }
        Haptics.shared.play(.tap)
        model.coverFrame = sleeveFrame
        model.coverOpen = true
        TrackLog.d("Player", "cover opened on its own for '\(song.title)'", about: song.videoId)
    }

    /// The cover as the player shows it: its own, or the mini player's until that is in memory.
    private var artworkImage: UIImage? {
        model.artwork.image ?? PlayerArtworkLoader.standIn(for: song)
    }

    /// The sleeve (the card, or the thumb over a panel), once, above the player and outside its
    /// fade. The banner is the sleeve's stand-in on the main pane.
    private func artworkOverlay(_ slots: [ArtworkSlot], main: Bool, hero: Bool) -> some View {
        let surface: ArtworkSurface = main ? .card : .thumb
        return GeometryReader { proxy in
            if let slot = slots.last(where: { $0.surface == surface }) {
                let rect = proxy[slot.bounds]
                let image = artworkImage
                let origin = proxy.frame(in: .global).origin
                let landing = main && hero
                    ? DockLanding(rect: CGRect(x: 0, y: 0, width: size.width, height: heroHeight(clip: model.canvas.rendered
                        && settings.playerBackground == .animated && model.canvas.canvas != nil)), hero: true)
                    : DockLanding(rect: rect.offsetBy(dx: origin.x, dy: origin.y), hero: false)
                let pose = main && !hero ? ArtworkPose(
                    scale: PlayerArtworkPose.portraitScale(isPlaying: player.playWhenReady),
                    offset: CGSize(width: PlayerSkipSwipe.artworkOffset(translation: model.swipeTranslation), height: -model.queuePull * 36)
                ) : .rest
                ZStack {
                    if !(main && hero) {
                        // The square cover never plays a clip: that is the Animated background's.
                        let sleeveCanvas = !main && model.panes.lyricsOpen ? model.canvas.canvas?.squareCoverArtwork : nil
                        PlayerSleeve(
                            image: image,
                            canvas: sleeveCanvas,
                            // Intent, as the pose above: see the lyrics backdrop.
                            isPlaying: player.playWhenReady,
                            pausedForTransition: router.nowPlaying.isMoving || sheetCovers,
                            onCanvasRendered: { model.canvas.rendered = $0 }
                        )
                        .docked(open: rect, shape: ArtworkShape(corner: main ? 12 : 6, castsShadow: image != nil), pose: pose)
                        // Chroma's: it settles without going past.
                        .animation(reduceAnimation ? nil : .spring(response: 0.31, dampingFraction: 1), value: player.playWhenReady)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        // It is floating over the darkened player while it is open on its own.
                        .opacity(model.coverOpen && main ? 0 : 1)
                    }
                    ArtworkFootOverlay(
                        song: song,
                        model: model,
                        rect: rect,
                        pose: pose,
                        visible: main
                    )
                }
                .onChange(of: landing, initial: true) { _, now in router.nowPlaying.landing = now }
            }
        }
    }

    /// A glyph under the sleeve that fades in with the drag to say which way a release would skip.
    @ViewBuilder
    private func skipHint(side: CGFloat) -> some View {
        let travel = abs(model.swipeTranslation)
        if travel > 1 {
            let towardsNext = PlayerSkipSwipe.outcome(translation: model.swipeTranslation > 0 ? PlayerSkipSwipe.threshold : -PlayerSkipSwipe.threshold,
                                                controlsLocked: false, rightToLeft: layoutDirection == .rightToLeft) == .next
            let enabled = towardsNext ? player.hasNext : player.hasPrevious
            Image(systemName: towardsNext ? AppSymbol.next : AppSymbol.previous)
                .flipsForRightToLeftLayoutDirection(true)
                .font(.footnote)
                .foregroundStyle(.white)
                .opacity(min(travel / PlayerSkipSwipe.threshold, 1) * (enabled ? 0.85 : 0.3))
                .offset(y: NowPlayingLayout.artTitleGap / 2 + 8)
                .accessibilityHidden(true)
        }
    }

    // MARK: Panel block

    private var panelBlock: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Color.clear
                    .trackThumbnailFrame(isVideo: song.isVideo, height: NowPlayingLayout.thumbSize)
                    .artworkSlot(.thumb)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(NowPlayingMotion.collapse) { model.panes.showMain() } }
                    .accessibilityElement()
                    .accessibilityLabel(L10n.nowPlaying)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { withAnimation(NowPlayingMotion.collapse) { model.panes.showMain() } }
                    .accessibilityIdentifier("nowPlaying.thumbnail")
                PlayerCredits(song: song, model: model, compact: true)
                    .matchedGeometryEffect(id: "credits", in: namespace)
            }
            .frame(height: 60)
            .padding(.top, 4)
            .contentShape(Rectangle())
            .gesture(dismissDrag)
            Group {
                if model.panes.lyricsOpen {
                    // Only the portrait player puts its deck away; the landscape one leaves the
                    // panel the defaults, controls always up, as Android's side panel does.
                    LyricsPanel()
                        .environment(\.lyricsPanelChrome, model.lyricsPanelChrome)
                        .modifier(LyricsArrival())
                        .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.3).delay(0.12)),
                                                removal: .opacity.animation(.easeInOut(duration: 0.16))))
                } else {
                    QueuePanel()
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The panel ends where the deck starts: the lyrics' loading skeleton (and a long list)
            // otherwise draws on over the scrubber and the transport. Top and bottom only: the
            // lyrics bleed sideways into the gutter (the bloom's room, Android's
            // bleedHorizontally), and a clip at the column cut the lit line's glow — and any
            // letter reaching past the edge — off on the left.
            .mask { Rectangle().padding(.horizontal, -NowPlayingLayout.gutter) }
            .dockPiece(.panel)
            .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.25)))
        }
        .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.26).delay(0.08)),
                                removal: .opacity.animation(.easeOut(duration: 0.14))))
    }

    // MARK: Gestures

    /// Sideways skips (the sleeve follows, damped); down closes the player; up pulls the queue in.
    private var artworkDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($artworkDragging) { _, state, _ in state = true }
            .onChanged { value in
                if dragAxis == nil {
                    dragAxis = abs(value.translation.width) > abs(value.translation.height) ? .horizontal : .vertical
                }
                switch dragAxis {
                case .horizontal:
                    tickAtSkip(from: model.swipeTranslation, to: value.translation.width)
                    model.swipeTranslation = value.translation.width
                case .vertical:
                    if value.translation.height > 0 {
                        router.nowPlaying.hold(offset: reach(value))
                        model.queuePull = 0
                    } else {
                        router.nowPlaying.hold(offset: 0)
                        model.queuePull = min(-value.translation.height / queueTravel, 1)
                    }
                case nil:
                    break
                }
            }
            .onEnded { value in
                defer { dragAxis = nil }
                switch dragAxis {
                case .horizontal:
                    endSwipe(value.translation.width)
                case .vertical:
                    endVertical(value)
                case nil:
                    break
                }
            }
    }

    /// The handle strip and the collapsed header: down closes the player; nothing else.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($dismissDragging) { _, state, _ in state = true }
            .onChanged { value in
                router.nowPlaying.hold(offset: max(reach(value), 0))
            }
            .onEnded { value in
                if PlayerVerticalDrag.outcome(translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height, queueTravel: 0) == .dismiss {
                    router.nowPlaying.close(velocity: value.velocity.height)
                } else {
                    router.nowPlaying.open(velocity: value.velocity.height)
                }
            }
    }

    /// A drag down's travel, scaled so the finger at the window's bottom is the player closed.
    private func reach(_ value: DragGesture.Value) -> CGFloat {
        let dock = router.nowPlaying
        return PlayerDockMotion.reach(value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
    }

    /// The artwork drag died without `onEnded`: the player was held part-way and the card was
    /// mid-swipe. Settle both back to rest.
    private func cancelArtworkDrag() {
        guard dragAxis != nil else { return }
        dragAxis = nil
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            model.swipeTranslation = 0
            model.queuePull = 0
        }
        router.nowPlaying.abandonHold(settlingOpen: true)
    }

    private var queueTravel: CGFloat {
        max(sleeveFrame.height - NowPlayingLayout.thumbSize, 1)
    }

    /// A tick as the finger passes the point where letting go skips, and again on its way back.
    private func tickAtSkip(from: CGFloat, to: CGFloat) {
        func skips(_ translation: CGFloat) -> Bool {
            switch PlayerSkipSwipe.outcome(translation: translation, controlsLocked: player.controlsLocked,
                                           rightToLeft: layoutDirection == .rightToLeft) {
            case .next: return player.hasNext
            case .previous: return player.hasPrevious
            case .blocked, .none: return false
            }
        }
        let now = skips(to)
        guard now != skips(from) else { return }
        Haptics.shared.play(.tick)
        TrackLog.d("Player", now ? "cover swipe: far enough to skip, ticked" : "cover swipe: back again, letting go stays here",
                   about: song.videoId)
    }

    private func endSwipe(_ translation: CGFloat) {
        switch PlayerSkipSwipe.outcome(translation: translation, controlsLocked: player.controlsLocked, rightToLeft: layoutDirection == .rightToLeft) {
        case .next:
            Haptics.shared.play(.skipNext)
            player.next()
        case .previous:
            Haptics.shared.play(.skipPrevious)
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .none:
            break
        }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 }
    }

    private func endVertical(_ value: DragGesture.Value) {
        switch PlayerVerticalDrag.outcome(translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height, queueTravel: queueTravel) {
        case .dismiss:
            router.nowPlaying.close(velocity: value.velocity.height)
        case .openQueue:
            Haptics.shared.play(.expand)
            withAnimation(NowPlayingMotion.collapse) {
                model.queuePull = 0
                model.panes.openQueue()
            }
        case .none:
            router.nowPlaying.open(velocity: value.velocity.height)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.queuePull = 0 }
        }
    }

    // MARK: Actions

    private func openPlaybackOrigin() {
        PlayerPlaybackOrigin.open(song: song, player: player, router: router, model: model)
    }
}

// MARK: - Deck motion

private extension AnyTransition {
    /// The deck going and coming under the lyrics (Android's `SlidingPlayerDeck`).
    static var playerDeckSlide: AnyTransition {
        .modifier(active: PlayerDeckReveal(reveal: 0), identity: PlayerDeckReveal(reveal: 1))
    }
}

/// One value owns both the deck's pixels and the room it takes: the deck reports that share of its
/// natural height and is drawn from its top, so its top slides down off the foot of the screen
/// while the panel above takes the freed height in step. A slide alone kept the full height until
/// the last frame; a slide and a resize as two motions drifted apart.
/// The lyrics come up from just under full size as the room for them opens, as PwEevee's
/// PlayerLyrics.x (codeboy2012, GPL-3.0) brings them in. Not when the player itself opens onto them.
private struct LyricsArrival: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    func body(content: Content) -> some View {
        let still = reduceMotion || settings.reduceAnimation
        content
            .scaleEffect(arrived || still ? 1 : 0.96)
            .onAppear {
                if still || router.nowPlaying.fraction < 1 {
                    arrived = true
                } else {
                    withAnimation(.easeInOut(duration: 0.3).delay(0.12)) { arrived = true }
                }
            }
    }
}

private struct PlayerDeckReveal: ViewModifier, Animatable {
    var reveal: CGFloat

    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    func body(content: Content) -> some View {
        let layout = PlayerDeckRevealLayout(reveal: reveal)
        return layout { content }
    }
}

private struct PlayerDeckRevealLayout: Layout {
    var reveal: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let deck = subviews.first else { return .zero }
        let size = deck.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: (size.height * min(max(reveal, 0), 1)).rounded())
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let deck = subviews.first else { return }
        let size = deck.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        // No translation of its own: the shrinking frame moves the deck's top.
        deck.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }
}
