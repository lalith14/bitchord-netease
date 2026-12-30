import Foundation
import BitChordCore

/// Picks JioSaavn's copy of a song in the language asked for, or nothing.
///
/// A film song comes in several languages under one title, with one composer and one length, and the
/// search answers with all of them. JioSaavn says which language each is in, which NetEase doesn't,
/// but not always rightly: "Manasilaayo" from "Vettaiyan The Hunter (Kannada)" is filed as Tamil.
/// It also files karaoke and covers under the writers of the song. What is kept here is still
/// checked by ``TrackMatcher`` afterwards; with nothing kept, YouTube plays.
enum JioSaavnMatch {

    struct Choice {
        var songs: [JioSaavnSong]
        /// Several languages had it and nothing said which was meant.
        var isUnsure = false
        /// How it was decided, for the log.
        var reason: String
    }

    static func choose(_ rows: [JioSaavnSong], for target: TrackMatcher.Target) -> Choice {
        let wanted = NetEaseMatch.Wanted(title: target.title, artist: target.artist)
        // A single is often named after its song, and so is every cover's: that names no film.
        let askedFilms = films(title: target.title, album: target.album ?? "").subtracting([wanted.head, NetEaseMatch.plain(target.title)])
        let wantsTake = NetEaseMatch.take.contains(in: target.title)

        /// Those asked for who are among `names`.
        func asked(among names: [String]) -> Set<String> {
            Set(wanted.people.filter { w in names.contains { same($0, w) } })
        }
        func shared(_ row: JioSaavnSong) -> Set<String> { asked(among: people(row)) }
        func withComposer(_ row: JioSaavnSong) -> Set<String> { asked(among: people(row) + NetEaseMatch.names(row.composer)) }
        func sameFilm(_ row: JioSaavnSong) -> Bool {
            !askedFilms.isDisjoint(with: films(title: row.title, album: row.album))
        }
        /// Whether it may be played: by somebody asked for. One asked for under its composer alone and
        /// filed under its singers has to be from the same film, as covers name the composer too.
        func isTheirs(_ row: JioSaavnSong) -> Bool {
            wanted.people.isEmpty || !shared(row).isEmpty || (sameFilm(row) && withComposer(row).count == wanted.people.count)
        }

        // This song in every language, and not another take of it. Composers count here: some languages
        // are filed under the composer and some aren't, and all have to be weighed.
        let mine = rows.filter { row in
            NetEaseMatch.head(of: row.title) == wanted.head && !notSongs.contains(row.language.lowercased())
                && (wantsTake || !NetEaseMatch.take.contains(in: row.title))
                && (wanted.people.isEmpty || !withComposer(row).isEmpty)
        }
        guard mine.contains(where: isTheirs) else { return Choice(songs: [], reason: "none is this song by this artist") }

        var groups: [String: [JioSaavnSong]] = [:]
        for row in mine {
            guard let language = language(of: row) else { continue }
            groups[language, default: []].append(row)
        }
        let found = groups.keys.sorted().map { "\($0) \(groups[$0]!.count)" }.joined(separator: ", ")
        guard !groups.isEmpty else {
            return Choice(songs: [], isUnsure: true, reason: "the language on it doesn't agree with its album")
        }

        var left = Set(groups.keys)
        var signs: [String] = []
        /// Narrows the languages to those `sign` points at, when it tells any of them apart.
        func narrow(_ sign: String, _ fits: (String) -> Bool) {
            guard left.count > 1 else { return }
            let kept = left.filter(fits)
            guard !kept.isEmpty, kept.count < left.count else { return }
            left = kept
            signs.append(sign)
        }

        // A language in the title or the album is an order, not a hint.
        let named = NetEaseMatch.languages(target.title, target.album ?? "")
            .union(target.languageHint.map { [$0.lowercased()] } ?? [])
        if !named.isEmpty {
            left = left.intersection(named)
            guard !left.isEmpty else {
                return Choice(songs: [], isUnsure: true, reason: "only in another language (\(found))")
            }
            signs.append("the language it names")
        }
        if !wanted.subtitle.isEmpty {
            narrow("its full title") { groups[$0]!.contains { NetEaseMatch.plain($0.title).contains(wanted.subtitle) } }
        }
        let singers = groups.mapValues { rows in rows.reduce(into: Set<String>()) { $0.formUnion(withComposer($1)) }.count }
        let most = left.map { singers[$0]! }.max() ?? 0
        narrow("its singers") { singers[$0] == most }
        narrow("its film") { groups[$0]!.contains(where: sameFilm) }

        guard left.count == 1, let language = left.first else {
            return Choice(songs: [], isUnsure: true, reason: "can't tell which language is meant (\(found))")
        }
        let kept = groups[language]!.filter(isTheirs).enumerated().sorted { a, b in
            let (mine, theirs) = (shared(a.element).count, shared(b.element).count)
            if mine != theirs { return mine > theirs }
            let (here, there) = (sameFilm(a.element), sameFilm(b.element))
            if here != there { return here }
            return a.offset < b.offset
        }.map { item -> JioSaavnSong in
            var row = item.element
            // Named, so the matcher sees whom it was asked for by.
            if shared(row).isEmpty { row.primaryArtists.append(.init(id: "", name: row.composer)) }
            return row
        }
        guard !kept.isEmpty else { return Choice(songs: [], reason: "\(language), but none by this artist (\(found))") }
        let why = groups.count == 1 ? "the only language it has" : "by " + signs.joined(separator: " and ")
        // One recording is on many albums, which the matcher takes for different songs when it isn't
        // told the album.
        let songs = target.album?.nonBlank == nil ? withoutCopies(kept) : kept
        return Choice(songs: songs, reason: "\(language), \(why) (\(found))")
    }

    /// The first of each recording: the same people at the same length, whatever the album.
    static func withoutCopies(_ rows: [JioSaavnSong]) -> [JioSaavnSong] {
        rows.reduce(into: []) { kept, row in
            let (mine, length) = (Set(people(row)), Int(row.duration) ?? 0)
            let isCopy = kept.contains { other in
                let theirs = Set(people(other))
                return abs((Int(other.duration) ?? 0) - length) <= 2 && (mine.isSubset(of: theirs) || theirs.isSubset(of: mine))
            }
            if !isCopy { kept.append(row) }
        }
    }

    /// The language of a row, or nil when its own title or album says it is another one.
    static func language(of row: JioSaavnSong) -> String? {
        let filed = row.language.lowercased()
        let named = NetEaseMatch.languages(row.title, row.album)
        guard !named.isEmpty else { return filed }
        return named.contains(filed) ? filed : nil
    }

    private static func people(_ row: JioSaavnSong) -> [String] { row.primaryArtists.map(\.name).flatMap(NetEaseMatch.names) }

    private static func same(_ a: String, _ b: String) -> Bool { a == b || a.contains(b) || b.contains(a) }

    /// The film a song says it is from, and its album. A dub's says so: "Scene (Telugu)" isn't "Scene".
    private static func films(title: String, album: String) -> Set<String> {
        let named = [NetEaseMatch.film(in: title), NetEaseMatch.film(in: album), soundtrack.replacing(in: album, with: " ")]
        return Set(named.compactMap { $0.map(NetEaseMatch.plain)?.nonBlank })
    }

    private static let soundtrack = Pattern(#"[(\[][^)\]]*\b(?:soundtrack|ost)\b[^)\]]*[)\]]"#, caseInsensitive: true)
    /// What JioSaavn files karaoke, piano covers and the like under.
    private static let notSongs: Set<String> = ["instrumental", "unknown", ""]
}
