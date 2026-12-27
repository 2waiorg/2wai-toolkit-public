/*
 * Copy of twai-web-sdk `packages/web-component/src/twaiPlayer.ts`
 * (PR 2waiorg/twai-web-sdk#5), kept here so the toolkit's JS package needs no
 * new dependency. When @twai/web-component ships <twai-player>, re-point at it and delete
 * this copy. This copy is AHEAD of it since the player v165 parity work
 * (end-url, end, endSessions, Retry-After, session_id): port those across.
 */
/**
 * <twai-player> — the live 2wai avatar player as a tag. It wraps @twai/player's
 * PlayerView, which shows the hosted player (the same one 2wai.ai uses) in an
 * iframe, so the page always gets the current player. Prefer it over
 * <twai-avatar>, which draws the video itself.
 *
 * Attributes:
 *   avatar-id     the avatar_id your server mints with (required)
 *   avatar-name   display name (required)
 *   idle-url      https idle loop (required)
 *   poster-url    poster image
 *   session-key   one conversation; a new key is a new room (default: one per page load)
 *   context       hidden context sent with every turn
 *   opener        hidden first turn so the avatar speaks first
 *   autostart     present => start as soon as the player loads
 *   mint-url      your server's endpoint that mints a room (POST, JSON reply with
 *                 livekit_url/participant_token/room_name or livekitUrl/token/room,
 *                 and session_id/sessionId to end it later). A refused 429/503
 *                 passes its Retry-After on to the player.
 *   end-url       your server's endpoint that ends a session: DELETE
 *                 <end-url>/<session_id>, sent with keepalive so it survives
 *                 the tab closing. Used when the player asks for a new room
 *                 (the older ones), on pagehide, and when the tag is removed.
 *   player-url    override the player page (keep ?embed=partner)
 *
 * Properties: mint (a function, instead of mint-url), end (a function
 *             (minted, reason), instead of end-url), card, tools, theme.
 * Methods:    sendText(text), prompt(text), endSessions(), close(), reload()
 *             (endSessions() does not stop the player; close() does, and
 *             reload() brings it back)
 * Events:     twai-loaded(detail:{capabilities}), twai-room-ready(detail:{room}),
 *             twai-turn-done, twai-ended(detail:{cause}; END_CAUSES),
 *             twai-error(detail:{reason, ref?, detail?, local?}; ERROR_REASONS;
 *             local = refused on this page before sending, e.g. ref TWAI_TOOLS),
 *             twai-card-action(detail:{cardId, actionId}),
 *             twai-tool-call(detail:{name, args}), twai-mint-failed(detail:{status, error})
 */
import {
  MintRefused,
  PlayerView,
  type HostTool,
  type PlayerCard,
  type PlayerEvent,
  type PlayerMint,
  type PlayerTheme,
  type PlayerViewOptions,
} from './playerView.js'
import { parseRetryAfter } from './partnerLimits.js'

const EVENT_NAMES: Record<PlayerEvent['type'], string> = {
  loaded: 'twai-loaded',
  roomReady: 'twai-room-ready',
  turnDone: 'twai-turn-done',
  ended: 'twai-ended',
  error: 'twai-error',
  cardAction: 'twai-card-action',
  toolCall: 'twai-tool-call',
  mintFailed: 'twai-mint-failed',
}

/** Mint through `url` on the page's own server. */
export function mintFromUrl(url: string): () => Promise<PlayerMint> {
  return async () => {
    const r = await fetch(url, { method: 'POST', credentials: 'same-origin' })
    if (!r.ok) {
      const wait = r.status === 429 || r.status === 503 ? parseRetryAfter(r.headers.get('retry-after')) : null
      throw new MintRefused(r.status, `mint ${r.status}`, wait ?? undefined)
    }
    const j = (await r.json()) as Record<string, unknown>
    const pick = (...keys: string[]) => {
      for (const k of keys) if (typeof j[k] === 'string' && j[k]) return j[k] as string
      throw new MintRefused(502, 'mint reply is missing ' + keys.join('/'))
    }
    const sid = j.sessionId ?? j.session_id
    return {
      livekitUrl: pick('livekitUrl', 'livekit_url'),
      token: pick('token', 'participant_token'),
      room: pick('room', 'room_name'),
      ...(typeof sid === 'string' && sid ? { sessionId: sid } : {}),
    }
  }
}

/** End sessions through `url` on the page's own server: DELETE
 *  `<url>/<sessionId>`, with keepalive so it is sent even as the tab closes
 *  (twai_home_shopping's deleteOnExit). A mint without a session id is left
 *  for the gateway to reap. */
export function endFromUrl(url: string): (minted: PlayerMint) => void {
  return (minted: PlayerMint) => {
    if (!minted.sessionId) return
    const base = url.replace(/\/+$/, '')
    try {
      void fetch(`${base}/${encodeURIComponent(minted.sessionId)}`, {
        method: 'DELETE', credentials: 'same-origin', keepalive: true,
      }).catch(() => { /* the gateway reaps it anyway */ })
    } catch { /* the gateway reaps it anyway */ }
  }
}

function randomKey(): string {
  try { return crypto.randomUUID() } catch { return `k${Date.now().toString(36)}${Math.random().toString(36).slice(2)}` }
}

export class TwaiPlayerElement extends HTMLElement {
  private view: PlayerView | null = null
  private pageKey = randomKey()
  private _mint: (() => Promise<PlayerMint>) | null = null
  private _end: ((minted: PlayerMint, reason: string) => void | Promise<void>) | null = null
  private _card: PlayerCard | null = null
  private _tools: HostTool[] | null = null
  private _theme: PlayerTheme | undefined

  static get observedAttributes(): string[] {
    return ['avatar-id', 'avatar-name', 'idle-url', 'poster-url', 'session-key', 'context', 'opener', 'autostart']
  }

  get mint(): (() => Promise<PlayerMint>) | null { return this._mint }
  set mint(fn: (() => Promise<PlayerMint>) | null) { this._mint = fn }

  get end(): ((minted: PlayerMint, reason: string) => void | Promise<void>) | null { return this._end }
  set end(fn: ((minted: PlayerMint, reason: string) => void | Promise<void>) | null) { this._end = fn }

  get card(): PlayerCard | null { return this._card }
  set card(c: PlayerCard | null) { this._card = c; this.view?.update({ card: c }) }

  get tools(): HostTool[] | null { return this._tools }
  set tools(t: HostTool[] | null) { this._tools = t; this.view?.update({ tools: t }) }

  get theme(): PlayerTheme | undefined { return this._theme }
  set theme(t: PlayerTheme | undefined) { this._theme = t; this.view?.update({ theme: t }) }

  connectedCallback(): void {
    if (this.view) return
    // fill the box it is placed in (a custom element is inline with no height otherwise);
    // a page that sizes the tag itself keeps its own size
    this.style.display = this.style.display || 'block'
    this.style.height = this.style.height || '100%'
    this.view = new PlayerView({
      ...this.options(),
      playerUrl: this.getAttribute('player-url') ?? undefined,
      onEvent: e => this.emit(e),
    })
    this.view.mount(this)
  }

  disconnectedCallback(): void {
    this.view?.destroy()
    this.view = null
  }

  attributeChangedCallback(): void {
    if (this.view) this.view.update(this.options())
  }

  sendText(text: string): boolean { return this.view?.sendText(text) ?? false }
  prompt(text: string): boolean { return this.view?.prompt(text) ?? false }
  /** End every session this player minted now (e.g. the visitor left the
   *  screen but the tag stays). */
  endSessions(): void { this.view?.endSessions() }
  /** Unload the player and end its sessions, keeping the tag. Ending a
   *  session on your server does not stop the player; call this too. */
  close(): void { this.view?.close() }
  /** Load the player again after `close()`. */
  reload(): void { this.view?.reload() }

  private options(): Omit<PlayerViewOptions, 'playerUrl' | 'onEvent'> {
    const mintUrl = this.getAttribute('mint-url')
    const endUrl = this.getAttribute('end-url')
    return {
      look: {
        id: this.getAttribute('avatar-id') ?? '',
        name: this.getAttribute('avatar-name') ?? '',
        idleUrl: this.getAttribute('idle-url') ?? '',
        posterUrl: this.getAttribute('poster-url') ?? undefined,
      },
      session: {
        sessionKey: this.getAttribute('session-key') ?? this.pageKey,
        context: this.getAttribute('context'),
        opener: this.getAttribute('opener'),
      },
      autostart: this.hasAttribute('autostart'),
      // the function is looked up at mint time, so setting `mint` after the tag connects works
      mint: () => {
        if (this._mint) return this._mint()
        if (mintUrl) return mintFromUrl(mintUrl)()
        return Promise.reject(new MintRefused(401, 'no mint or mint-url on <twai-player>'))
      },
      // looked up when a session ends, so setting `end` later works too
      endSession: (minted, reason) => {
        if (this._end) return this._end(minted, reason)
        if (endUrl) endFromUrl(endUrl)(minted)
      },
      card: this._card,
      tools: this._tools,
      theme: this._theme,
    }
  }

  private emit(e: PlayerEvent): void {
    const { type, ...detail } = e
    this.dispatchEvent(new CustomEvent(EVENT_NAMES[type], { detail, bubbles: true, composed: true }))
  }
}

export function defineTwaiPlayer(tag = 'twai-player'): void {
  if (typeof customElements === 'undefined') return
  if (!customElements.get(tag)) customElements.define(tag, TwaiPlayerElement)
}
