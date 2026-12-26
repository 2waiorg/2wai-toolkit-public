// Flutter controls drawn over the player.
//
// On the web the player is an <iframe>, and the browser gives every click over
// it to the iframe, never to Flutter, so a button drawn on top of the player
// looks fine and does nothing. TwaiTapThrough puts an invisible HTML layer
// under such a control so the browser hands those clicks back to Flutter (the
// same technique as the pointer_interceptor package, without a plugin that iOS
// would have to build). Native builds hit-test platform views themselves, so
// there it returns the child unchanged. Pattern: twai_home_shopping
// (app/lib/tap_through.dart), used over its top bar and shop sheet.
import 'package:flutter/widgets.dart';

import 'platform/tap_through_stub.dart' if (dart.library.js_interop) 'platform/tap_through_web.dart';

/// Wrap a Flutter control drawn over `TwaiPlayerView` so taps on it reach
/// Flutter on the web. Wrap only the control, never the whole player: a tap
/// anywhere else must still reach the player, which needs it for "Tap to
/// start" and "Tap for sound".
class TwaiTapThrough extends StatelessWidget {
  const TwaiTapThrough({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => tapThrough(child);
}
