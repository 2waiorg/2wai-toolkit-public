// Web: ask the browser directly by playing a tiny silent clip with sound on
// (twai_home_shopping app/lib/sound_allowed_web.dart). It plays when this page
// may start audio (the visitor interacted already, or the browser trusts the
// site from past visits); it is refused otherwise, which is every cold QR
// scan.
import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

// 0.05 s of 8 kHz silence.
const _silentWav = 'data:audio/wav;base64,UklGRrQBAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YZABAACAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICA';

Future<bool> soundAllowedWithoutTap() async {
  try {
    final probe = web.HTMLAudioElement()
      ..src = _silentWav
      ..volume = 0.01;
    await probe.play().toDart.timeout(const Duration(milliseconds: 800));
    probe.pause();
    return true;
  } catch (_) {
    return false;
  }
}

const _gestures = ['pointerdown', 'keydown', 'touchend'];

/// Completes at once when sound may play, otherwise on the visitor's next
/// tap, click or key press on this page (outside the player's iframe: a
/// gesture inside it belongs to the player).
Future<void> whenSoundAllowed() async {
  if (await soundAllowedWithoutTap()) return;
  final done = Completer<void>();
  late final JSFunction listener;
  listener = ((web.Event e) {
    // A synthetic event carries no user activation.
    if (!e.isTrusted || done.isCompleted) return;
    for (final t in _gestures) {
      web.document.removeEventListener(t, listener, true.toJS);
    }
    done.complete();
  }).toJS;
  for (final t in _gestures) {
    web.document.addEventListener(t, listener, true.toJS);
  }
  return done.future;
}
