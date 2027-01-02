import BitChordCore
import SwiftUI

// Ports ui/components/MiniPlayer.kt: the frosted bar above the tab bar. Play/pause, next, a
// horizontal swipe to change track, and a tap that opens Now Playing.

/// What a horizontal drag on the mini player does when it ends (Android's `miniPlayerTrackSwipe`):
/// left past the threshold is next, right is previous. Deciding on release means one long drag
/// never skips more than one track.
enum MiniPlayerSwipe: Hashable {
    case next
    case previous
    /// Past the threshold while a party host holds the controls: say so rather than skip.
    case blocked
    case none

    /// Android's `TRACK_SWIPE_THRESHOLD`.
    static let threshold: CGFloat = 72

    static func action(forTranslation dx: CGFloat, verticalTranslation dy: CGFloat = 0, locked: Bool, threshold: CGFloat = threshold) -> MiniPlayerSwipe {
        // A mostly vertical drag is someone scrolling the page behind the bar.
        guard abs(dx) > abs(dy) else { return .none }
        let crossed = dx <= -threshold || dx >= threshold
        if locked { return crossed ? .blocked : .none }
        if dx <= -threshold { return .next }
        if dx >= threshold { return .previous }
        return .none
    }
}

/// The mini player. Hosted natively inside iOS 26's `.tabViewBottomAccessory` (adapting between
/// `.expanded` and scroll-collapsed `.inline` densities) or as a standalone Liquid Glass capsule.
struct MiniPlayer: View {
    var glass = GlassAppearance()
    let tab: AppTab
    var inSystemAccessory: Bool = false
    var isInline: Bool = false

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var reducedMotion: Bool { reduceMotion || settings.reduceAnimation }

    @State private var dragOffset: CGFloat = 0
    /// How far a pull has raised the bar (a rubber band on the finger's travel).
    @State private var lift: CGFloat = 0
    @State private var axis: PlayerDockMotion.MiniAxis?
    @State private var slop: (y: CGFloat, began: Date)?
    /// True while the drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState private var dragging = false

    var body: some View {
        if let song = player.currentSong {
            content(song)
        }
    }

    private func content(_ song: Song) -> some View {
        let shape = Capsule(style: .continuous)
        let artSize: CGFloat = isInline ? 30 : (inSystemAccessory ? 34 : 40)
        let artCorner: CGFloat = isInline ? 6 : (inSystemAccessory ? 6.5 : AppTheme.artCorner)
        let leadingPad: CGFloat = isInline ? 12 : (inSystemAccessory ? 15 : 14)
        let trailingPad: CGFloat = isInline ? 6 : (inSystemAccessory ? 10 : 12)
        let verticalPad: CGFloat = isInline ? 4 : (inSystemAccessory ? 6 : 8)

        let row = HStack(spacing: isInline ? 8 : 10) {
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: artCorner)
                .trackThumbnailFrame(isVideo: song.isVideo, height: artSize)
                .overlay(
                    RoundedRectangle(cornerRadius: artCorner, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
                .opacity(router.nowPlaying.coversMiniArt ? 0 : 1)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                    router.nowPlaying.reportMiniArt(MiniArt(rect: rect, corner: artCorner), on: tab)
                    router.nowPlaying.reportBar { $0.cover = rect }
                }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    MiniPlayerTitle(
                        text: song.title,
                        font: AppTheme.Typeface.styled(.app(size: isInline ? 13 : (inSystemAccessory ? 14 : 16)), .semibold),
                        slides: isInline && player.playWhenReady && !router.nowPlaying.isPresented && !reducedMotion
                    )
                        .accessibilityIdentifier("miniPlayer.title")
                        .barPlace(\.title)
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 5) {
                    MiniPlayerQuality(isInline: isInline, places: true)
                        .layoutPriority(1)
                    Text(song.artist)
                        .font(isInline ? .app(size: 12) : (inSystemAccessory ? .app(size: 12.5) : AppTheme.Typeface.bodySmall))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("miniPlayer.artist")
                        .barPlace(\.artist)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .trailingEdgeFade(active: isInline)
            .offset(x: dragOffset * 0.35)

            playPauseButton
                .barPlace(\.play)
            if !isInline {
                nextButton
                    .barPlace(\.next)
            }
        }
        .padding(.leading, leadingPad)
        .padding(.trailing, trailingPad)
        .padding(.vertical, verticalPad)
        .overlay(alignment: .bottom) {
            if !isInline && !inSystemAccessory {
                MiniPlayerProgress()
                    .padding(.horizontal, 24)
                    .padding(.bottom, 2)
            }
        }
        .contentShape(shape)
        .barPlace(\.rect)
        .onChange(of: BarLook(inline: isInline, accessory: inSystemAccessory, shade: solidShade), initial: true) { _, look in
            router.nowPlaying.reportBar {
                $0.inline = look.inline
                $0.shade = look.shade
                $0.coverCorner = artCorner
                $0.titleSize = look.inline ? 13 : (look.accessory ? 14 : 16)
                $0.artistSize = look.inline ? 12 : (look.accessory ? 12.5 : 14)
                $0.playSize = look.inline ? 18 : 22
            }
        }
        .onTapGesture {
            // Deliberately silent (Android): the sheet rising is its own confirmation.
            router.nowPlaying.open()
        }
        .gesture(drag)
        .onChange(of: dragging) { _, now in
            guard !now, let cancelled = axis else { return }
            cancelDrag(cancelled)
        }
        .offset(y: -lift)
        .scaleEffect(dragging && !reducedMotion ? 1.015 : 1.0)
        .animation(reducedMotion ? nil : .spring(response: 0.28, dampingFraction: 0.72), value: dragging)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
        .accessibilityAction(named: Text(L10n.nowPlaying)) { router.nowPlaying.open() }

        return Group {
            if inSystemAccessory {
                row
                    .background {
                        if glass.solid {
                            shape.fill(settings.oledBlack(in: colorScheme) ? Color.black : Color(.secondarySystemBackground))
                        }
                    }
            } else {
                row
                    .background {
                        if glass.solid {
                            shape.fill(settings.oledBlack(in: colorScheme) ? Color.black : Color(.secondarySystemBackground))
                        } else if #available(iOS 26.0, *), glass.refracting {
                            shape.fill(Color.clear)
                                .glassEffect(.regular.interactive(), in: shape)
                        } else {
                            shape.fill(.regularMaterial)
                        }
                    }
                    .overlay {
                        if !glass.refracting {
                            shape.strokeBorder(AppTheme.glassEdgeColor, lineWidth: 0.5)
                        }
                    }
                    .clipShape(shape)
                    .padding(.horizontal, AppTheme.gutter)
                    .frame(maxWidth: AppTheme.floatingBarMaxWidth)
            }
        }
    }

    /// How dark the bar's one solid colour is; nil for glass and in the light theme.
    private var solidShade: Double? {
        guard glass.solid, colorScheme == .dark else { return nil }
        return settings.oledBlack(in: colorScheme) ? 0 : 28.0 / 255
    }

    private struct BarLook: Equatable {
        let inline: Bool
        let accessory: Bool
        let shade: Double?
    }

    @ViewBuilder
    private var nextButton: some View {
        Button {
            Haptics.shared.play(.skipNext)
            player.next()
        } label: {
            Image(systemName: AppSymbol.next)
                .flipsForRightToLeftLayoutDirection(true)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 38, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerGlyphButtonStyle())
        .disabled(player.controlsLocked)
        .opacity(player.controlsLocked ? 0.3 : 1)
        .accessibilityLabel(L10n.widgetNext)
        .accessibilityIdentifier("miniPlayer.next")
    }

    @ViewBuilder
    private var playPauseButton: some View {
        let slot: CGFloat = isInline ? 34 : 38
        if player.isBuffering && player.playWhenReady {
            ProgressView()
                .controlSize(isInline ? .small : .regular)
                .frame(width: slot, height: slot)
                .accessibilityIdentifier("miniPlayer.loading")
        } else {
            Button {
                Haptics.shared.play(player.playWhenReady ? .pause : .resume)
                player.togglePlayPause()
            } label: {
                Image(systemName: player.playWhenReady ? AppSymbol.pause : AppSymbol.play)
                    .font(.system(size: isInline ? 18 : 22, weight: .semibold))
                    .contentTransition(reducedMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: slot, height: slot)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlayerGlyphButtonStyle())
            .accessibilityLabel(player.playWhenReady ? L10n.pause : L10n.play)
            .accessibilityIdentifier("miniPlayer.playPause")
        }
    }

    /// The finger is read in the window's space because the bar itself moves under it.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                let dock = router.nowPlaying
                if axis == nil {
                    axis = PlayerDockMotion.miniAxis(value.translation, pullAllowed: dock.allowsPull)
                    slop = (value.translation.height, value.time)
                }
                switch axis {
                case .swipe:
                    dragOffset = value.translation.width
                case .pull:
                    dock.hold(offset: PlayerDockMotion.pullOffset(
                        value.translation.height, from: value.startLocation.y, travel: dock.travel))
                    lift = PlayerDockMotion.pullLift((slop?.y ?? 0) - value.translation.height)
                case .scroll, nil:
                    break
                }
            }
            .onEnded { value in
                defer { axis = nil; slop = nil }
                switch axis {
                case .swipe:
                    withAnimation(reducedMotion ? nil : .spring(duration: 0.25)) { dragOffset = 0 }
                    perform(MiniPlayerSwipe.action(
                        forTranslation: value.translation.width,
                        verticalTranslation: value.translation.height,
                        locked: player.controlsLocked
                    ))
                case .pull:
                    endPull(value)
                case .scroll, nil:
                    break
                }
            }
    }

    /// The drag died without `onEnded`. A pull raised the cover and nobody released it.
    private func cancelDrag(_ cancelled: PlayerDockMotion.MiniAxis) {
        axis = nil
        slop = nil
        switch cancelled {
        case .pull:
            withAnimation(reducedMotion ? nil : PlayerDockMotion.liftSpringBack) { lift = 0 }
            router.nowPlaying.abandonHold()
        case .swipe:
            withAnimation(reducedMotion ? nil : .spring(duration: 0.25)) { dragOffset = 0 }
        case .scroll:
            break
        }
    }

    private func endPull(_ value: DragGesture.Value) {
        let dock = router.nowPlaying
        withAnimation(reducedMotion ? nil : PlayerDockMotion.liftSpringBack) { lift = 0 }
        guard dock.isPresented else { return }
        let seconds = max(value.time.timeIntervalSince(slop?.began ?? value.time), 0.05)
        let release = PlayerDockMotion.pullRelease(
            offset: dock.travel * (1 - dock.fraction),
            travel: dock.travel,
            releaseVelocity: value.velocity.height,
            averageVelocity: (value.translation.height - (slop?.y ?? 0)) / seconds
        )
        if release.opens {
            dock.open(velocity: release.velocity)
        } else {
            dock.close(velocity: release.velocity)
        }
    }

    private func perform(_ action: MiniPlayerSwipe) {
        Self.perform(action, on: player)
    }

    /// Applies a swipe's outcome to the player (separate so tests can drive it).
    @MainActor
    static func perform(_ action: MiniPlayerSwipe, on player: PlayerController, haptics: Haptics? = nil) {
        let haptics = haptics ?? .shared
        switch action {
        case .next:
            haptics.play(.skipNext)
            player.next()
        case .previous:
            haptics.play(.skipPrevious)
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .none:
            break
        }
    }
}

/// The song's name. In the small bar one too long for its room slides to its end and back, so it can be
/// read whole, then rests; it draws nothing in between, or while the music is paused, the app is away
/// or the player is open. The slide is that of the small bar in PwEevee's NowPlayingBar.x
/// (codeboy2012, GPL-3.0).
private struct MiniPlayerTitle: View {
    let text: String
    let font: Font
    let slides: Bool

    private static let pointsPerSecond: Double = 32
    private static let pause: Double = 1.4
    private static let rest: Double = 5
    /// How far past its end it goes, clear of the bar's soft right edge.
    private static let clearance: CGFloat = 16

    @Environment(\.scenePhase) private var scenePhase
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var started: Date?

    private var moves: Bool { slides && scenePhase == .active && boxWidth > 0 && textWidth > boxWidth + 0.5 }

    private struct Run: Equatable {
        let text: String
        let moves: Bool
        let travel: CGFloat
    }

    var body: some View {
        let moves = self.moves
        let travel = max(textWidth - boxWidth, 0) + Self.clearance
        let run = Double(travel) / Self.pointsPerSecond
        Text(text)
            .font(font)
            .lineLimit(1)
            .opacity(moves ? 0 : 1)
            .overlay(alignment: .leading) {
                if moves {
                    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: started == nil)) { context in
                        let elapsed = started.map { context.date.timeIntervalSince($0) } ?? 0
                        let moved = travel * Self.way(elapsed, run: run)
                        Text(text)
                            .font(font)
                            .lineLimit(1)
                            .fixedSize()
                            .offset(x: -moved)
                            .frame(width: boxWidth, alignment: .leading)
                            .mask {
                                HStack(spacing: 0) {
                                    LinearGradient(colors: [.black.opacity(Double(1 - min(moved / 10, 1))), .black],
                                                   startPoint: .leading, endPoint: .trailing)
                                        .frame(width: 8)
                                    Rectangle().fill(.black)
                                }
                            }
                    }
                    .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { boxWidth = $0 }
            .background {
                Text(text).font(font).lineLimit(1).fixedSize().hidden().allowsHitTesting(false).accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { textWidth = $0 }
            }
            .accessibilityRepresentation { Text(text) }
            .task(id: Run(text: text, moves: moves, travel: travel)) {
                started = nil
                guard moves else { return }
                TrackLog.d("Player", "small mini player: '\(text)' is too long for its room and slides", about: nil)
                do {
                    try await Task.sleep(for: .seconds(Self.pause))
                    while true {
                        started = Date()
                        try await Task.sleep(for: .seconds(run * 2 + Self.pause))
                        started = nil
                        try await Task.sleep(for: .seconds(Self.rest))
                    }
                } catch {
                    // Another name or size, or nothing to slide: the next run starts over.
                }
            }
    }

    /// How much of the way it has gone, 0 to 1: there, a pause, and back.
    private static func way(_ elapsed: Double, run: Double) -> CGFloat {
        guard run > 0 else { return 0 }
        func eased(_ value: Double) -> CGFloat {
            let share = min(max(value, 0), 1)
            return CGFloat(share * share * (3 - 2 * share))
        }
        return elapsed < run + pause ? eased(elapsed / run) : 1 - eased((elapsed - run - pause) / run)
    }
}

/// Leave room for the artist when the system collapses the accessory or a translation runs long.
struct MiniPlayerQuality: View {
    let isInline: Bool
    /// The one in the bar, which says where it is; the open player draws another on its way down.
    var places = false
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var app

    var body: some View {
        if let badge = PlayerQuality.badge(player: player, app: app), let label = badge.miniPlayerLabel {
            HStack(spacing: isInline ? 1 : 3) {
                PlayerQualityGlyph(badge: badge, compact: true)
                if !isInline {
                    Text(label)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else if badge == .hiResLossless {
                    Image(systemName: "plus")
                }
            }
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.primary.opacity(0.12), in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(badge.playerLabel)
            .accessibilityIdentifier("miniPlayer.quality")
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                if places { router.nowPlaying.reportBar { $0.badge = rect } }
            }
            .onDisappear {
                if places { router.nowPlaying.reportBar { $0.badge = .zero } }
            }
        }
    }
}

/// Reads iOS 26's native `tabViewBottomAccessoryPlacement` environment so `MiniPlayer` morphs cleanly
/// between `.expanded` (resting bar) and `.inline` (compact pill beside collapsed tab/search orbs).
@available(iOS 26.0, *)
struct MiniPlayerAccessoryHost: View {
    let tab: AppTab
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayer(tab: tab, inSystemAccessory: true, isInline: placement == .inline)
    }
}

/// Tells the player where one piece of the bar is, for the card that opens out of it.
private struct BarPlace: ViewModifier {
    let piece: WritableKeyPath<MiniBar, CGRect>
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
            router.nowPlaying.reportBar { $0[keyPath: piece] = rect }
        }
    }
}

private extension View {
    func barPlace(_ piece: WritableKeyPath<MiniBar, CGRect>) -> some View { modifier(BarPlace(piece: piece)) }

    @ViewBuilder
    func trailingEdgeFade(active: Bool) -> some View {
        if active {
            mask {
                HStack(spacing: 0) {
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 14)
                }
            }
        } else {
            self
        }
    }
}

/// The thin progress line along the bottom of the mini player. Its own view so the four-times-a-
/// second position only redraws this, not the bar (PlayerConnection.kt's `PlaybackPosition`).
private struct MiniPlayerProgress: View {
    @Environment(PlayerController.self) private var player

    var body: some View {
        let duration = player.duration
        let position = player.position
        let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.primary.opacity(0.76))
                    .frame(width: proxy.size.width * fraction, height: 2)
            }
        }
        .frame(height: 2)
        .accessibilityElement()
        .accessibilityIdentifier("miniPlayer.progress")
        .accessibilityLabel(L10n.nowPlaying)
        .accessibilityValue(String(format: "%.1f", position))
    }
}
