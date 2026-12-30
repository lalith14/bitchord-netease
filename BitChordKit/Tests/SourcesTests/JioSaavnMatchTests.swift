import XCTest
import BitChordCore
import BitChordTestSupport
@testable import Sources

/// JioSaavn as BitChord N's backup, on answers recorded from it on 30 December 2026.
final class JioSaavnMatchTests: XCTestCase {

    /// A recorded row: the parts BitChord reads.
    private struct Recorded {
        var id: String
        var language: String
        var people: [String]
        var json: [String: Any]
    }

    private var stub: URLProtocolStub!
    private var recorded: [String: [Recorded]] = [:]

    override func setUpWithError() throws {
        let data = try FixtureLoader(bundle: .module).data("jiosaavn_searches.json")
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [[Any]]])
        recorded = raw.mapValues { rows in
            rows.compactMap { row in
                guard row.count == 8, let id = row[0] as? String, let title = row[1] as? String, let album = row[2] as? String,
                      let language = row[3] as? String, let seconds = row[4] as? Int, let people = row[5] as? [String],
                      let composer = row[6] as? String, let link = row[7] as? String else { return nil }
                return Recorded(id: id, language: language, people: people, json: [
                    "id": id, "title": title, "language": language, "explicit_content": "0",
                    "more_info": [
                        "album": album, "duration": String(seconds), "320kbps": "true", "encrypted_media_url": link, "music": composer,
                        "artistMap": ["primary_artists": people.map { ["id": "", "name": $0] }],
                    ] as [String: Any],
                ])
            }
        }
        // Read here, not in the closure, so it captures plain data.
        var searches: [String: Data] = [:]
        var details: [String: Data] = [:]
        for (name, rows) in recorded {
            searches[name] = try JSONSerialization.data(withJSONObject: ["results": rows.map(\.json)])
            for row in rows { details[row.id] = try JSONSerialization.data(withJSONObject: [row.id: row.json]) }
        }
        let (answers, songs) = (searches, details)
        stub = URLProtocolStub()
        stub.register(matching: { $0.url?.host() == "www.jiosaavn.com" }) { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
            if value("__call") == "song.getDetails" { return songs[value("pids")].map { .data($0) } ?? .json("{}") }
            let asked = value("q").lowercased()
            return answers.first { asked.hasPrefix($0.key) }.map { .data($0.value) } ?? .json(#"{"results":[]}"#)
        }
    }

    private func environment() -> SourceEnvironment {
        SourceEnvironment(session: stub.makeSession(), dolbyAtmosEnabled: { false })
    }

    private func source() -> JioSaavnSource {
        JioSaavnSource(config: SourceConfig(id: "jio", kind: .jioSaavn, enabled: true), service: JioSaavnService(session: stub.makeSession()))
    }

    /// What BitChord would play for a song.
    @MainActor
    private func played(_ title: String, _ artist: String, _ seconds: Int, album: String? = nil) async throws -> Recorded? {
        let resolver = SourceResolver(registry: SourceRegistry(store: nil, environment: environment()))
        let target = TrackMatcher.Target(title, artist, durationSec: seconds, album: album)
        guard let stream = try await resolver.matchAndStream(source(), target, .lossless) else { return nil }
        XCTAssertEqual(stream.format.kbps, 320)
        let id = stream.url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_320", with: "")
        return try XCTUnwrap(recorded.values.joined().first { $0.id == id }, "\(stream.url)")
    }

    /// The language and a singer who must be heard in each case; nil where YouTube should play
    /// rather than a guess.
    @MainActor
    func testPlaysTheRightRecordingInTheRightLanguage() async throws {
        let cases: [(String, String, Int, String?, wanted: (language: String, singer: String)?)] = [
            ("Aeroplane (From \"Scene\")", "Sushin Shyam & Gana Bala", 147, nil, ("tamil", "Gana Bala")),
            ("Aeroplane (From \"Scene\")", "Sushin Shyam", 147, nil, ("tamil", "Gana Bala")),
            ("Aeroplane (From \"Scene (Telugu)\")", "Sushin Shyam & Mukesh Mohamed", 148, nil, ("telugu", "Mukesh Mohamed")),
            ("Aeroplane (From \"Think Indie\")", "Paal Dabba", 168, nil, ("tamil", "Paal Dabba")),
            ("Hukum - Thalaivar Alappara", "Anirudh Ravichander", 207, "Jailer (Original Motion Picture Soundtrack)", ("tamil", "Anirudh Ravichander")),
            ("Hukum - Thalaivar Alappara", "Anirudh Ravichander & Super Subu", 207, nil, ("tamil", "Super Subu")),
            ("Hukum", "Anirudh Ravichander & Dinker Kalvala", 207, nil, ("telugu", "Dinker kalvala")),
            ("Hukum - Hindi (From \"Rajini The Jailer\")", "Anirudh Ravichander", 207, nil, ("hindi", "Raqueeb Alam")),
            ("Hukum", "Anirudh Ravichander", 207, nil, nil),
            ("Rowdy Baby", "Yuvan Shankar Raja, Dhanush & Dhee", 281, "Maari 2 (Original Motion Picture Soundtrack)", ("tamil", "Dhee")),
            ("Kannaana Kanney", "D. Imman & Sid Sriram", 270, "Viswasam", ("tamil", "Sid Sriram")),
            ("Thenpandi Cheemayile", "Ilaiyaraaja", 277, "Nayakan", ("tamil", "Kamal Haasan")),
            ("Vaathi Coming", "Anirudh Ravichander", 228, "Master (Original Motion Picture Soundtrack)", ("tamil", "Gana Balachandar")),
            ("Vaathi Coming", "Anirudh Ravichander", 228, nil, ("tamil", "Gana Balachandar")),
            ("Nenjukkul Peidhidum", "Harris Jayaraj", 369, nil, ("tamil", "Hariharan")),
            // One of its Kannada copies is filed as Tamil.
            ("Manasilaayo (From \"Vettaiyan\")", "Anirudh Ravichander", 235, nil, ("tamil", "Malaysia Vasudevan")),
            ("Manasilaayo", "Anirudh Ravichander", 235, nil, nil),
            ("Arabic Kuthu - Halamithi Habibo (From \"Beast\")", "Anirudh Ravichander", 279, nil, ("tamil", "Jonita Gandhi")),
            ("Enjoy Enjaami", "Dhee", 279, nil, ("tamil", "Arivu")),
            ("Naatu Naatu (From \"Rrr\")", "Rahul Sipligunj, Kaala Bhairava & M.M. Keeravaani", 214, nil, ("telugu", "Rahul Sipligunj")),
            ("Samajavaragamana", "Thaman S & Sid Sriram", 219, nil, ("telugu", "Sid Sriram")),
            ("Kesariya (From \"Brahmastra\")", "Pritam, Arijit Singh & Amitabh Bhattacharya", 268, nil, ("hindi", "Arijit Singh")),
            ("Tum Hi Ho", "Mithoon & Arijit Singh", 262, "Aashiqui 2", ("hindi", "Arijit Singh")),
            ("Srivalli", "Devi Sri Prasad & Javed Ali", 224, nil, ("hindi", "Javed Ali")),
            // The same singer in four languages; only an album that says which will do.
            ("Srivalli", "Devi Sri Prasad & Sid Sriram", 221, "Pushpa - The Rise", nil),
            ("Srivalli", "Devi Sri Prasad & Sid Sriram", 221, "Pushpa - The Rise (Tamil)", ("tamil", "Sid Sriram")),
            // Filed under the composer in Hindi alone, which mustn't look like the only language.
            ("Srivalli", "Devi Sri Prasad", 224, nil, nil),
            // The original isn't there: a lo-fi mix, an instrumental and covers are.
            ("Munbe Vaa", "A.R. Rahman, Naresh Iyer & Shreya Ghoshal", 357, "Sillunu Oru Kaadhal", nil),
            // Nothing but karaoke and piano covers.
            ("Blinding Lights", "The Weeknd", 200, "After Hours", nil),
            ("Levitating", "Dua Lipa", 203, "Future Nostalgia", nil),
            ("Perfect", "Ed Sheeran", 263, "÷ (Deluxe)", nil),
        ]
        for (title, artist, seconds, album, wanted) in cases {
            let got = try await played(title, artist, seconds, album: album)
            guard let wanted else {
                XCTAssertNil(got, "\(title) by \(artist): got \(got?.language ?? "") \(got?.people ?? [])")
                continue
            }
            XCTAssertEqual(got?.language, wanted.language, "\(title) by \(artist)")
            XCTAssertTrue(got?.people.contains(wanted.singer) == true, "\(title) by \(artist): wanted \(wanted.singer), got \(got?.people ?? [])")
        }
    }

    /// Unsure once, it isn't asked the looser second question, which could leave a language out.
    @MainActor
    func testAnUnsureLanguageIsNotAskedAboutAgain() async throws {
        let got = try await played("Hukum", "Anirudh Ravichander", 207)
        XCTAssertNil(got)
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testARowWhoseAlbumSaysAnotherLanguageIsLeftOut() {
        var row = JioSaavnSong(id: "1", title: "Manasilaayo")
        row.language = "tamil"
        row.album = "Vettaiyan The Hunter (Kannada)"
        XCTAssertNil(JioSaavnMatch.language(of: row))
        row.album = "2024 Top Hits (Tamil)"
        XCTAssertEqual(JioSaavnMatch.language(of: row), "tamil")
        row.album = "Vettaiyan"
        XCTAssertEqual(JioSaavnMatch.language(of: row), "tamil")
    }

    /// Five seconds apart is another recording; the same song on another album isn't.
    func testOnlyTheSameRecordingIsACopy() {
        func row(_ id: String, _ seconds: Int, _ people: String...) -> JioSaavnSong {
            var row = JioSaavnSong(id: id, title: "Brown Rang")
            row.duration = String(seconds)
            row.primaryArtists = people.map { .init(id: "", name: $0) }
            return row
        }
        let rows = [row("a", 179, "Yo Yo Honey Singh"), row("b", 180, "Yo Yo Honey Singh", "Badshah"), row("c", 174, "Yo Yo Honey Singh")]
        XCTAssertEqual(JioSaavnMatch.withoutCopies(rows).map(\.id), ["a", "c"])
    }
}
