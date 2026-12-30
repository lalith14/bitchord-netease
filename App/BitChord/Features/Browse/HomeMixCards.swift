import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

// The few Home sections YouTube Music draws large: "Mixed for you" as cards with their first songs
// on them, "Your daily discover" as big pictures. Everything else keeps the ordinary card.

enum HomeBigSections {
    /// "Mixed for you": every item is a mix, so a card has songs to list.
    static func isMixes(_ shelf: HomeShelf) -> Bool {
        ShelfLocalization.title(shelf.title) == L10n.shelfMixedForYou
            && shelf.items.contains { $0.videoId == nil && $0.browseId != nil }
    }

    static func isDailyDiscover(_ shelf: HomeShelf) -> Bool { named(shelf, "your daily discover") }

    static func isAlbumsForYou(_ shelf: HomeShelf) -> Bool { named(shelf, "albums for you") }

    private static func named(_ shelf: HomeShelf, _ name: String) -> Bool {
        shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name
    }

    /// Wide enough to read as the page's own, with the next card showing at the edge.
    static func cardWidth(_ available: CGFloat) -> CGFloat { min(available - BrowseMetrics.gutter * 2 - 20, 380) }
}

/// The first songs of the mixes on Home, asked for as a card comes on screen and kept while the app
/// is open, so scrolling away and back asks nothing again.
@MainActor
@Observable
final class HomeMixSongs {
    private(set) var songs: [String: [Song]] = [:]
    @ObservationIgnored private var asked: [String: Task<[Song], Never>] = [:]

    func load(_ browseId: String, from repository: YTMusicRepository) async -> [Song] {
        if let known = songs[browseId] { return known }
        if let running = asked[browseId] { return await running.value }
        // Not cancelled with the card: a card scrolled past keeps what was already asked for.
        let task = Task { () -> [Song] in
            let started = ContinuousClock.now
            let found = (try? await repository.browseSongs(browseId: browseId))?.songs ?? []
            TrackLog.d("Browse", "a mix card asked for its songs: \(found.count) in \(TrackLog.ms(since: started)) ms", about: nil)
            return found
        }
        asked[browseId] = task
        let found = await task.value
        asked[browseId] = nil
        if !found.isEmpty { songs[browseId] = found }
        return found
    }

    /// Counts the pulls to refresh, so the cards on screen ask again.
    private(set) var round = 0

    /// Pull to refresh brings new mixes under the same names.
    func forget() {
        songs.removeAll()
        round += 1
    }
}

/// "Mixed for you": the mix's cover, its name with Play beside it, and its first three songs.
struct YouTubeMixShelf: View {
    let shelf: HomeShelf
    let width: CGFloat
    let mixes: HomeMixSongs
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    var body: some View {
        let cards = shelf.items.filter { $0.videoId == nil && $0.browseId != nil }
        VStack(alignment: .leading, spacing: 0) {
            YouTubeSectionHeader(shelf: shelf)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(IndexedShelfItem.list(cards)) { entry in
                        MixCard(item: entry.item, width: HomeBigSections.cardWidth(width), mixes: mixes, onOpen: onOpen, onMenu: onMenu)
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}

private struct MixCard: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    let item: ShelfItem
    let width: CGFloat
    let mixes: HomeMixSongs
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    private static let shownSongs = 3
    private static let coverSide: CGFloat = 136

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let songs = item.browseId.flatMap { mixes.songs[$0] }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.card, width: Self.coverSide, cornerRadius: 10)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(AppTheme.Typeface.styled(.title2, .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(ShelfLocalization.cardSubtitle(item.subtitle))
                            .font(BrowseFont.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(width: 48, height: 48)
                }
            }
            .contentShape(Rectangle())
            .cardGestures(item: item, onOpen: onOpen, onMenu: onMenu)
            // Over the card's own tap, not inside it: Play plays, anywhere else opens the mix.
            .overlay(alignment: .bottomTrailing) { playButton }
            .padding(.bottom, 10)
            ForEach(0..<Self.shownSongs, id: \.self) { index in
                if let songs, songs.indices.contains(index) {
                    row(songs[index], in: songs)
                } else {
                    // The card has its full height from the start: rows arriving move nothing.
                    Color.clear.frame(height: 56)
                }
            }
        }
        .padding(16)
        .frame(width: width, alignment: .top)
        .background(Color.primary.opacity(0.09), in: shape)
        .contentShape(shape)
        .task(id: "\(item.browseId ?? "")|\(mixes.round)") {
            guard let browseId = item.browseId else { return }
            _ = await mixes.load(browseId, from: model.repository)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mixCard")
    }

    private var playButton: some View {
        Button {
            Haptics.shared.play(.tap)
            guard let browseId = item.browseId else { return }
            Task {
                let songs = await mixes.load(browseId, from: model.repository)
                if songs.isEmpty {
                    player.notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
                } else {
                    play(songs, at: 0)
                }
            }
        } label: {
            Image(systemName: "play.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 48, height: 48)
                .background(Color.primary.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.play)
        .accessibilityIdentifier("mixCard.play")
    }

    private func row(_ song: Song, in songs: [Song]) -> some View {
        RecentTrackRow(
            item: ShelfItem(title: song.title, subtitle: song.artist, thumbnailUrl: song.thumbnailUrl,
                            videoId: song.videoId, browseId: nil, isVideo: song.isVideo),
            isCurrent: player.currentSong?.videoId == song.videoId,
            onOpen: { _ in play(songs, at: songs.firstIndex { $0.videoId == song.videoId } ?? 0) },
            onMenu: onMenu
        )
        .frame(height: 56)
    }

    private func play(_ songs: [Song], at index: Int) {
        player.play(songs, startAt: index, source: QueueSource(title: item.title, type: .home))
    }
}

/// "Your daily discover": big pictures with the name over them.
struct YouTubeBigCardShelf: View {
    @Environment(PlayerController.self) private var player
    let shelf: HomeShelf
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    var body: some View {
        let playing = PlayingMatch.shelf(shelf.items, current: player.currentSong)
        VStack(alignment: .leading, spacing: 0) {
            YouTubeSectionHeader(shelf: shelf)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(IndexedShelfItem.list(shelf.items)) { entry in
                        HeroCard(item: entry.item, width: HomeBigSections.cardWidth(width), isCurrent: playing.contains(entry.index))
                            .cardGestures(item: entry.item, onOpen: onOpen, onMenu: onMenu)
                            .prefetchingCovers(after: entry.index, in: shelf.items, ahead: 1, pixels: ArtworkSize.header) { [$0.thumbnailUrl] }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}

/// The logo and the year's Replay on the top line, level with the account photo.
struct HomeTopLine<Leading: View>: ViewModifier {
    @ViewBuilder let leading: () -> Leading

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) { leading().fixedSize() }
                    .sharedBackgroundVisibility(.hidden)
            }
        } else {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) { leading().fixedSize() }
            }
        }
    }
}
