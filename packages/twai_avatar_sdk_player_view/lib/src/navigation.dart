// Which pages the player's WebView may load (iOS and Android).
//
// The WebView grants the microphone to the page that asks (Call mode), so
// navigation is pinned to the player's own origin. `Uri.origin` throws for
// any scheme but http and https, and for a URL without a host, so this check
// only calls it once both are known. Frames the player makes itself
// (about:blank, about:srcdoc, and blob: URLs created by the player's origin)
// are allowed. Everything else, data: and javascript: URLs included, is
// refused.

/// Whether the player's WebView may navigate to [url]. [playerOrigin] is the
/// player page's origin, for example `https://player.2wai.ai`.
bool playerNavigationAllowed(String url, String playerOrigin) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  switch (uri.scheme) {
    case 'http':
    case 'https':
      return _sameOrigin(uri, playerOrigin);
    case 'about':
      return uri.path == 'blank' || uri.path == 'srcdoc';
    case 'blob':
      // blob:https://player.2wai.ai/<uuid>: the inner URL names the origin
      // that created it.
      final inner = Uri.tryParse(uri.path);
      return inner != null && (inner.scheme == 'http' || inner.scheme == 'https') && _sameOrigin(inner, playerOrigin);
    default:
      return false;
  }
}

bool _sameOrigin(Uri uri, String playerOrigin) => uri.host.isNotEmpty && uri.origin == playerOrigin;
