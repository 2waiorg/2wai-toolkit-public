// Web: a closed or swiped-away tab never runs dispose, so its live session
// would hold one of the key's slots until the gateway reaps it. `pagehide` is
// the last event a page reliably gets on iPhone Safari (twai_home_shopping
// app/lib/page_exit_web.dart). Only a request that outlives the page reaches
// the server from here: `fetch` with `keepalive: true`, or `sendBeacon`.
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Calls [callback] on `pagehide`. Returns a function that stops listening.
void Function() onPageExit(void Function() callback) {
  final listener = ((web.Event _) => callback()).toJS;
  web.window.addEventListener('pagehide', listener);
  return () => web.window.removeEventListener('pagehide', listener);
}
