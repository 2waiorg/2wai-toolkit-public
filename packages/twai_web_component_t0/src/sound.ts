/**
 * Whether this page may start sound without a tap, for the page's OWN media
 * (an intro clip, a chime). Not for the player.
 *
 * Browsers refuse audio until the visitor has interacted with the page; a
 * cold QR scan cannot play sound, while someone who already tapped here can.
 *
 * The player handles its own sound inside its frame, and on a phone the
 * frame's audio unlocks only with a tap INSIDE the frame: the player asks
 * with "Tap to start" (no `autostart`) and, since v161, "Tap for sound" when
 * its voice is playing muted. So do not set `autostart` from this probe (a
 * page that may play sound does not make the iframe able to), and never put
 * a layer over the player that takes its taps. Port of the Flutter toolkit's
 * sound.dart, after twai_home_shopping (app/lib/sound_allowed_web.dart).
 */

// 0.05 s of 8 kHz silence.
const SILENT_WAV = 'data:audio/wav;base64,UklGRrQBAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YZABAACAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICA'

/** True when sound may start now: plays a 0.05 s silent clip with sound on
 *  and reports whether the browser allowed it. */
export async function soundAllowedWithoutTap(): Promise<boolean> {
  try {
    const probe = new Audio(SILENT_WAV)
    probe.volume = 0.01
    await Promise.race([
      probe.play(),
      new Promise((_, reject) => setTimeout(() => reject(new Error('timeout')), 800)),
    ])
    probe.pause()
    return true
  } catch {
    return false
  }
}

const GESTURES = ['pointerdown', 'keydown', 'touchend'] as const

/** Resolves when sound may play: at once if it already may, otherwise on the
 *  visitor's next tap or key press on this page (outside the player's iframe:
 *  a gesture inside it belongs to the player). */
export async function whenSoundAllowed(): Promise<void> {
  if (await soundAllowedWithoutTap()) return
  await new Promise<void>(resolve => {
    const onGesture = (e: Event) => {
      // a synthetic event carries no user activation
      if (!e.isTrusted) return
      for (const t of GESTURES) document.removeEventListener(t, onGesture, true)
      resolve()
    }
    for (const t of GESTURES) document.addEventListener(t, onGesture, true)
  })
}
