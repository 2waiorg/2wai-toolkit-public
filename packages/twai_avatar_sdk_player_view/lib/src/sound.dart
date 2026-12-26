/// Whether this page may start sound without a tap, for the app's OWN media
/// (an intro clip, a chime). Not for the player.
///
/// Browsers refuse audio until the visitor has interacted with the page; a
/// cold QR scan cannot play sound, while someone who already tapped here can.
/// Native builds always may.
///
/// The player handles its own sound inside its frame, and on a phone the
/// frame's audio unlocks only with a tap INSIDE the frame: the player asks
/// with "Tap to start" (no `autostart`) and, since v161, "Tap for sound" when
/// its voice is playing muted. So do not set `TwaiPlayerView.autostart` on
/// the web from this probe (a page that may play sound does not make the
/// iframe able to), and never cover the player with a layer that takes its
/// taps. Pattern: twai_home_shopping (app/lib/sound_allowed.dart), which
/// starts its intro clip muted when this says no.
library;

import 'platform/sound_stub.dart' if (dart.library.js_interop) 'platform/sound_web.dart' as impl;

/// True when sound may start now. Web: plays a 0.05 s silent clip with sound
/// on and reports whether the browser allowed it. iOS and Android: true.
Future<bool> twaiSoundAllowedWithoutTap() => impl.soundAllowedWithoutTap();

/// Completes when sound may play: at once if it already may, otherwise on
/// the visitor's next tap or key press on this page. Use it to unmute the
/// app's own media on the first gesture.
Future<void> twaiWhenSoundAllowed() => impl.whenSoundAllowed();
