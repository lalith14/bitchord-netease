import AVFoundation
import BitChordCore
import MediaPlayer
import PlaybackPolicy
import SwiftUI

// Ports ui/player/PlayerThinSlider.kt (Apple Music's hairline scrubber) and PlayerControls.kt: the
// scrubber with its times and quality badge, the transport, the volume row, the round glyphs, the
// lyrics / output / queue row with its capsules, the output caption, the marquee credits. The
// player is drawn in white alphas over its artwork-coloured backdrop whatever the app's theme, as
// on Android and in Apple Music.

/// Apply additive artwork color only to the foreground, leaving glass and button states intact.
private struct ArtworkInk: ViewModifier {
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let darkMenu: Bool

    func body(content: Content) -> some View {
        let blend = settings?.disableBlendEffects == false && !reduceTransparency && contrast != .increased
            && (!darkMenu || scheme == .dark)
        content
            .opacity(blend ? 0.88 : 1)
            .blendMode(blend ? .plusLighter : .normal)
    }
}

extension View {
    func artworkInk(darkMenu: Bool = false) -> some View {
        modifier(ArtworkInk(darkMenu: darkMenu))
    }
}

// MARK: - Thin slider

/// A hairline capsule with no thumb that thickens under the finger and settles back on release.
/// One gesture takes taps and drags alike.
struct PlayerThinSlider: View {
    var value: Double
    var onChange: (Double) -> Void
    var onEnd: () -> Void = {}
    /// The drag was taken away (a system gesture, the view covered) without a release.
    var onCancel: () -> Void = {}
    /// A travelling sheen across the whole bar while a version switch fetches and measures the
    /// other cut: a wait with no fraction to draw, shown on the bar itself rather than beside it.
    var loading = false
    /// The span, as fractions of the track, the next Automix transition is planned to occupy —
    /// drawn as a brighter stretch of the unplayed bar.
    var transitionWindow: ClosedRange<Double>?
    var idleHeight: CGFloat = 7
    var activeHeight: CGFloat = 12

    @State private var dragging = false
    /// Resets on its own when the system takes the touch away, which `onEnded` never hears about.
    @GestureState private var touching = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = dragging ? activeHeight : idleHeight
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.26))
                if let window = transitionWindow, window.upperBound > window.lowerBound {
                    let from = width * min(max(window.lowerBound, 0), 1)
                    let to = width * min(max(window.upperBound, 0), 1)
                    Capsule().fill(Color.white.opacity(0.5))
                        .frame(width: max(to - from, 0))
                        .offset(x: from)
                }
                let filled = width * min(max(value, 0), 1)
                if filled > 0 && !loading {
                    Capsule().fill(Color.white.opacity(0.92))
                        .frame(width: min(max(filled, height), width))
                        .transition(.opacity)
                }
                if loading {
                    SliderSheen(reduceMotion: reduceMotion)
                        .clipShape(Capsule())
                        .transition(.opacity)
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, touching, _ in touching = true }
                    .onChanged { gesture in
                        dragging = true
                        onChange(min(max(gesture.location.x / width, 0), 1))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd()
                    }
            )
            .onChange(of: touching) { _, now in
                guard !now, dragging else { return }
                dragging = false
                onCancel()
            }
        }
        // Drawn and read left to right whatever the language, as Android's canvas-drawn bar is:
        // mirrored, the fill grew from the right while the finger was still read from the left.
        .environment(\.layoutDirection, .leftToRight)
        .frame(height: activeHeight + 22)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: dragging)
        .animation(.easeInOut(duration: 0.45), value: loading)
    }
}

/// A band at the progress fill's brightness sweeping the bar about once a second, reversing at each
/// end rather than jumping back to the start.
private struct SliderSheen: View {
    let reduceMotion: Bool

    var body: some View {
        // A soft sweep: 30 frames a second is plenty, and at the display's full rate (120 on
        // ProMotion) it rebuilt this view every frame while a song loaded, beside everything else.
        TimelineView(.animation(minimumInterval: PlayerShimmerText.frameInterval, paused: reduceMotion)) { context in
            GeometryReader { proxy in
                let band = proxy.size.width * 0.34
                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2)
                // Held still in the middle under Reduce Motion: a paused sweep froze wherever the
                // clock happened to be, sometimes off the end of the bar.
                let t = reduceMotion ? 0.5 : (cycle < 1 ? cycle : 2 - cycle)
                let x = -band + t * (proxy.size.width + band)
                LinearGradient(colors: [.clear, .white.opacity(0.92), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: x)
            }
        }
    }
}

// MARK: - Scrubber

/// The seek bar, and under it the elapsed time, what is really playing ("FLAC · 24-bit · 96 kHz")
/// and the remaining or total time. Its own view: the position ticks four times a second and only
/// this should redraw with it.
struct PlayerScrubberView: View {
    let scrub: PlayerScrub
    var loading = false
    /// The measured format, or nil until the decoder has reported on this song.
    var audioLine: String?
    /// Opens the full audio details.
    var onAudioLine: () -> Void = {}

    @Environment(PlayerController.self) private var player
    @State private var feel = ScrubFeel()

    var body: some View {
        let length = player.duration
        let duration = length.isFinite ? max(length, 0) : 0
        let shown = scrub.shown(position: player.position, duration: duration)
        let labels = PlayerTime.labels(fraction: shown, duration: duration)
        let showTotal = player.settings.showTotalDuration
        let trailing = showTotal ? PlayerTime.format(duration) : labels.remaining
        // VoiceOver says “remaining” in the selected language, so omit the visual minus sign.
        let spokenTime = String(trailing.trimmingPrefix("-"))
        let window = scrub.scrubbing ? nil : player.engine.transitionWindow.map { $0.start...$0.end }
        VStack(spacing: 0) {
            PlayerThinSlider(
                value: shown,
                onChange: {
                    let began = !scrub.scrubbing
                    scrub.drag(to: $0)
                    feel.move(to: scrub.value, began: began)
                },
                onEnd: {
                    let fraction = scrub.release()
                    feel.release(at: fraction, about: player.currentSong?.videoId)
                    player.seek(to: fraction * max(player.duration, 0))
                },
                onCancel: { scrub.cancel() },
                loading: loading,
                transitionWindow: window
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.nowPlaying)
            .accessibilityValue(duration > 0
                ? L10n.playbackProgress(elapsed: labels.elapsed, trailing: spokenTime, showTotal: showTotal)
                : labels.elapsed)
            .accessibilityAdjustableAction { direction in
                let step: TimeInterval = 10
                let target = direction == .increment ? player.position + step : max(player.position - step, 0)
                player.seek(to: min(target, duration))
            }
            .accessibilityIdentifier("nowPlaying.scrubber")
            .dockPiece()
            ZStack {
                HStack {
                    Text(labels.elapsed)
                    Spacer()
                    Text(duration > 0 ? trailing : "--:--")
                }
                .font(.app(size: 11).monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
                .accessibilityHidden(true)
                .dockPiece()
                PlayerAudioLine(song: player.currentSong, line: audioLine, onTap: onAudioLine)
                    .padding(.horizontal, 44)
                    .dockFlight(.audio, font: 11)
            }
            .frame(height: 17)
            .offset(y: -9)
        }
        .onChange(of: player.position) { _, position in
            scrub.positionDidChange(position, duration: duration)
        }
        .onChange(of: player.currentSong.map { "\($0.id)|\($0.videoId)" } ?? "") {
            scrub.trackDidChange()
        }
    }
}

/// What a drag along the seek bar feels like: a tap as the finger takes it, a tick at every tenth of
/// the song, a bump at each end and a soft tap as it lets go. The steps are those of PwEevee's
/// ControlHaptics.x (codeboy2012, GPL-3.0).
@MainActor
private final class ScrubFeel {
    /// This close to an end is the end, as a share of the song.
    private static let edge = 0.005
    /// How far past a tenth the finger has to be, so one resting on it doesn't rattle.
    private static let slack = 0.004

    private var tenth = 0
    private var atEdge = false
    private var ticks = 0

    private static func part(_ fraction: Double) -> Int { Int(min(max(fraction, 0), 0.9999) * 10) }

    func move(to fraction: Double, began: Bool) {
        let edge = fraction <= Self.edge || fraction >= 1 - Self.edge
        if began {
            tenth = Self.part(fraction)
            atEdge = edge
            ticks = 0
            Haptics.shared.play(.scrubGrab)
            return
        }
        if edge {
            if !atEdge { Haptics.shared.play(.scrubEdge) }
            atEdge = true
            tenth = Self.part(fraction)
            return
        }
        atEdge = false
        let now = Self.part(fraction)
        guard now != tenth, abs(fraction - Double(max(now, tenth)) / 10) >= Self.slack else { return }
        tenth = now
        ticks += 1
        Haptics.shared.play(.tick)
    }

    func release(at fraction: Double, about videoId: String?) {
        Haptics.shared.play(.scrubRelease)
        TrackLog.d("Player", "seek bar let go at \(Int((fraction * 100).rounded()))% of the song after \(ticks) ticks", about: videoId)
    }
}

/// What is really playing, between the two times. Logs, once per song, what it showed and how long
/// after the song came up the measured figures replaced "Reading audio…".
struct PlayerAudioLine: View {
    let song: Song?
    let line: String?
    let onTap: () -> Void

    @State private var shownSince = Date()
    @State private var loggedFor: String?

    var body: some View {
        Button {
            Haptics.shared.play(.tap)
            onTap()
        } label: {
            Text(line ?? "Reading audio…")
                .font(.app(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(line == nil ? 0.4 : 0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                // A taller touch than the words are.
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.25), value: line)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nowPlaying.nerdStats")
        .accessibilityHint("Shows the full audio details")
        .onChange(of: song?.videoId, initial: true) { _, _ in shownSince = Date() }
        .onChange(of: line, initial: true) { _, now in
            guard let now, let song, loggedFor != song.videoId else { return }
            loggedFor = song.videoId
            let wait = Date().timeIntervalSince(shownSince)
            TrackLog.d("Player", String(format: "audio line between the times for '%@': %@ (measured %.1f s after the song came up)",
                                        song.title, now, wait), about: song.videoId)
        }
    }
}

/// Mirrored filled D shapes with the gap kept clear on glass.
private struct DolbyBadge: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for side in [CGFloat(1), -1] {
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: rect.midX + side * (x - 0.5) * rect.width, y: rect.minY + y * rect.height)
            }
            path.move(to: point(0, 0))
            path.addLine(to: point(0.15, 0))
            path.addCurve(to: point(0.433, 0.5), control1: point(0.305, 0), control2: point(0.433, 0.225))
            path.addCurve(to: point(0.15, 1), control1: point(0.433, 0.775), control2: point(0.305, 1))
            path.addLine(to: point(0, 1))
            path.closeSubpath()
        }
        return path
    }
}

struct PlayerQualityGlyph: View {
    let badge: PlaybackQualityBadge
    var compact = false

    var body: some View {
        Group {
            switch badge {
            case .dolbyAtmos:
                DolbyBadge().frame(width: compact ? 10 : 13, height: compact ? 7 : 9)
            case .lossless, .hiResLossless, .upgrading:
                Image("ic_lossless")
                    .resizable()
                    .frame(width: 15, height: 8)
            case .highQuality, .mediumQuality, .dataSaver, .eac3:
                Image(systemName: "headphones").font(.caption2.weight(.semibold))
            }
        }
        .accessibilityHidden(true)
    }
}

enum PlayerShimmerText {
    /// The frame rate every decorative sweep in the player is drawn at (the seek bar's sheen, the
    /// lyrics skeleton): smooth for a slow band of light, and a quarter of the work of redrawing it
    /// on every frame of a 120 Hz display.
    static let frameInterval: TimeInterval = 1.0 / 30
}

// MARK: - Transport

/// Shuffle and repeat either side of the transport.
struct PlayerTransportFlanks {
    var shuffleEnabled: Bool
    var repeatMode: RepeatMode
    var onToggleShuffle: () -> Void
    var onCycleRepeat: () -> Void
}

/// Previous, play/pause, next. `compact` is the landscape player on a phone.
struct PlayerTransportRow: View {
    @Environment(\.playerControlScale) private var controlScale
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var shuffleTaps = PlayerTapThrottle(window: PlayerTapThrottle.shuffle)
    var isPlaying: Bool
    /// While the stream resolves and buffers, the play glyph would be a lie.
    var isLoading: Bool
    var previousEnabled: Bool
    var nextEnabled: Bool
    var compact = false
    /// Shuffle and repeat on the outside ends, or nil for the three buttons alone.
    var flanks: PlayerTransportFlanks? = nil
    var onPrevious: () -> Void
    var onPlayPause: () -> Void
    var onNext: () -> Void

    var body: some View {
        let skip: CGFloat = compact ? 30 : 34 * controlScale
        let play: CGFloat = compact ? 40 : 46 * controlScale
        let touch: CGFloat = compact ? 64 : 84 * controlScale
        HStack {
            if let flanks {
                flankButton(on: flanks.shuffleEnabled,
                            label: flanks.shuffleEnabled ? L10n.shuffleOn : L10n.shuffleOff,
                            identifier: "nowPlaying.transportShuffle") {
                    guard shuffleTaps.allow() else { return }
                    Haptics.shared.play(flanks.shuffleEnabled ? .toggleOff : .toggleOn)
                    flanks.onToggleShuffle()
                } glyph: {
                    Image(systemName: AppSymbol.shuffle).font(.system(size: 20 * controlScale, weight: .medium))
                }
                .offset(x: layoutDirection == .rightToLeft ? 11 : -11)
            }
            Spacer(minLength: 0)
            Button {
                Haptics.shared.play(.skipPrevious)
                onPrevious()
            } label: {
                Image(systemName: AppSymbol.previous)
                    .flipsForRightToLeftLayoutDirection(true)
                    .font(.system(size: skip))
                    .frame(width: touch * 0.75, height: touch)
            }
            .disabled(!previousEnabled)
            .opacity(previousEnabled ? 1 : 0.3)
            .accessibilityLabel(L10n.widgetPrevious)
            .accessibilityIdentifier("nowPlaying.previous")
            .dockPiece()
            Spacer(minLength: 0)
            ZStack {
                if isLoading {
                    ProgressView().controlSize(.large).tint(.white)
                } else {
                    Button {
                        Haptics.shared.play(isPlaying ? .pause : .resume)
                        onPlayPause()
                    } label: {
                        Image(systemName: isPlaying ? AppSymbol.pause : AppSymbol.play)
                            .font(.system(size: play))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: touch, height: touch)
                    }
                    .accessibilityLabel(isPlaying ? L10n.pause : L10n.play)
                    .accessibilityIdentifier("nowPlaying.playPause")
                }
            }
            .frame(width: touch, height: touch)
            .dockFlight(.play, font: play)
            Spacer(minLength: 0)
            Button {
                Haptics.shared.play(.skipNext)
                onNext()
            } label: {
                Image(systemName: AppSymbol.next)
                    .flipsForRightToLeftLayoutDirection(true)
                    .font(.system(size: skip))
                    .frame(width: touch * 0.75, height: touch)
            }
            .disabled(!nextEnabled)
            .opacity(nextEnabled ? 1 : 0.3)
            .accessibilityLabel(L10n.widgetNext)
            .accessibilityIdentifier("nowPlaying.next")
            .dockFlight(.next, font: skip)
            Spacer(minLength: 0)
            if let flanks {
                flankButton(on: flanks.repeatMode != .off, label: PlayerRepeatText.label(flanks.repeatMode),
                            identifier: "nowPlaying.transportRepeat") {
                    // Three states, so the buzz tracks the edges of the cycle.
                    switch flanks.repeatMode {
                    case .off: Haptics.shared.play(.toggleOn)
                    case .one: Haptics.shared.play(.toggleOff)
                    case .all: Haptics.shared.play(.select)
                    }
                    flanks.onCycleRepeat()
                } glyph: {
                    PlayerRepeatGlyph(one: flanks.repeatMode == .one)
                        .frame(width: 24 * controlScale, height: 22 * controlScale)
                }
                .offset(x: layoutDirection == .rightToLeft ? -11 : 11)
            }
        }
        .buttonStyle(PlayerGlyphButtonStyle())
        .foregroundStyle(.white)
        .artworkInk()
        .animation(.easeOut(duration: 0.2), value: previousEnabled)
        .animation(.easeOut(duration: 0.2), value: nextEnabled)
    }
}

extension PlayerTransportRow {
    /// Shuffle or repeat at an end of the row: white, and green with a dot under it while on.
    fileprivate func flankButton<Glyph: View>(on: Bool, label: String, identifier: String, action: @escaping () -> Void,
                                              @ViewBuilder glyph: () -> Glyph) -> some View {
        Button(action: action) {
            glyph()
                .foregroundStyle(on ? PlayerPalette.on : .white)
                .overlay(alignment: .bottom) {
                    Circle()
                        .fill(PlayerPalette.on)
                        .frame(width: 4, height: 4)
                        .offset(y: 8)
                        .opacity(on ? 1 : 0)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .animation(.easeOut(duration: 0.2), value: on)
        .dockPiece()
    }
}

/// The one colour the player's controls use besides white.
enum PlayerPalette {
    /// On: shuffle, repeat, and a song that is in your liked songs.
    static let on = Color(red: 51 / 255, green: 238 / 255, blue: 0)
}

// MARK: - Drawn glyphs

/// A rounded box with an arrow turning back under it, and a 1 in it for repeating one song.
struct PlayerRepeatGlyph: View {
    var one = false

    var body: some View {
        Arrow()
            .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            .overlay {
                if one {
                    Text(verbatim: "1").font(.app(size: 10, weight: .heavy)).offset(y: -1.5)
                }
            }
    }

    private struct Arrow: Shape {
        func path(in rect: CGRect) -> Path {
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + y / 22 * rect.height)
            }
            var path = Path()
            path.move(to: at(9, 18))
            path.addLine(to: at(6.5, 18))
            path.addQuadCurve(to: at(2.5, 14), control: at(2.5, 18))
            path.addLine(to: at(2.5, 7))
            path.addQuadCurve(to: at(6.5, 3), control: at(2.5, 3))
            path.addLine(to: at(17.5, 3))
            path.addQuadCurve(to: at(21.5, 7), control: at(21.5, 3))
            path.addLine(to: at(21.5, 14))
            path.addQuadCurve(to: at(17.5, 18), control: at(21.5, 18))
            path.addLine(to: at(13, 18))
            path.move(to: at(16.2, 14.8))
            path.addLine(to: at(13, 18))
            path.addLine(to: at(16.2, 21.2))
            return path
        }
    }
}

/// A phone and a speaker: where the sound goes.
struct PlayerDevicesGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + y / 24 * rect.height)
        }
        let unit = rect.width / 24
        var path = Path()
        path.move(to: at(9, 4))
        path.addLine(to: at(4.5, 4))
        path.addQuadCurve(to: at(2.5, 6), control: at(2.5, 4))
        path.addLine(to: at(2.5, 15))
        path.addQuadCurve(to: at(4.5, 17), control: at(2.5, 17))
        path.addLine(to: at(8, 17))
        path.move(to: at(5.5, 20.5))
        path.addLine(to: at(8, 20.5))
        path.addRoundedRect(in: CGRect(origin: at(12, 3.5), size: CGSize(width: 9.5 * unit, height: 17 * unit)),
                            cornerSize: CGSize(width: 2 * unit, height: 2 * unit))
        path.addEllipse(in: CGRect(origin: at(14.35, 12), size: CGSize(width: 4.8 * unit, height: 4.8 * unit)))
        path.addEllipse(in: CGRect(origin: at(16.3, 7), size: CGSize(width: 0.9 * unit, height: 0.9 * unit)))
        return path
    }
}

/// The song on top and the lines waiting under it.
struct PlayerQueueGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 24 * rect.width, y: rect.minY + y / 24 * rect.height)
        }
        let unit = rect.width / 24
        var path = Path()
        path.addRoundedRect(in: CGRect(origin: at(3.5, 4), size: CGSize(width: 17 * unit, height: 5.4 * unit)),
                            cornerSize: CGSize(width: 2.7 * unit, height: 2.7 * unit))
        path.move(to: at(3.5, 14.6))
        path.addLine(to: at(20.5, 14.6))
        path.move(to: at(3.5, 19.6))
        path.addLine(to: at(20.5, 19.6))
        return path
    }
}

/// A glyph that dips when pressed, with a soft disc behind it, as Apple Music's transport does.
struct PlayerGlyphButtonStyle: ButtonStyle {
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let animate = !settings.reduceAnimation && !reduceMotion
        configuration.label
            .background(
                Circle()
                    .fill(.foreground.opacity(configuration.isPressed ? 0.12 : 0))
                    .padding(6)
            )
            .scaleEffect(animate && configuration.isPressed ? 0.86 : 1)
            .animation(animate ? .spring(response: 0.3, dampingFraction: 0.6) : nil, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

// MARK: - Volume

/// The system volume between its two speaker glyphs. Draws Android's crisp `ThinSlider` directly
/// while syncing live with `AVAudioSession.outputVolume` and forwarding drags to `MPVolumeView`'s
/// internal `UISlider` so hardware volume changes on device and stays visible in all environments.
struct PlayerVolumeRow: View {
    var onDraggingChange: (Bool) -> Void = { _ in }
    @State private var volumeLevel: Double = Double(AVAudioSession.sharedInstance().outputVolume)

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: volumeLevel <= 0.005 ? "speaker.slash.fill" : "speaker.fill")
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 16)
            PlayerSystemVolumeSlider(onDraggingChange: onDraggingChange) { level in
                volumeLevel = level
            }
            .frame(height: 32)
            Image(systemName: "speaker.wave.3.fill")
                .frame(width: 18)
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.55))
        .artworkInk()
        .accessibilityElement(children: .contain)
    }
}

struct PlayerSystemVolumeSlider: View {
    /// A finger landed on the bar (true) or let go of it (false).
    var onDraggingChange: (Bool) -> Void = { _ in }
    var onLevelChange: (Double) -> Void = { _ in }
    var idleHeight: CGFloat = 6
    var activeHeight: CGFloat = 10

    @State private var observer = SystemVolumeObserver()
    @State private var dragging = false
    @State private var dragLevel: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var requestedVolume: Float?

    private var shownLevel: Double {
        dragging ? dragLevel : observer.level
    }

    var body: some View {
        ZStack {
            // Keep a minimal non-zero-alpha `CentredVolumeView` mounted in the window hierarchy so
            // iOS exposes the system `UISlider` handle for hardware volume updates.
            HiddenSystemVolumeBridge(requestedVolume: $requestedVolume, onDraggingChange: onDraggingChange)
                .frame(width: 44, height: 28)
                .opacity(0.011)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            PlayerThinSlider(
                value: shownLevel,
                onChange: { next in
                    if !dragging {
                        dragging = true
                        onDraggingChange(true)
                    }
                    dragLevel = next
                    requestedVolume = Float(next)
                    onLevelChange(next)
                },
                onEnd: {
                    dragging = false
                    onDraggingChange(false)
                },
                onCancel: {
                    dragging = false
                    onDraggingChange(false)
                },
                idleHeight: idleHeight,
                activeHeight: activeHeight
            )
        }
        .onAppear {
            observer.start()
            onLevelChange(observer.level)
        }
        .onChange(of: observer.level) { _, newLevel in
            guard !dragging else { return }
            dragLevel = newLevel
            onLevelChange(newLevel)
        }
        .onDisappear {
            observer.stop()
            if dragging {
                dragging = false
                onDraggingChange(false)
            }
        }
        .accessibilityLabel("Volume")
        .accessibilityValue("\(Int((shownLevel * 100).rounded()))%")
    }

    /// No knob at all: a 1×1 clear point. Kept for `CentredVolumeView` / unit tests.
    static func thumb() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }
}

@MainActor
@Observable
private final class SystemVolumeObserver {
    private(set) var level: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    @ObservationIgnored private var volumeObservation: NSKeyValueObservation?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?

    func start() {
        guard volumeObservation == nil else { return }
        let session = AVAudioSession.sharedInstance()
        level = Double(session.outputVolume)
        volumeObservation = session.observe(\.outputVolume, options: [.initial, .new]) { [weak self] audioSession, _ in
            let current = Double(audioSession.outputVolume)
            DispatchQueue.main.async {
                self?.level = current
            }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let current = Double(AVAudioSession.sharedInstance().outputVolume)
            MainActor.assumeIsolated {
                self?.level = current
            }
        }
    }

    func stop() {
        volumeObservation?.invalidate()
        volumeObservation = nil
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
            self.routeObserver = nil
        }
    }
}

private struct HiddenSystemVolumeBridge: UIViewRepresentable {
    @Binding var requestedVolume: Float?
    var onDraggingChange: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> CentredVolumeView {
        let view = CentredVolumeView(frame: CGRect(x: 0, y: 0, width: 44, height: 28))
        view.onDraggingChange = onDraggingChange
        return view
    }

    func updateUIView(_ view: CentredVolumeView, context: Context) {
        view.onDraggingChange = onDraggingChange
        guard let target = requestedVolume else { return }
        if let slider = view.subviews.compactMap({ $0 as? UISlider }).first,
           abs(slider.value - target) > 0.002 {
            slider.setValue(target, animated: false)
            slider.sendActions(for: .valueChanged)
        }
        DispatchQueue.main.async {
            if requestedVolume == target {
                requestedVolume = nil
            }
        }
    }

    static func dismantleUIView(_ view: CentredVolumeView, coordinator: ()) {
        view.onDraggingChange(false)
    }
}

/// MPVolumeView lays its slider at the top of its bounds, at the slider's own height, so in the
/// 32 pt row the bar rode above the speaker glyphs' centre. The slider's place is the
/// view's documented override point; here it moves to the vertical centre.
final class CentredVolumeView: MPVolumeView {
    var onDraggingChange: (Bool) -> Void = { _ in }

    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        Self.centred(super.volumeSliderRect(forBounds: bounds), in: bounds)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // MPVolumeView builds its own slider, and builds it again on a route change, so every
        // slider it holds is asked on every layout to report its touches, once.
        for slider in subviews.compactMap({ $0 as? UISlider }) where !slider.allTargets.contains(self) {
            slider.addTarget(self, action: #selector(touchBegan), for: .touchDown)
            slider.addTarget(self, action: #selector(touchEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
    }

    /// A slider rebuilt from under the finger never reports the touch ending: let go for it.
    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        if (subview as? UISlider)?.isTracking == true { onDraggingChange(false) }
    }

    @objc private func touchBegan() { onDraggingChange(true) }
    @objc private func touchEnded() { onDraggingChange(false) }

    /// `rect` moved up or down until its centre sits on `bounds`' centre line; x and size kept.
    static func centred(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        rect.offsetBy(dx: 0, dy: bounds.midY - rect.midY)
    }
}

// MARK: - Round glyphs

/// A see-through circle with a glyph in it: the player's way out and its menu, at the top.
struct PlayerCircleGlyph: View {
    let symbol: String
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            // No replace effect: it drew the old glyph off its circle while the player was moving.
            .contentTransition(.identity)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(0.15)))
            .frame(width: max(size, 44), height: max(size, 44))
            .contentShape(Circle())
    }
}

/// Whether the song is in your liked songs: a green disc with a tick, or a ring with a plus.
struct PlayerSavedGlyph: View {
    let saved: Bool
    var size: CGFloat = 29

    var body: some View {
        Group {
            if saved {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.48, weight: .heavy))
                    .foregroundStyle(.black)
                    .frame(width: size, height: size)
                    .background(Circle().fill(PlayerPalette.on))
            } else {
                Image(systemName: "plus")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.18), value: saved)
    }
}

// MARK: - Tap windows

/// Drops a tap that lands inside the window of the last one. Toggling shuffle replaces the upcoming
/// stretch of the queue, and AutoPlay's work is heavier still: one tap is all a toggle can usefully
/// mean in that window, so the rest are dropped, haptic included (PlayerControls.kt).
struct PlayerTapThrottle {
    static let shuffle: TimeInterval = 0.4
    static let autoplay: TimeInterval = 0.7

    let window: TimeInterval
    private var last: Date?

    init(window: TimeInterval) {
        self.window = window
    }

    mutating func allow(now: Date = Date()) -> Bool {
        if let last, now.timeIntervalSince(last) < window { return false }
        last = now
        return true
    }
}

// MARK: - Lyrics / output / queue row

/// Output stays available in both layouts while Queue shows the playback controls inline.
struct PlayerActionRow: View {
    @Environment(AppSettings.self) private var settings
    let panes: PlayerPaneState
    var shuffleEnabled: Bool
    var repeatMode: RepeatMode
    var autoplayEnabled: Bool
    var party: PlayerPartyBadge
    var onToggleLyrics: () -> Void
    var onToggleQueue: () -> Void
    var onToggleShuffle: () -> Void
    var onCycleRepeat: () -> Void
    var onToggleAutoplay: () -> Void
    var onOpenOutput: () -> Void
    var onParty: () -> Void
    var controlsLocked = false

    private var queueStatus: String {
        guard !panes.queueOpen else { return "" }
        var labels: [String] = []
        if shuffleEnabled { labels.append(L10n.shuffleOn) }
        if repeatMode != .off { labels.append(PlayerRepeatText.label(repeatMode)) }
        if autoplayEnabled { labels.append(L10n.autoplayOn) }
        return labels.joined(separator: ", ")
    }

    var body: some View {
        HStack {
            BottomGlyph(highlighted: panes.lyricsOpen, label: panes.lyricsOpen ? L10n.closeLyrics : L10n.openLyrics) {
                Haptics.shared.play(.tap)
                onToggleLyrics()
            } glyph: {
                Image(systemName: AppSymbol.lyricsQuote).font(.system(size: 21, weight: .regular))
            }
            .accessibilityIdentifier("nowPlaying.lyrics")
            Spacer(minLength: 8)
            if settings.showListenTogetherButton || party.inParty {
                outputPill
            } else {
                BottomGlyph(label: L10n.audioOutput) {
                    Haptics.shared.play(.tap)
                    onOpenOutput()
                } glyph: {
                    PlayerDevicesGlyph()
                        .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                        .frame(width: 25, height: 25)
                }
                .accessibilityIdentifier("nowPlaying.output")
            }
            Spacer(minLength: 8)
            BottomGlyph(highlighted: panes.queueOpen, label: L10n.upNext) {
                Haptics.shared.play(panes.queueOpen ? .tap : .expand)
                onToggleQueue()
            } glyph: {
                PlayerQueueGlyph()
                    .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    .frame(width: 23, height: 23)
            }
            .accessibilityValue(queueStatus)
            .accessibilityActions {
                if !controlsLocked && !panes.queueOpen {
                    Button(shuffleEnabled ? L10n.shuffleOff : L10n.shuffleOn, action: onToggleShuffle)
                    Button(PlayerRepeatText.nextLabel(repeatMode), action: onCycleRepeat)
                    Button(autoplayEnabled ? L10n.autoplayOff : L10n.autoplayOn, action: onToggleAutoplay)
                }
            }
            .accessibilityIdentifier("nowPlaying.queue")
        }
    }

    private var outputPill: some View {
        Pill {
            PillSegment(symbol: "headphones", highlighted: false, width: 64, label: L10n.audioOutput) {
                Haptics.shared.play(.tap)
                onOpenOutput()
            }
            .accessibilityIdentifier("nowPlaying.output")
            PillDivider()
            PillSegment(symbol: "person.fill", highlighted: party.inParty, width: 64,
                        trailing: party.inParty ? "\(party.members)" : nil,
                        label: party.inParty ? L10n.listenTogetherOpenCount(party.members) : L10n.listenTogetherOpen) {
                Haptics.shared.play(.tap)
                onParty()
            }
        }
    }
}

enum PlayerRepeatText {
    static func nextLabel(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: L10n.repeatAll
        case .all: L10n.repeatOne
        case .one: L10n.repeatOff
        }
    }

    static func label(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return L10n.repeatOff
        case .all: return L10n.repeatAll
        case .one: return L10n.repeatOne
        }
    }
}

private struct BottomGlyph<Glyph: View>: View {
    var highlighted = false
    let label: String
    let action: () -> Void
    @ViewBuilder var glyph: Glyph

    var body: some View {
        Button(action: action) {
            glyph
                .foregroundStyle(.white.opacity(highlighted ? 1 : 0.85))
                .artworkInk()
                .frame(width: 44, height: 44)
                .background {
                    if highlighted {
                        PlayerGlassFill(shape: Circle(), fill: Color.white.opacity(0.14),
                                            tint: Color.white.opacity(0.08), fallback: Color.white.opacity(0.22))
                    }
                }
                .overlay {
                    if highlighted {
                        Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PlayerBottomDiscButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }
}

private struct PlayerBottomDiscButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

/// Several controls joined into one capsule by hairlines: the shape the player uses for a set of
/// choices that answer the same question.
private struct Pill<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 0) { content }
            .frame(height: 44)
            .background {
                PlayerGlassFill(shape: shape, fill: Color.white.opacity(0.06),
                                    tint: Color.black.opacity(0.22), fallback: Color.white.opacity(0.14))
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
            }
            .clipShape(shape)
    }
}

private struct PillDivider: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.16)).frame(width: 0.5, height: 24)
    }
}

private struct PillSegment: View {
    let symbol: String
    var highlighted: Bool
    var width: CGFloat
    var trailing: String?
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                if let trailing {
                    Text(trailing).font(.footnote.weight(.bold))
                }
            }
            .foregroundStyle(.white.opacity(highlighted ? 1 : 0.75))
            .artworkInk()
            .frame(width: width, height: 44)
            .background(Color.white.opacity(highlighted ? 0.14 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }
}

// MARK: - Party badge

/// The three facts about a Listen Together party the player draws.
struct PlayerPartyBadge: Hashable {
    var inParty = false
    var members = 0
    var hostFirstName: String?

    /// The host's first name, as the output line shortens the account's ("Kushagra's Jam").
    static func firstName(of displayName: String?) -> String? {
        guard let first = displayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .first, !first.isEmpty else { return nil }
        return String(first)
    }

    var jamName: String {
        hostFirstName.map(L10n.listenTogetherJam) ?? L10n.listenTogetherJamUnnamed
    }
}

// MARK: - Output caption

/// The party's name under the controls while there is one.
struct PlayerOutputCaption: View {
    var party: PlayerPartyBadge
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(party.jamName)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 260)
                .frame(minHeight: 20)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nowPlaying.outputCaption")
    }
}

// MARK: - Marquee

/// Keep punctuation outside the buttons. A linked band name may itself contain a comma or "&".
struct PlayerArtistSegment {
    let text: String
    let artist: ArtistCredit.Reference?

    static func line(for song: Song) -> [Self] {
        let text = song.artist
        var parts: [Self] = []
        var cursor = text.startIndex
        func append(_ range: Range<String.Index>, id: String?) {
            if cursor < range.lowerBound {
                parts.append(Self(text: String(text[cursor..<range.lowerBound]), artist: nil))
            }
            let name = String(text[range])
            parts.append(Self(text: name, artist: .init(name: name, browseId: id)))
            cursor = range.upperBound
        }

        // Source runs carry the original identities, even when a joiner is a localized word.
        for credit in song.artists where !credit.name.isEmpty {
            if let range = text.range(of: credit.name, options: .caseInsensitive, range: cursor..<text.endIndex) {
                append(range, id: credit.browseId)
            }
        }
        if parts.isEmpty {
            // Plain bylines and older saved queues only have a page ID for the lead artist.
            let separator = #/\s*[,，•·・、]\s*|\s+[&＆]\s+/#
            var start = text.startIndex
            func appendName(until end: String.Index) {
                let name = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, let range = text.range(of: name, range: start..<end) else { return }
                append(range, id: parts.isEmpty && song.artists.isEmpty ? song.artistId : nil)
            }
            for cut in text.matches(of: separator) {
                appendName(until: cut.range.lowerBound)
                start = cut.range.upperBound
            }
            appendName(until: text.endIndex)
        }
        if cursor < text.endIndex { parts.append(Self(text: String(text[cursor...]), artist: nil)) }
        return parts
    }
}

/// Draw two copies of an overflowing line so its text and tap targets scroll as one.
struct PlayerMarqueeText: View {
    let text: String
    var font: Font
    var color: Color = .white
    var enabled = true
    var startDelay: TimeInterval = 0
    var onOverflowChange: (Bool) -> Void = { _ in }
    var credits: [PlayerArtistSegment] = []
    var onArtist: ((ArtistCredit.Reference) -> Void)?

    static let pointsPerSecond: CGFloat = 26
    static let gap: CGFloat = 48
    static let rest: TimeInterval = 5
    static let artistStagger: TimeInterval = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppSettings.self) private var settings
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var started = Date()
    /// The text is on its way across; it stands at its start the rest of the time, drawing nothing.
    @State private var travelling = false
    /// ``scroll(moving:travel:)`` is going round.
    @State private var looping = false
    /// Counts the times the music started again after the scrolling had stopped, to take it up.
    @State private var resumed = 0
    @Environment(PlayerController.self) private var player: PlayerController?
    @Environment(\.scenePhase) private var scenePhase

    /// Nobody listening leaves it standing still.
    private var playing: Bool { player?.playWhenReady ?? true }
    private var overflowing: Bool { textWidth > boxWidth + 0.5 && boxWidth > 0 }
    private var scrolls: Bool {
        enabled && !reduceMotion && !settings.reduceAnimation && overflowing && scenePhase != .background
    }

    var body: some View {
        let moving = scrolls
        let running = moving && travelling
        let origin = started
        let travel = textWidth + Self.gap
        Text(text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .overlay(alignment: .leading) {
                // 60 frames a second, and only on its way across: it redrew itself up to 120 times
                // a second for as long as the player was open, standing still or not.
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !running)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(origin))
                    let moved = running ? min(CGFloat(elapsed) * Self.pointsPerSecond, travel) : 0
                    HStack(spacing: Self.gap) {
                        line
                        if moving { line }
                    }
                    .fixedSize()
                    .offset(x: -moved)
                    .frame(width: boxWidth, alignment: .leading)
                    .mask { fade(moved: moved, travel: travel) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .background {
                line.fixedSize().hidden().allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityRepresentation {
                if onArtist != nil { line } else { Text(text) }
            }
            .onChange(of: overflowing, initial: true) { _, value in onOverflowChange(value) }
            .onChange(of: playing) { _, now in
                if now, !looping { resumed += 1 }
            }
            .task(id: "\(text)|\(moving)|\(textWidth)|\(startDelay)|\(resumed)") { await scroll(moving: moving, travel: travel) }
    }

    /// Across, a rest, and across again, for as long as the music plays. Paused halfway, the text
    /// finishes its way and stands still.
    private func scroll(moving: Bool, travel: CGFloat) async {
        travelling = false
        looping = moving
        guard moving else { return }
        do {
            try await Task.sleep(for: .seconds(startDelay))
            while playing {
                started = Date()
                travelling = true
                try await Task.sleep(for: .seconds(Double(travel / Self.pointsPerSecond)))
                travelling = false
                try await Task.sleep(for: .seconds(Self.rest))
            }
            looping = false
        } catch {
            // Another song or size: the run that replaced this one is already going round.
        }
    }

    @ViewBuilder
    private var line: some View {
        if let onArtist {
            HStack(spacing: 0) {
                ForEach(Array(credits.enumerated()), id: \.offset) { index, segment in
                    if let artist = segment.artist {
                        Button { onArtist(artist) } label: {
                            Text(verbatim: segment.text).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(.isLink)
                        .accessibilityIdentifier(index == 0 ? "nowPlaying.artist" : "nowPlaying.artist.\(index)")
                    } else {
                        Text(verbatim: segment.text).accessibilityHidden(true)
                    }
                }
            }
            .font(font).foregroundStyle(color).lineLimit(1)
        } else {
            Text(text).font(font).foregroundStyle(color).lineLimit(1)
        }
    }

    @ViewBuilder
    private func fade(moved: CGFloat, travel: CGFloat) -> some View {
        if overflowing {
            let leading = min(max(min(moved, travel - moved) / 14, 0), 1)
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(1 - leading), .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 12)
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 18)
            }
        } else {
            Rectangle().fill(.black)
        }
    }
}
