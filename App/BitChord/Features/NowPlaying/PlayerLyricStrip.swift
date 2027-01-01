import BitChordCore
import Lyrics
import SwiftUI

// The two lyric lines the player itself draws: the line being sung, under the cover, and — while
// the lyrics are open — where they came from, over the scrubber. The lyrics come from one
// LyricsSession for the open player, which the lyrics panel reads too.

/// The line being sung, under the cover: bold, on up to two rows, and nothing at all between lines
/// or for a song without timed lyrics. Tapping it opens the full lyrics.
struct PlayerLyricStrip: View {
    static let height: CGFloat = 26

    let session: LyricsSession
    var onOpen: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let lines = session.lines ?? []
        let shows = settings.syncedLyrics && !settings.hideLyricsPreview && PlayerLyricLine.isSynced(lines)
            && (session.allowsExport || session.spicyCredit != nil)
        ZStack(alignment: .leading) {
            Color.clear
            if shows {
                SungLine(lines: lines, player: player, offsetMs: settings.lyricsOffsetMs, onOpen: onOpen)
                    .overlay(alignment: .topLeading) { credit }
            }
        }
        .frame(height: Self.height)
        .accessibilityIdentifier("nowPlaying.lyricStrip")
    }

    /// Spicy Lyrics' makers are named wherever their lines show. The panel has the full links.
    @ViewBuilder
    private var credit: some View {
        if let credit = session.spicyCredit {
            let names = [credit.uploader.username, credit.maker?.username].compactMap { $0 }
            Text(verbatim: "Spicy Lyrics · BetterLyrics · " + names.joined(separator: " · "))
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .offset(y: -22)
                .allowsHitTesting(false)
        }
    }
}

/// Which line is being sung, updated from the frame clock only when it changes — the clock ticks
/// every frame and must not invalidate the line's body that often.
@MainActor
@Observable
private final class SungLineTracker {
    private(set) var index = -1
    @ObservationIgnored var lines: [LyricLine] = []

    func update(positionMs: Int) {
        let next = lines.lastIndex { $0.timeMs <= positionMs } ?? -1
        if next != index { index = next }
    }
}

/// The old line leaves upwards as the new one rises into its place.
private struct SungLine: View {
    let lines: [LyricLine]
    let player: PlayerController
    let offsetMs: Int
    let onOpen: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var clock = LyricFrameClock()
    @State private var tracker = SungLineTracker()

    private var text: String {
        guard lines.indices.contains(tracker.index), !lines[tracker.index].isGap else { return "" }
        return lines[tracker.index].text
    }

    private static func handover(_ reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return AnyTransition.opacity }
        return AnyTransition.asymmetric(
            insertion: AnyTransition.opacity.combined(with: AnyTransition.offset(x: 0, y: 16)),
            removal: AnyTransition.opacity.combined(with: AnyTransition.offset(x: 0, y: -16))
        )
    }

    var body: some View {
        let reduceMotion = settings.reduceAnimation || systemReduceMotion
        let shown = text
        Button {
            Haptics.shared.play(.tap)
            onOpen()
        } label: {
            ZStack(alignment: .leading) {
                if !shown.isEmpty {
                    Text(shown)
                        .font(.app(size: 18.5, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id("\(tracker.index)|\(shown)")
                        .transition(Self.handover(reduceMotion))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: PlayerLyricStrip.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(shown.isEmpty)
        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.34), value: "\(tracker.index)|\(shown)")
        .accessibilityLabel(shown)
        .accessibilityHint(L10n.openLyrics)
        .accessibilityHidden(shown.isEmpty)
        .background {
            LyricClockFeed(
                player: player,
                clock: clock,
                offsetMs: offsetMs,
                trackKey: player.currentSong.map { "\($0.id)|\($0.videoId)" } ?? ""
            )
        }
        .onChange(of: lines, initial: true) {
            tracker.lines = lines
            tracker.update(positionMs: clock.positionMs)
        }
        .onAppear {
            let tracker = tracker
            clock.onTick = { [weak tracker] position in tracker?.update(positionMs: position) }
            clock.resume()
            tracker.update(positionMs: clock.positionMs)
        }
        .onChange(of: scenePhase == .active, initial: true) { _, active in clock.isRunnable = active }
        .onDisappear { clock.stop() }
    }
}

/// While the lyrics are open, the strip's slot says where they came from, with the provider picker
/// inline (LyricsStatusWithChange): the status takes what it needs and gives way first, "Change"
/// always shows in full.
struct PlayerLyricsStatus: View {
    let session: LyricsSession
    var onChange: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            let status = Self.status(session)
            if !status.isEmpty {
                Text(status)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Button {
                Haptics.shared.play(.select)
                onChange()
            } label: {
                Text(L10n.changeLyricsProvider)
                    .underline()
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("nowPlaying.changeLyricsProvider")
            Spacer(minLength: 0)
        }
        .font(.headline)
        .frame(height: 26)
        .offset(y: 6)
    }

    /// Android's status line without the translation states (the translation lives with the
    /// panel): who the lyrics are by, that there are none, or — still looking — nothing yet.
    static func status(_ session: LyricsSession) -> String {
        if let source = session.source { return L10n.lyricsBy(source.label) }
        let hasLyrics = !(session.lines ?? []).isEmpty
        // The empty panel already explains a provider error. Leave Change visible on its own.
        if session.isChecked, !hasLyrics { return session.emptyMessage == nil ? L10n.noLyricsFound : "" }
        if !hasLyrics { return "" }
        return L10n.lyricsSavedWithDownload
    }
}

/// Which words the strip shows at a position.
enum PlayerLyricLine {
    /// Whether any line carries a time: plain lyrics have none to follow.
    static func isSynced(_ lines: [LyricLine]) -> Bool {
        lines.contains { $0.timeMs > 0 || $0.isWordSynced }
    }
}
