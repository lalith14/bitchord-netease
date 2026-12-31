import Foundation

/// YouTube's counts, always in K, M and B.
///
/// Asked in Indian English, YouTube writes "45.4 lakh subscribers" and "55.9 crore monthly audience"
/// on some pages and millions on others. The space inside the count is one that doesn't break, which
/// splitting on an ordinary space never sees.
public enum CountText {
    /// `\s` takes the space that doesn't break too.
    private static let indian = try? NSRegularExpression(
        pattern: #"(\d[\d.,]*)\s*(lakh|crore)s?\b(\s*\+?\s*(?:plays?|views?|subscribers?|monthly|listeners?|audience|likes?|followers?|songs?|tracks?)\b)?"#,
        options: [.caseInsensitive]
    )
    private static let grouped = try? NSRegularExpression(pattern: #"^\s*(\d{1,3}(?:,\d{2,3})+)(?![\d.,])"#)

    /// "Harris Jayaraj • 4.8 crore views" as "Harris Jayaraj • 48M views". Only a number that counts
    /// something is touched, so a title that says "10 Crore" keeps its words.
    public static func short(_ text: String) -> String {
        replacing(in: text, countOnly: true)
    }

    /// The same for a text known to be a count, whatever follows the number, and for one written out
    /// in full: "5,59,12,345 views" as "55.9M views".
    public static func shortCount(_ text: String) -> String {
        let text = replacing(in: text, countOnly: false)
        guard let match = grouped?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text),
              let count = Double(text[range].replacingOccurrences(of: ",", with: "")), count >= 100_000 else { return text }
        return text.replacingCharacters(in: range, with: figure(count))
    }

    private static func replacing(in text: String, countOnly: Bool) -> String {
        // Nearly every text has neither word, and this is asked of every one YouTube sends.
        guard text.utf8.count > 5,
              text.range(of: "lakh", options: .caseInsensitive) != nil || text.range(of: "crore", options: .caseInsensitive) != nil,
              let indian else { return text }
        var result = text
        // From the end, so the ranges still ahead stay right.
        for match in indian.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard !countOnly || match.range(at: 3).location != NSNotFound,
                  let whole = Range(NSRange(location: match.range.location,
                                            length: (match.range(at: 3).location == NSNotFound
                                                ? NSMaxRange(match.range) : match.range(at: 3).location) - match.range.location), in: text),
                  let number = Range(match.range(at: 1), in: text), let unit = Range(match.range(at: 2), in: text),
                  let value = Double(text[number].replacingOccurrences(of: ",", with: "")) else { continue }
            let count = value * (text[unit].lowercased() == "crore" ? 10_000_000 : 100_000)
            guard let target = Range(NSRange(whole, in: text), in: result) else { continue }
            result.replaceSubrange(target, with: figure(count))
        }
        return result
    }

    /// Three figures at most, as YouTube writes them: 378M, 42M, 1.24M.
    private static func figure(_ count: Double) -> String {
        let (scale, suffix): (Double, String) = count >= 1e9 ? (1e9, "B") : count >= 1e6 ? (1e6, "M") : (1e3, "K")
        let value = count / scale
        let places = value >= 100 ? 0 : value >= 10 ? 1 : 2
        var figure = String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
        if figure.contains(".") {
            while figure.hasSuffix("0") { figure.removeLast() }
            if figure.hasSuffix(".") { figure.removeLast() }
        }
        return figure + suffix
    }
}
