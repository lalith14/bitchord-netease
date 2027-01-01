// What the lyrics page says when a lyrics source couldn't answer.
import Lyrics

extension LyricsProviderFailure {
    var message: String {
        switch self {
        case .secureConnection: L10n.tr("lyrics_netease_secure_connection")
        case .connection: L10n.tr("lyrics_netease_connection")
        case .timedOut: L10n.tr("lyrics_netease_timed_out")
        case .serviceUnavailable: L10n.tr("lyrics_netease_service_unavailable")
        case .rateLimited: L10n.tr("lyrics_netease_rate_limited")
        case .invalidResponse: L10n.tr("lyrics_netease_invalid_response")
        case .missingMetadata: L10n.tr("lyrics_netease_missing_metadata")
        case .noMatch: L10n.tr("lyrics_netease_no_match")
        case .noTiming: L10n.tr("lyrics_netease_no_timing")
        }
    }
}

extension LyricsSession {
    /// Keep the credit of any usable lyrics, even when a manual switch fails.
    var emptyMessage: String? {
        guard isChecked, lines?.isEmpty != false else { return nil }
        switch providerStates[selectedSource ?? .netEase] {
        case .failed(let failure): return failure.message
        case .fetching: return L10n.lyricsProviderFetching
        default: return nil
        }
    }
}
