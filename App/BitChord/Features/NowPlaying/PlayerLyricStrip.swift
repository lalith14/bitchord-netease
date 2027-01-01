import BitChordCore
import Lyrics
import SwiftUI

// The line being sung, as the player itself draws it under the cover. The lyrics come from one
// LyricsSession for the open player, which the lyrics panel reads too.

/// The line being sung, under the cover: bold, on up to two rows, staying up until the next one is
/// sung. Nothing for a song without timed lyrics, over a cover that fills the screen, or with "Lyrics
/// line in player" switched off. Tapping it opens the full lyrics.
struct PlayerLyricStrip: View {
    static let height: CGFloat = 26

    let session: LyricsSession
    /// The cover or a clip is across the screen where the line would be.
    var covered = false
    var onOpen: () -> Void

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings

    /// Why the line is or isn't there, for this song and these settings.
    private enum Verdict: Equatable {
        case shown(Int)
        case hidden(String)
        /// The lyrics are still being looked up.
        case waiting
    }

    private var verdict: Verdict {
        if !settings.syncedLyrics { return .hidden("synced lyrics are off in Settings") }
        if !settings.playerLyricsLine { return .hidden("\"Lyrics line in player\" is off in Settings") }
        let lines = session.lines ?? []
        if lines.isEmpty { return session.isChecked ? .hidden("no lyrics were found") : .waiting }
        if !PlayerLyricLine.isSynced(lines) { return .hidden("these lyrics have no timing") }
        if !session.allowsExport, session.spicyCredit == nil { return .hidden("the source gave no credit to show with it") }
        if covered { return .hidden("the cover or the clip fills the screen") }
        return .shown(lines.count)
    }

    var body: some View {
        let verdict = self.verdict
        ZStack(alignment: .leading) {
            Color.clear
            if case .shown = verdict {
                SungLine(lines: session.lines ?? [], player: player, offsetMs: settings.lyricsOffsetMs, onOpen: onOpen)
                    .overlay(alignment: .topLeading) { credit }
            }
        }
        .frame(height: Self.height)
        .accessibilityIdentifier("nowPlaying.lyricStrip")
        .onChange(of: verdict, initial: true) { _, now in log(now) }
        .onChange(of: player.currentSong?.videoId) { log(self.verdict) }
    }

    @MainActor private static var logged: String?

    /// One line per song and answer.
    private func log(_ verdict: Verdict) {
        guard let song = player.currentSong else { return }
        let text: String
        switch verdict {
        case .waiting: return
        case .shown(let count):
            text = "lyric line under the cover: on, \(count) timed lines from \(session.source?.label ?? "the song's own file")"
        case .hidden(let why):
            text = "lyric line under the cover: hidden, \(why)"
        }
        let key = "\(song.videoId)|\(text)"
        guard Self.logged != key else { return }
        Self.logged = key
        TrackLog.d("Player", text, about: song.videoId)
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

    /// The last line with words in it: between lines and through a break it stays up, as Spotify's
    /// does, where the gap's own empty line used to blank it.
    func update(positionMs: Int) {
        let next = lines.lastIndex { $0.timeMs <= positionMs && !$0.isGap } ?? -1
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
        guard lines.indices.contains(tracker.index) else { return "" }
        return lines[tracker.index].text
    }

    @MainActor private static var seen: String?

    /// Proof that words reached the screen, once per song.
    private func logFirst() {
        guard let song = player.currentSong, Self.seen != song.videoId else { return }
        Self.seen = song.videoId
        TrackLog.d("Player", "lyric line: words on screen from \(PlayerTime.format(player.position))", about: song.videoId)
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
        .onChange(of: shown.isEmpty, initial: true) { _, empty in
            if !empty { logFirst() }
        }
    }
}

/// Which words the strip shows at a position.
enum PlayerLyricLine {
    /// Whether any line carries a time: plain lyrics have none to follow.
    static func isSynced(_ lines: [LyricLine]) -> Bool {
        lines.contains { $0.timeMs > 0 || $0.isWordSynced }
    }
}
