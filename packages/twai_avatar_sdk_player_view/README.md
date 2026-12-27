# twai_avatar_sdk_player_view

Hosts the live 2wai avatar player in a Flutter app: an iframe on web, the system WebView on iOS and Android. Every app gets the same player (`https://player.2wai.ai/?embed=partner`), so a player release (captions, the product card, host tools, reconnects) reaches all of them with no app rebuild.

Your app picks the avatar, the context and the opener. Your **server** mints each room with your `sk_` (`POST /v1/sessions`); the app and the player never hold a key.

Docs: [developers.2wai.ai/hosted-player](https://developers.2wai.ai/hosted-player/).

## Install

Not on pub.dev. Inside this workspace, add it as a dependency. From an app outside the workspace, check out 2wai-toolkit next to the app and point at it by path (the pattern the production consumers use):

```yaml
dependencies:
  twai_avatar_sdk_player_view:

dependency_overrides:
  twai_avatar_sdk_player_view:
    path: ../2wai-toolkit-public/packages/twai_avatar_sdk_player_view
```

Platform setup:

- **iOS:** iOS 14.3 or later (WebRTC in WKWebView), `NSMicrophoneUsageDescription` in `Info.plist`.
- **Android:** `RECORD_AUDIO` and `INTERNET` in `AndroidManifest.xml`.
- **Web:** your app's origin on the player's `PARTNER_ORIGINS` allow list (a 2wai-side change; ask your 2wai contact). Native builds don't need it. See [Partner origins](https://developers.2wai.ai/hosted-player/partner-origins/).

## Minimal example

```dart
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:twai_avatar_sdk_player_view/twai_avatar_sdk_player_view.dart';

void main() => runApp(const MaterialApp(home: AvatarScreen()));

class AvatarScreen extends StatefulWidget {
  const AvatarScreen({super.key});
  @override
  State<AvatarScreen> createState() => _AvatarScreenState();
}

class _AvatarScreenState extends State<AvatarScreen> {
  // One conversation. A new key is a new room.
  final _sessionKey = 'visit-${DateTime.now().millisecondsSinceEpoch}';

  // Your server holds the sk_ and calls POST /v1/sessions. The app never does.
  Future<TwaiPlayerMint> _mint() async {
    final r = await http.post(
      Uri.parse('https://your-server.example.com/api/mint'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'sessionKey': _sessionKey}),
    );
    if (r.statusCode != 200) {
      // Reads Retry-After on a 429 or 503; the player waits that long.
      throw TwaiMintRefused.fromHttp(r.statusCode, retryAfter: r.headers['retry-after']);
    }
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    return TwaiPlayerMint(
      livekitUrl: j['livekit_url'] as String,
      token: j['participant_token'] as String,
      room: j['room_name'] as String,
      sessionId: j['session_id'] as String?, // host-side only, for onEndSession
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: TwaiPlayerView(
          look: const TwaiPartnerLook(
            id: 'gen-xxxxxxxxxxxxxxxxxxxxxxxxxx',
            name: 'Mila',
            idleUrl: 'https://example.com/idle.mp4',
          ),
          session: TwaiPlayerSession(
            sessionKey: _sessionKey,
            opener: 'Greet me in one short sentence.',
          ),
          mint: _mint,
          onEvent: (e) {
            if (e is TwaiMintFailed) debugPrint('mint failed: ${e.status}');
          },
        ),
      );
}
```

(`http` is only for the mint call; use any client.)

## API

### `TwaiPlayerView`

| Parameter | Type | What |
|---|---|---|
| `look` | `TwaiPartnerLook` | **Required.** `id` (the `avatar_id` your server mints with), `name`, `idleUrl` (https), `posterUrl?`. |
| `session` | `TwaiPlayerSession` | **Required.** `sessionKey`; `context?` (hidden, every turn, at most 3,600 characters); `opener?` (hidden first turn, at most 500). A new key or look `id` is a new room; a new `context` alone keeps it. |
| `mint` | `TwaiPlayerMintFn` | **Required.** Called whenever the player needs a room. Return `TwaiPlayerMint(livekitUrl:, token:, room:, sessionId:)`; throw `TwaiMintRefused(status, [message, retryAfterS])` to refuse (401, 403, 404, 429 get a sentence; 503 a wait of `retryAfterS`, else 30 s). `TwaiMintRefused.fromHttp(status, retryAfter: header)` reads `Retry-After` on a 429 or 503 (seconds or an HTTP date). `retryAfterS` is forwarded when above 0, capped at 3,600. |
| `onEndSession` | `TwaiEndSessionFn?` | `(minted, reason)`: end a room the player has left (e.g. `DELETE /v1/sessions/{sid}` through your server). See [Ending sessions](#ending-sessions). |
| `endSessionsInBackground` | `bool` | Default `true`: end the open sessions when the app is `paused` (iOS and Android). |
| `onEvent` | `void Function(TwaiPlayerEvent)` | See events. |
| `controller` | `TwaiPlayerController?` | See below. |
| `tools` | `List<TwaiHostTool>?` | Actions the avatar can take in your app (cap `tools`). Up to 8 tools, 4 `TwaiToolParam`s each. A list the player would refuse is refused in the app (see [Checked before sending](#checked-before-sending)). |
| `card` | `TwaiCard?` | The item on the player's card (cap `card`), with an optional `TwaiCardAction`. Cut to the player's limits before sending. |
| `theme` | `TwaiPlayerTheme?` | `accent` (`#rrggbb`), `topInset` (logical px your top bar covers, at most 240; cap `chipInset`). |
| `autostart` | `bool?` | Audio without a tap. Default `true` native, `false` web. |
| `playerUrl` | `String` | Default `kTwaiPlayerUrl`. Read once. |

### `TwaiPlayerController`

| Member | What |
|---|---|
| `sendText(text)` | The visitor's turn (e.g. from your own speech-to-text), at most 1,000 characters. `false` until ready. |
| `prompt(text)` | A hidden host turn (`TWAI_PROMPT`, cap `prompt`), at most 500 characters. `false` when the player can't take it. |
| `isReady` | Loaded and took its avatar. |
| `readiness` | `isReady` as a `ValueListenable<bool>`, for controls that wait for the player. |
| `capabilities` | `card`, `theme`, `prompt`, `tools`, `chipInset`; empty until loaded. |
| `supportsCard` | Keep your own product UI while false. |
| `openSessions` | Rooms minted for this player and not yet ended, oldest first. |
| `endSessions()` | Ends every open session now through `onEndSession` (reason `app`). **Does not stop the player**: the page stays up and mints again on the next tap. |
| `close()` | Unloads the player (web blanks the iframe; iOS and Android load `about:blank`) and ends the open sessions (reason `close`). `isReady` turns false and `sendText` / `prompt` return false. |
| `reload()` | Loads the player again after `close()`: it says READY and gets the avatar, card and tools again. A new `key` on the view does the same. |

### Events (`TwaiPlayerEvent`, sealed)

| Event | Fields |
|---|---|
| `TwaiPlayerLoaded` | `capabilities`, `supportsCard` |
| `TwaiRoomReady` | `room` |
| `TwaiTurnDone` | |
| `TwaiSessionEnded` | `cause` (one of `TwaiEndCause`) |
| `TwaiCardActionPressed` | `cardId`, `actionId` |
| `TwaiToolCall` | `name`, `args`, `str(key)`, `integer(key)` |
| `TwaiPlayerError` | `reason` (one of `TwaiErrorReason`), `ref?`, `detail?`, `local`, `cardRefused`, `toolsRefused`, `avatarRefused` |
| `TwaiMintFailed` | `status`, `error` |

### Constants (`limits.dart`)

- `TwaiErrorReason`: `invalidMessage`, `contextTruncated`, `connectFailed`, `mintFailed` (declared; player v165 never sends it).
- `TwaiEndCause` (`TwaiSessionEnded.cause`): `agentEnded` (`agent-ended`), `transportEnded` (`transport-ended`), `ended` (no cause given).
- `TwaiEndReason` (`onEndSession`'s reason): `remint`, `background`, `pagehide`, `dispose`, `app`, `close`.
- `kTwaiMaxContextChars` 3,600, `kTwaiMaxOpenerChars` 500, `kTwaiMaxSendChars` 1,000, `kTwaiMaxSessionKeyChars` 200, `kTwaiMaxNameChars` 80, `kTwaiMaxRetryAfterS` 3,600, `TwaiToolLimits`, `TwaiCardLimits`.
- The checks themselves: `twaiToolsProblem`, `twaiCardProblem`, `twaiLookProblem`, `twaiParseRetryAfter`, `twaiSafeSlice`, `twaiAllowedMediaUrl`.

Also exported: `PartnerHost` and `PartnerSend`, the platform-free protocol host the widget wraps (for tests or a custom view).

## Checked before sending

The view runs the player's own checks (avatar-player `src/partner/protocol.ts`, v165) before sending, and reports a refusal as `TwaiPlayerError.local(...)` (`local: true`, `detail` says what's wrong), once per distinct bad value, when the view would send it (after `TwaiPlayerLoaded`):

- **Tools** (`toolsRefused`, `ref: TWAI_TOOLS`): the player is sent `tools: null`, so the avatar never keeps the last good list, and tool calls are dropped until the list is valid.
- **Card** (`cardRefused`, `ref: TWAI_CARD`): the player is sent `card: null`, so the old card comes off. Over-long text is cut, not refused.
- **Look or session key** (`avatarRefused`, `ref: TWAI_PARTNER_AVATAR`): nothing is sent.
- **Context** over 3,600 is cut (surrogate-safe) and reported as a local `context_truncated`. An opener over 500 is cut.

## Ending sessions

Opt in with `onEndSession` and return `sessionId` from `mint` (your server passes on `POST /v1/sessions`' `session_id`; it is never sent to the player). The view keeps a ledger of the rooms it minted and ends:

| `reason` | When |
|---|---|
| `remint` | The older rooms, after a successful new mint. A failed mint ends nothing. |
| `background` | Every room, on `paused` (iOS and Android), unless `endSessionsInBackground: false`. |
| `pagehide` | Every room, when the tab closes (web). Only a request that outlives the page arrives: `fetch` with `keepalive: true` or `navigator.sendBeacon`. |
| `dispose` | Every room, when the view leaves the tree. |
| `app` | Every room, on `controller.endSessions()`. |
| `close` | Every room, on `controller.close()`. |

Ending a session on your server, or with `endSessions()`, does not stop the player. To take the player down while the view stays mounted, call `controller.close()`; `controller.reload()` opens it again.

`onEndSession` is called without waiting; an exception from it is ignored (the gateway reaps a session anyway).

## Web helpers

- **`TwaiTapThrough`**: on web the player is an iframe that takes every click over it, so a Flutter control drawn on top does nothing. Wrap the control (only the control, never the player) in `TwaiTapThrough(child: ...)`. Native returns the child unchanged.
- **`twaiSoundAllowedWithoutTap()` / `twaiWhenSoundAllowed()`**: whether the page may start sound now (a silent-clip probe on web; always true native), and a future that completes on the next tap or key press on the page. For your app's **own** media only. Don't set `autostart` on the web from it: the player's frame unlocks sound only with a tap inside the frame, so the opener would play muted and the player would ask "Tap for sound" mid-line.

## Voice: `TwaiPlayerMic`

The app listens with its own speech-to-text and sends the words as the visitor's turn (`TWAI_SEND`), as twai_home_shopping does. This package ships no recognizer (that would put a speech plugin and its permission strings into every app). `TwaiPlayerMic` connects any mic control to the player: it is enabled only once the player is ready, and its `send` goes through `controller.sendText`.

With the toolkit's `TwaiMicButton` and a `Transcriber` (package `twai_avatar_sdk`):

```dart
TwaiPlayerMic(
  controller: _player,                       // the one given to TwaiPlayerView
  onUndelivered: (_) => _say("That didn't reach your host. Try again."),
  builder: (context, mic) => TwaiMicButton(
    transcriber: _transcriber,                // e.g. DefaultTranscriber()
    enabled: mic.enabled,
    onTranscript: mic.send,
  ),
)
```

Your own button works the same way: disable it while `mic.enabled` is false and pass the final words to `mic.send`. `enabled:` on `TwaiPlayerMic` is your own switch, ANDed with readiness (`controller.readiness`). It doesn't hold the mic while the avatar speaks (the player has no "speaking started" event); to do that, set a flag when you send and clear it on `TwaiTurnDone`:

```dart
TwaiPlayerMic(
  controller: _player,
  enabled: !_answering,          // cleared in onEvent on TwaiTurnDone / TwaiSessionEnded
  onUndelivered: (_) => setState(() => _answering = false),
  builder: (context, mic) => TwaiMicButton(
    transcriber: _transcriber,
    enabled: mic.enabled,
    onTranscript: (text) {
      if (text.trim().isEmpty) return;
      setState(() => _answering = true);
      mic.send(text);
    },
  ),
)
```

## Context: `TwaiContextBuilder`

Builds `TwaiPlayerSession.context`, cut to its budget (default 3,600, the player's cap) without splitting a surrogate pair. Generalised from twai_home_shopping's `product_context.dart`, with the same wording and cutting order.

```dart
final context = (TwaiContextBuilder(header: '[PRODUCT ON SCREEN]', audience: 'shopper', budget: 3500)
      ..onScreen(p.name, id: p.sku, idLabel: 'SKU')
      ..screen(_screenNow)                      // "the cart is open over you"
      ..state('Cart', _cartLines, note: 'subtotal $_total')
      ..actions(canAct: true)                   // you gave the player host tools
      ..fact("Today's special", '${p.price}, down from the retail price of ${p.retail}')
      ..facts('Specs', p.specs)
      ..approvedClaims(p.claims)
      ..catalog("Today's show", [for (final s in show) TwaiContextItem(s.sku, s.name, detail: s.price)],
          idLabel: 'SKU', detailLabel: 'price')
      ..extra('Q: Is it loud? A: About 50 dB.')
      ..neverSay(p.doNotSay)
      ..onlyTheseFacts(topic: 'product'))
    .build();
```

Over budget, in order: the `extra`s go from the end, catalog names shorten to four words, the `earlier` line goes, the catalog keeps only ids and details, then whole lines go from the end of the head (the header and the on-screen line stay). The end (`alreadySaid`, `neverSay`, `note`s, the closing rule) is never cut while it fits. With nothing on screen, skip `onScreen` and add a `line`, e.g. "No product is on screen: the shopper is browsing today's show. Help them pick one."

## Docs

- [Hosted player overview](https://developers.2wai.ai/hosted-player/) (the mint rule, the server route)
- [Flutter: TwaiPlayerView](https://developers.2wai.ai/hosted-player/flutter/)
- [Host tools](https://developers.2wai.ai/hosted-player/host-tools/)
- [Product context](https://developers.2wai.ai/hosted-player/product-context/)
- [Cards and theme](https://developers.2wai.ai/hosted-player/cards-and-theme/)
- [Partner protocol](https://developers.2wai.ai/hosted-player/protocol/) (source: avatar-player `src/partner/protocol.ts`)
- [Partner origins](https://developers.2wai.ai/hosted-player/partner-origins/)
