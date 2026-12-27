/// What [TwaiPlayerView] can do to the page the player runs in. Each
/// platform view hands one over once its page exists.
library;

class PlayerPageControl {
  const PlayerPageControl({required this.unload, required this.reload});

  /// Leave the player page: web blanks the iframe, iOS and Android load
  /// `about:blank` in the WebView. The page's LiveKit room goes with it.
  final void Function() unload;

  /// Load the player page again. It says READY and the host resends the
  /// avatar, card and tools.
  final void Function() reload;
}
