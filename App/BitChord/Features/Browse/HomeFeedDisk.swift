import BitChordCore
import CryptoKit
import Foundation

/// The last Home each listener saw, kept on the phone so the next opening paints it at once and
/// fetches the fresh one behind it. Without it every start of the app showed grey boxes for the one
/// to two seconds YouTube takes to answer.
struct HomeFeedDisk: Sendable {
    struct Page: Codable, Sendable {
        var savedAt: Date
        /// Whether it was made with Pure YouTube on: the two pages hold different sections.
        var pure: Bool
        var shelves: [HomeShelf]
        var chips: [HomeChip]
    }

    /// Sections kept: what the first two answers bring. The rest load as Home is scrolled.
    static let keptShelves = 8

    let folder: URL

    static let standard = HomeFeedDisk(folder: URL.applicationSupportDirectory.appending(path: "home-feed", directoryHint: .isDirectory))

    /// Named by a digest: the key identifies an account.
    private func file(for listener: String) -> URL {
        let digest = SHA256.hash(data: Data(listener.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(digest).json")
    }

    func page(for listener: String, pure: Bool) -> Page? {
        guard let data = try? Data(contentsOf: file(for: listener)),
              let page = try? JSONDecoder().decode(Page.self, from: data),
              page.pure == pure, !page.shelves.isEmpty else { return nil }
        return page
    }

    /// Written off the main thread: nobody waits for it.
    func save(_ shelves: [HomeShelf], chips: [HomeChip], for listener: String, pure: Bool) {
        let page = Page(savedAt: Date(), pure: pure, shelves: Array(shelves.prefix(Self.keptShelves)), chips: chips)
        let target = file(for: listener)
        let folder = folder
        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try JSONEncoder().encode(page).write(to: target, options: .atomic)
            } catch {
                TrackLog.w("Browse", "Home couldn't be kept for the next opening", error: error, about: nil)
            }
        }
    }

    /// Signed out: nobody's page stays behind.
    func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }
}
