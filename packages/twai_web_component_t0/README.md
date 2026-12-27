# @2wai/web-component-t0

**`<twai-player>`: the hosted 2wai avatar player as a custom element.**

`<twai-player>` shows the same player 2wai.ai, gen, the iOS app and the
Flutter `TwaiPlayerView` use (`https://player.2wai.ai/?embed=partner`) in an
iframe. Every player release (the flow-warp idle/talking transition, captions,
the product card, host tools) reaches your page with no toolkit release. The
full attribute and event list is at the top of
[`src/twaiPlayer.ts`](src/twaiPlayer.ts).

The package's main entry has **no npm dependencies**. It is not published to
npm: you build it from this folder and serve the output with your site.

## Build

```bash
git clone https://github.com/2waiorg/2wai-toolkit-public
cd 2wai-toolkit-public/packages/twai_web_component_t0
npm install        # TypeScript only
npm run build      # writes dist/
npm test           # optional: builds, then checks the entry and PlayerView in Node
```

Copy `dist/` into your site so it is served at `/vendor/twai_web_component_t0/`
(or change the import path below to wherever you put it).

## Use

```html
<twai-player id="avatar"
             avatar-id="gen-..."
             avatar-name="Cleopatra"
             idle-url="https://.../idle.mp4"
             mint-url="/api/twai/mint"
             end-url="/api/twai/end"
             style="display:block; width:360px; height:640px"></twai-player>

<script type="module">
  import { defineTwaiPlayer } from '/vendor/twai_web_component_t0/index.js'
  defineTwaiPlayer()   // registers <twai-player>; importing alone defines nothing

  const el = document.getElementById('avatar')
  el.addEventListener('twai-room-ready', e => console.log('room', e.detail.room))
  el.addEventListener('twai-turn-done', () => console.log('reply text arrived'))
</script>
```

- `avatar-id` is the `gen-...` id your server mints with. Look an avatar up
  with `GET /v1/avatars/{owner}/{name}` (the catalog), which also returns its
  `idle_url`.
- Give the element a size. With none it is about 150 px tall.
- Your page's server mints the room (`POST /v1/sessions` with your `sk_`), so
  the key never reaches the browser. `mint-url` is POSTed to and must answer
  with `livekit_url` / `participant_token` / `room_name` (the gateway's reply,
  passed through) and `session_id`. The proxies in
  [`apps/mint_proxy_examples`](../../apps/mint_proxy_examples/) do this:
  point `mint-url` at `<proxy>/v1/sessions` and `end-url` at the same URL.
  `mint-url` is POSTed with no body, so the proxy mints the first entry of
  its `ALLOWED_AVATAR_IDS`.
- Your page's origin must be on the player's `PARTNER_ORIGINS` allow list.
  See [Partner origins](https://developers.2wai.ai/hosted-player/partner-origins/)
  (a `localhost` origin for development needs to be listed too).

Everything the main entry exports: `defineTwaiPlayer`, `TwaiPlayerElement`,
`mintFromUrl`, `endFromUrl`, `PlayerView` (the same player without the tag),
`MintRefused`, `DEFAULT_PLAYER_URL`, `cardJson`, the limits and checks below,
and `soundAllowedWithoutTap` / `whenSoundAllowed`.

### Refused mints

Throw `MintRefused(status, message, retryAfterS)` from a `mint` function: 401,
403, 404 and 429 get a sentence in the player, 503 a wait of `retryAfterS`
seconds (30 when not given). `retryAfterS` is forwarded when above 0, capped at
`MAX_RETRY_AFTER_S` (3600). `mint-url` / `mintFromUrl(url)` read `Retry-After`
on a 429 or 503 (seconds or an HTTP date, via `parseRetryAfter`) and pick up
`session_id` / `sessionId` from the reply.

### Checked before sending

`PlayerView` runs the player's own checks (`toolsProblem`, `cardProblem`,
`lookProblem`; avatar-player `src/partner/protocol.ts`, v165) and reports a
refusal as `twai-error` with `local: true`, once per distinct bad value. A
refused tool list or card is sent as `null`, so the player drops the last good
one; tool calls are dropped while the list is refused. A context over
`MAX_CONTEXT_CHARS` (3600) is cut and reported as a local `context_truncated`;
an opener over 500 is cut.

Constants: `ERROR_REASONS` (`invalid_message`, `context_truncated`,
`connect_failed`, `mint_failed`; player v165 never sends `mint_failed`),
`END_CAUSES` for `twai-ended` (`agent-ended`, `transport-ended`, `ended`),
`END_REASONS`, `TOOL_LIMITS`, `CARD_LIMITS`, and the `MAX_*` caps.

### Ending sessions

Opt in with `end-url` (or the `end` property, a function `(minted, reason)`)
and return `session_id` from your mint:

```html
<twai-player ... mint-url="/api/twai/mint" end-url="/api/twai/end"></twai-player>
```

The element sends `DELETE <end-url>/<session_id>` with `keepalive: true`
(`endFromUrl`) for: the older rooms after a successful re-mint (`remint`), every
room on `pagehide` and when the tag is removed (`destroy`), and every room on
`el.endSessions()` (`app`). On `pagehide` only a request that outlives the page
arrives, so an `end` function should use `fetch` with `keepalive: true` or
`navigator.sendBeacon`. `PlayerView` takes the same as an `endSession` option
and exposes `openSessions` and `endSessions()`.

**`endSessions()` does not stop the player**, and neither does ending a session
on your server: the frame keeps the player, which mints again on the next tap.
To take it down while the tag stays, call `el.close()` (the frame goes blank,
every open room ends with reason `close`, and `sendText` / `prompt` return
false). `el.reload()` loads the player again; it says READY and gets the
avatar, card and tools again. `PlayerView` has the same `close()` and
`reload()`.

### Sound for the page's own media

`soundAllowedWithoutTap()` (a silent-clip probe) and `whenSoundAllowed()`
(resolves on the next tap or key press on the page) are for the page's **own**
media. Don't add `autostart` from them: on a phone the player's frame unlocks
sound only with a tap inside it, so the opener would play muted. An element
stacked over the iframe already gets its own clicks, so there is no
tap-through helper here.

## `<twai-avatar-t0>` (internal, needs twai-web-sdk)

The package also holds `<twai-avatar-t0>`, a transitional T0 (LiveKit)
element that draws the video itself and cross-fades from the idle loop. It is
**not** in the main entry. It imports `@twai/core` and `@twai/mic` from
`2waiorg/twai-web-sdk` (not public) and `livekit-client`, all three optional
peer dependencies, so it has its own entry, `@2wai/web-component-t0/t0`
(`dist/t0.js`), and its own build:

```bash
# needs a checkout of twai-web-sdk (branch feat/livekit-engine, built) at ../../../twai-web-sdk
npm run setup:t0   # npm install --no-save of the two @twai packages + livekit-client
npm run build:t0   # builds everything, including dist/t0.js
```

`npm install` with no arguments removes the `--no-save` packages again; run
`setup:t0` after it. Use the hosted player above unless you need to draw the
video yourself. When the upstream `@twai/web-component` (Mason's
`2waiorg/twai-web-sdk`, [PR #3](https://github.com/2waiorg/twai-web-sdk/pull/3))
ships its T0 shape, this element is deprecated; wire, event names and callable
surface are byte-parallel to that PR, so the migration is a rename.

### Use

```html
<script type="module">
  import { defineTwaiAvatarT0 } from '@2wai/web-component-t0/t0'
  defineTwaiAvatarT0()   // registers <twai-avatar-t0>
</script>

<twai-avatar-t0
  mint-url="https://mint.example.com/v1/sessions"
  idle-url="https://cdn.example.com/idle.mp4"
  stt-url="https://stt.example.com/transcribe"
  autoconnect>
</twai-avatar-t0>

<script type="module">
  const el = document.querySelector('twai-avatar-t0')
  el.addEventListener('twai-ready', () => el.send('Hello.'))
  el.addEventListener('twai-reply', e => console.log(e.detail.text))
  // First-gesture autoplay unlock:
  document.addEventListener('click', () => el.resumePlayback(), { once: true })
</script>
```

For host-side mint (custom auth, non-POST, dynamic body), set the JS property before `connect()`:

```js
import { mintResultFromFetch } from '@twai/core'
const el = document.querySelector('twai-avatar-t0')
el.mint = () => mintResultFromFetch(
  fetch('/mint', { method: 'POST', body: JSON.stringify({ avatar_id: 'gen-...' }) })
)
await el.connect()
```

### Attributes

| Attribute | Required | Default | Description |
|---|---|---|---|
| `mint-url` | one of `mint-url` / JS `mint` | — | URL POSTed to for a `MintResult` |
| `idle-url` | no | — | Looping idle video |
| `poster-url` | no | — | Poster image while idle loads |
| `agent-identity-prefix` | no | `livealman-agent-` | Passed to engine |
| `chat-encoding` | no | `envelope` | `envelope` or `text` |
| `keep-tags` | no | absent | Presence keeps direction tags visible (admin review) |
| `fade-ms` | no | `180` | Idle↔live crossfade duration |
| `autoconnect` | no | absent | Connect on mount |
| `stt-url` | no | absent | When set, renders a push-to-talk MIC button overlay; POSTs recorded audio to this endpoint. Composes [`@twai/mic`](https://github.com/2waiorg/twai-web-sdk/tree/main/packages/mic). |
| `mic-auto-send` | no | (auto-send true) | `"false"` disables auto-send of transcripts after mic release |

### Mic

When `stt-url` is set the element renders a circular MIC overlay button bottom-right of the video. Push-to-talk gesture (pointerdown/up). Disabled while the avatar is speaking (hot-mic feedback mitigation). Auto-sends the transcript on release by default.

Imperative API for hosts driving their own mic button:

```js
el.startMic()               // Promise<void>
el.stopMic()                // Promise<string> — final transcript
el.cancelMic()              // void — abort without transcribing
```

Endpoint contract (matches [`@twai/mic`](https://github.com/2waiorg/twai-web-sdk/tree/main/packages/mic) + [gen-2wai's `/api/gen/dictation/transcribe`](https://github.com/2waiorg/gen-2wai/blob/main/app/api/dictation.py)): `POST` multipart form-data with field `audio` (blob), response `{ "text": "..." }`.

### Events

| Event | Detail |
|---|---|
| `twai-warming` | `{ room }` |
| `twai-ready` | `{ room }` |
| `twai-speaking-start` | — |
| `twai-speaking-stop` | — |
| `twai-reply-start` | `{ replyId }` |
| `twai-reply` | `{ replyId, text }` |
| `twai-reply-complete` | `{ replyId, text, kind }` |
| `twai-ended` | `{ cause }` |
| `twai-notice` | `{ kind }` |
| `twai-error` | `{ error }` |
| `twai-mic-start` | — |
| `twai-mic-stop` | — |
| `twai-transcript` | `{ text }` |
| `twai-mic-error` | `{ error }` |

### Migration to upstream

When Mason's `@twai/web-component` T0 shape ships:

1. Change the import from `@2wai/web-component-t0/t0` to `@twai/web-component/livekit`.
2. Rename `defineTwaiAvatarT0` → `defineTwaiAvatarLiveKit`.
3. Change the tag from `<twai-avatar-t0>` to `<twai-avatar-lk>` (or pass `'twai-avatar-t0'` to `defineTwaiAvatarLiveKit` to keep the toolkit tag).

Nothing else changes — attributes, events, callable methods are identical.
