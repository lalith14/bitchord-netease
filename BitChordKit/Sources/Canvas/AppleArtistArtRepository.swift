// Resolves verified Apple Music portraits, videos, wordmarks and colors for artist headers.

import BitChordCore
import Foundation
import os

public struct AppleArtistArt: Codable, Sendable {
    public struct Wordmark: Codable, Sendable {
        public let url: URL
        public let aspect: Double
    }

    /// Packed ARGB values. The portrait and the looping clip can be different photographs.
    public struct Colors: Codable, Sendable {
        public let background: UInt32
        public let accent: UInt32?
    }

    public let heroURL: URL?
    public let canvas: CanvasArtwork?
    public let wordmark: Wordmark?
    public let portraitColors: Colors?
    public let videoColors: Colors?
    public let keyColor: UInt32?
}

public actor AppleArtistArtRepository {
    public static let shared = AppleArtistArtRepository()

    private final class Entry {
        let art: AppleArtistArt?
        init(_ art: AppleArtistArt?) { self.art = art }
    }

    private let cache = NSCache<NSString, Entry>()
    private let log = Logger(subsystem: "com.music.bitchord", category: "AppleArtistArt")

    /// What was found, kept between openings of the app: finding it takes three requests, one after
    /// another, and an artist's page is no quicker the tenth time without it.
    private struct Kept: Codable {
        let art: AppleArtistArt
        let found: Date
    }

    private static let keptFor: TimeInterval = 30 * 24 * 60 * 60
    private static let keptArtists = 200
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("artist-headers.json")
    private var kept: [String: Kept]?

    private init() {
        cache.countLimit = 64
    }

    private func keptArt() -> [String: Kept] {
        if let kept { return kept }
        var read: [String: Kept] = [:]
        if let file = Self.file, let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([String: Kept].self, from: data) {
            let oldest = Date().addingTimeInterval(-Self.keptFor)
            read = saved.filter { $0.value.found > oldest }
        }
        kept = read
        return read
    }

    private func keep(_ art: AppleArtistArt, for browseId: String) {
        var all = keptArt()
        all[browseId] = Kept(art: art, found: Date())
        if all.count > Self.keptArtists, let oldest = all.min(by: { $0.value.found < $1.value.found })?.key {
            all[oldest] = nil
        }
        kept = all
        guard let file = Self.file else { return }
        do {
            try JSONEncoder().encode(all).write(to: file, options: .atomic)
        } catch {
            log.debug("Artist headers not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The artwork found for this channel before, which needs nothing of its page.
    public func remembered(_ browseId: String) -> AppleArtistArt? {
        cache.object(forKey: browseId as NSString)?.art ?? keptArt()[browseId]?.art
    }

    /// Two channels with the same name can have different catalogues. Cache only by channel.
    /// - Parameter isWhole: whether the page has its full lists. The few titles of its first answer
    ///   can prove an artist, but not finding one among them proves nothing.
    public func art(for page: DetailPage, isWhole: Bool = true) async -> AppleArtistArt? {
        guard page.type == .artist, !page.browseId.isEmpty else { return nil }
        let key = page.browseId as NSString
        if let entry = cache.object(forKey: key) { return entry.art }
        if let art = keptArt()[page.browseId]?.art { return art }

        let name = AppleArtistCatalogue.matchKey(page.title)
        let titles = AppleArtistCatalogue.titles(songs: page.songs.value ?? [], sections: page.sections)
        // A self-titled release cannot distinguish two artists with the same name.
        let keys = AppleArtistCatalogue.keys(from: titles).subtracting([name])
        guard !name.isEmpty, !keys.isEmpty else { return nil }

        do {
            let art = try await AppleArtistPhotos.shared.lookup(
                artistName: page.title, matchKey: name, titleKeys: keys, forArtistHeader: true
            ) { try Self.parse($0) }
            try Task.checkCancellation()
            if art != nil || isWhole { cache.setObject(Entry(art), forKey: key) }
            if let art { keep(art, for: page.browseId) }
            return art
        } catch {
            // Keep transient network failures and unrecognised responses eligible for a retry.
            if !Task.isCancelled {
                log.debug("Artist header lookup failed: \(error.localizedDescription, privacy: .public)")
            }
            return nil
        }
    }

    private typealias Object = [String: Any]

    private static func parse(_ html: String) throws -> AppleArtistArt? {
        guard let marker = html.range(of: #"id="serialized-server-data""#),
              let start = html[marker.upperBound...].firstIndex(of: ">"),
              let end = html[start...].range(of: "</script>")?.lowerBound else {
            throw URLError(.cannotParseResponse)
        }
        let data = Data(html[html.index(after: start)..<end].utf8)
        guard let header = findHeader(in: try JSONSerialization.jsonObject(with: data)) else {
            throw URLError(.cannotParseResponse)
        }

        let still = header["artwork"] as? Object ?? header["colorBackdropArtwork"] as? Object
        let portrait = still?["dictionary"] as? Object
        // Apple sometimes puts an album cover in the artist header. Keep the channel
        // portrait and its palette in that case, even if we can use a logo or video.
        let hero = image(portrait, width: 1200, format: "jpg").flatMap {
            AppleArtistPhotos.isArtistPhoto($0.url.absoluteString) ? $0 : nil
        }
        let logo = header["artistLogo"] as? Object
        let wordmark = image(logo?["dictionary"] as? Object, width: 1000, format: "png")
            .map { AppleArtistArt.Wordmark(url: $0.url, aspect: $0.aspect) }
        let video = header["videoArtwork"] as? Object
        let clips = video?["dictionary"] as? Object
        let square = clips?["motionArtistSquare1x1"] as? Object
        let canvas = (square?["video"] as? String).flatMap { value -> CanvasArtwork? in
            guard let url = URL(string: value), url.scheme == "https",
                  url.host?.hasSuffix(".apple.com") == true || url.host?.hasSuffix(".mzstatic.com") == true,
                  url.pathExtension.lowercased() == "m3u8" else { return nil }
            return CanvasArtwork(url: value)
        }
        guard hero != nil || canvas != nil || wordmark != nil else { return nil }
        return AppleArtistArt(
            heroURL: hero?.url, canvas: canvas, wordmark: wordmark,
            portraitColors: hero == nil ? nil : colors(portrait),
            videoColors: colors(square?["previewFrame"] as? Object),
            keyColor: color(header["keyColor"])
        )
    }

    private static func color(_ value: Any?) -> UInt32? {
        guard let hex = value as? String, hex.utf8.count == 6,
              hex.allSatisfy(\.isHexDigit), let rgb = UInt32(hex, radix: 16) else { return nil }
        return 0xFF00_0000 | rgb
    }

    private static func colors(_ art: Object?) -> AppleArtistArt.Colors? {
        guard let background = color(art?["bgColor"]) else { return nil }
        return AppleArtistArt.Colors(background: background, accent: color(art?["textColor1"]))
    }

    /// The enclosing sections vary by storefront. Only the artist header carries artistLogo,
    /// including when its value is null. Ignore videos attached to releases further down the page.
    private static func findHeader(in node: Any) -> Object? {
        if let object = node as? Object {
            if object["artistLogo"] != nil { return object }
            for value in object.values {
                if let header = findHeader(in: value) { return header }
            }
        } else if let array = node as? [Any] {
            for value in array {
                if let header = findHeader(in: value) { return header }
            }
        }
        return nil
    }

    private static func image(
        _ art: Object?, width targetWidth: Int, format: String
    ) -> (url: URL, aspect: Double)? {
        guard let template = art?["url"] as? String, template.contains("{w}"),
              let width = art?["width"] as? Int, width > 0,
              let height = art?["height"] as? Int, height > 0 else { return nil }
        let scaledHeight = Double(targetWidth) * Double(height) / Double(width)
        guard (1...4096).contains(scaledHeight) else { return nil }
        let raw = template.replacingOccurrences(of: "{w}", with: String(targetWidth))
            .replacingOccurrences(of: "{h}", with: String(Int(scaledHeight)))
            .replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: format)
        guard let url = URL(string: raw), url.scheme == "https",
              url.host?.hasSuffix(".mzstatic.com") == true else { return nil }
        return (url, Double(width) / Double(height))
    }
}
