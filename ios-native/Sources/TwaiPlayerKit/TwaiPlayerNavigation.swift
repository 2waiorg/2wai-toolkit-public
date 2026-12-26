// Which pages the player's WebView may load.
//
// The WebView grants the microphone to the page that asks (Call mode), so
// navigation is pinned to the player's own origin. Frames the player makes
// itself (about:blank, about:srcdoc, and blob: URLs created by the player's
// origin) are allowed. Everything else, data: and javascript: URLs included,
// is refused. Same rule as the Flutter toolkit's navigation.dart; the check
// itself is the one the MMM App Clip and the 2wai iOS app ship
// (PlayerHost.allowed).
//
// Pure Foundation, so it is unit-tested on macOS.

import Foundation

public enum TwaiPlayerNavigation {
    /// `scheme://host[:port]` of `url`, lowercased, or nil for a URL without
    /// an http(s) scheme and a host.
    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")"
    }

    /// Whether the player's WebView may navigate to `url`. `playerOrigin` is
    /// the player page's origin, for example `https://player.2wai.ai`.
    public static func allowed(_ url: URL?, playerOrigin: String) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "https", "http":
            return origin(of: url) == playerOrigin
        case "about":
            return url.absoluteString == "about:blank" || url.absoluteString == "about:srcdoc"
        case "blob":
            return url.absoluteString.hasPrefix("blob:\(playerOrigin)/")
        default:
            return false
        }
    }
}
