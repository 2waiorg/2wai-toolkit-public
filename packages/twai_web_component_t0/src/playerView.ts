/*
 * Copy of twai-web-sdk `packages/player/src/playerView.ts`
 * (PR 2waiorg/twai-web-sdk#5), kept here so the toolkit's JS package needs no
 * new dependency. When @twai/player ships PlayerView, re-point at it and delete
 * this copy. This copy is AHEAD of it since the player v165 parity work
 * (partnerLimits.ts checks, retryAfterS, the session ledger): port those across.
 */
/**
 * PlayerView — the live 2wai avatar player, hosted in an iframe.
 *
 * This is the recommended way to put a 2wai avatar on a web page. Instead of
 * drawing the video itself, it shows the same player 2wai.ai, gen, the iOS app
 * and the Flutter toolkit's TwaiPlayerView use (`player.2wai.ai/?embed=partner`),
 * so every player release (the flow-warp idle/talking transition, captions,
 * the product card, host tools) reaches your page with no SDK upgrade.
 *
 * It speaks the player's partner embed protocol, v1 (avatar-player
 * docs/partner-protocol.md), and is a line-for-line port of the Flutter
 * toolkit's PartnerHost (twai_avatar_sdk_player_view/lib/src/partner_host.dart).
 * Keep the two in step.
 *
 * Two things your side provides:
 *  - a `mint` function that asks YOUR server for a room. Your server calls the
 *    Developer API (`POST /v1/sessions`) with your `sk_` key; the key never
 *    reaches the page or the player.
 *  - your page's origin on the player's allow list (`PARTNER_ORIGINS`). Ask
 *    2wai to add it; until then the player ignores your page's messages.
 *
 * `AvatarView` (the self-drawn two-video view) stays available for apps that
 * need raw control over the stream, but it does not get player features.
 */

import {
  END_REASONS,
  ERROR_REASONS,
  MAX_CONTEXT_CHARS,
  MAX_OPENER_CHARS,
  MAX_RETRY_AFTER_S,
  MAX_SEND_CHARS,
  cardProblem,
  isAllowedMediaUrl,
  lookProblem,
  safeSlice,
  toolsProblem,
} from './partnerLimits.js'

export const DEFAULT_PLAYER_URL = 'https://player.2wai.ai/?embed=partner'

/** The avatar to show, as the Developer API describes it
 *  (`GET /v1/avatars/{owner}/{name}`: avatar_id, display_name, idle_url, poster_url). */
export interface PlayerLook {
  /** The `avatar_id` your server mints with (`gen-...` or `avt_...`). */
  id: string
  name: string
  /** https idle loop shown before and between replies. */
  idleUrl: string
  posterUrl?: string
}

/** One conversation. A new `sessionKey` is a new room; changing only
 *  `context` keeps the room. */
export interface PlayerSession {
  sessionKey: string
  /** Hidden context sent with every turn, at most 3,600 characters. A longer
   *  one is cut before it is sent and reported as a local `context_truncated`
   *  error, as the player itself would. */
  context?: string | null
  /** Hidden first turn so the avatar speaks first, at most 500 characters
   *  (the player refuses the whole handoff over that, so it is cut first). */
  opener?: string | null
}

/** `accent` (#rrggbb) paints the card's button; `topInset` (CSS px, at most
 *  240) is how much of the frame's top your own bar covers. */
export interface PlayerTheme {
  accent?: string
  topInset?: number
}

export interface PlayerCard {
  id: string
  title: string
  eyebrow?: string
  price?: string
  compareAt?: string
  note?: string
  /** https only (plain http only for localhost, in development). */
  imageUrl?: string
  details?: string[]
  fine?: string
  action?: { id: string; label: string }
}

export interface HostToolParam {
  name: string
  type: 'string' | 'integer'
  description?: string
  required?: boolean
  enum?: string[]
  minimum?: number
  maximum?: number
}

/** An action your page offers the avatar, e.g. add to cart. `name` is
 *  `host_` + snake case; up to 8 tools, 4 parameters each (`TOOL_LIMITS`).
 *  A list the player would refuse is refused here (a local `error` event with
 *  `ref: 'TWAI_TOOLS'`) and the avatar gets no tools until it is fixed. */
export interface HostTool {
  name: string
  description: string
  parameters?: HostToolParam[]
}

/** What `mint` resolves to: the Developer API's `POST /v1/sessions` answer
 *  (`livekit_url`, `participant_token`, `room_name`). */
export interface PlayerMint {
  livekitUrl: string
  token: string
  room: string
  /** The Developer API's `session_id`, when your server passes it on. Never
   *  sent to the player; it is what `endSession` gets to end the session
   *  with (`DELETE /v1/sessions/{sid}` on your server). */
  sessionId?: string
}

/** Throw from `mint` to refuse with a status the player can explain
 *  (401, 403, 404, 429 get a sentence; 503 a wait, of `retryAfterS` seconds
 *  when given, else 30). */
export class MintRefused extends Error {
  constructor(readonly status: number, message = '', readonly retryAfterS?: number) {
    super(message || `mint refused (${status})`)
    this.name = 'MintRefused'
  }
}

export type PlayerEvent =
  | { type: 'loaded'; capabilities: Set<string> }
  | { type: 'roomReady'; room: string }
  | { type: 'turnDone' }
  | { type: 'ended'; cause: string }
  /** `local`: refused on this page before sending, by the player's own
   *  checks (partnerLimits.ts); otherwise the player's `TWAI_ERROR`. */
  | { type: 'error'; reason: string; ref?: string; detail?: string; local?: boolean }
  | { type: 'cardAction'; cardId: string; actionId: string }
  | { type: 'toolCall'; name: string; args: Record<string, string | number> }
  | { type: 'mintFailed'; status: number; error: unknown }

export interface PlayerViewOptions {
  look: PlayerLook
  session: PlayerSession
  mint: () => Promise<PlayerMint>
  /** Start the session as soon as the player loads (default false: the
   *  visitor starts it). */
  autostart?: boolean
  theme?: PlayerTheme
  card?: PlayerCard | null
  tools?: HostTool[] | null
  /** Override the player page, e.g. a staging player. Must keep `?embed=partner`. */
  playerUrl?: string
  onEvent?: (event: PlayerEvent) => void
  /** Ends one session your server minted, e.g. `DELETE /v1/sessions/{sid}`
   *  through your server. The view keeps a ledger of the rooms it minted and
   *  ends the older ones when the player asks for a new room, and every one
   *  on `pagehide` and `destroy()`. Called without waiting; a failure is
   *  ignored (the gateway reaps a session anyway). `reason` is one of
   *  `END_REASONS`. */
  endSession?: (minted: PlayerMint, reason: string) => void | Promise<void>
}

type Msg = Record<string, unknown>

function cut(s: string, max: number): string {
  const t = s.trim()
  return t.length <= max ? t : `${t.slice(0, max - 1).trimEnd()}…`
}

function opt(s: string | undefined, max: number): string | undefined {
  return s === undefined || s.trim() === '' ? undefined : cut(s, max)
}

/** The card as the player takes it, cut to its limits (a card over a limit
 *  would be refused whole). */
export function cardJson(c: PlayerCard): Msg {
  const out: Msg = { id: c.id.length <= 80 ? c.id : c.id.slice(0, 80), title: cut(c.title, 120) }
  const add = (k: string, v: string | undefined) => { if (v !== undefined) out[k] = v }
  add('eyebrow', opt(c.eyebrow, 24))
  add('price', opt(c.price, 24))
  add('compareAt', opt(c.compareAt, 24))
  add('note', opt(c.note, 32))
  if (isAllowedMediaUrl(c.imageUrl)) out.imageUrl = c.imageUrl
  const details = (c.details ?? []).filter(d => d.trim() !== '').slice(0, 5).map(d => cut(d, 140))
  if (details.length) out.details = details
  add('fine', opt(c.fine, 120))
  if (c.action) out.action = { id: c.action.id, label: cut(c.action.label, 24) }
  return out
}

function themeJson(t: PlayerTheme | undefined): Msg | null {
  if (!t) return null
  const out: Msg = {}
  if (t.accent) out.accent = t.accent
  if ((t.topInset ?? 0) > 0) out.topInset = Math.round(t.topInset!)
  return Object.keys(out).length ? out : null
}

function toolsJson(tools: HostTool[] | null | undefined): Msg[] | null {
  if (!tools || tools.length === 0) return null
  return tools.map(t => ({ name: t.name, description: t.description, parameters: t.parameters ?? [] }))
}

export class PlayerView {
  private opts: PlayerViewOptions
  private readonly playerUrl: string
  private readonly playerOrigin: string
  private iframe: HTMLIFrameElement | null = null
  private ready = false
  /** Set by `close()`: messages are dropped until `reload()`. */
  private closed = false
  private caps = new Set<string>()
  private sentCard: string | undefined
  private sentTools: string | undefined
  private refusedAvatar: string | undefined
  /** The session ledger: rooms minted for the player and not yet ended. */
  private open: PlayerMint[] = []
  private readonly onMessage = (e: MessageEvent) => {
    if (this.closed || !this.iframe || e.source !== this.iframe.contentWindow || e.origin !== this.playerOrigin) return
    void this.handle(e.data)
  }
  // A closed or swiped-away tab never calls destroy(); `pagehide` is the last
  // event a page reliably gets on iPhone Safari (twai_home_shopping).
  private readonly onPageHide = () => this.endSessions(END_REASONS.pagehide)

  constructor(opts: PlayerViewOptions) {
    this.opts = { ...opts }
    this.playerUrl = opts.playerUrl ?? DEFAULT_PLAYER_URL
    this.playerOrigin = new URL(this.playerUrl).origin
  }

  /** Whether the player has loaded and answered. */
  get playerReady(): boolean {
    return this.ready
  }

  /** What the loaded player can do (`card`, `theme`, `prompt`, `tools`,
   *  `chipInset`); empty until it loads. */
  get capabilities(): ReadonlySet<string> {
    return this.caps
  }

  /** Rooms minted and not yet ended, oldest first. */
  get openSessions(): readonly PlayerMint[] {
    return [...this.open]
  }

  /** Ends every open session through `endSession` and forgets them.
   *  This does NOT stop the player: the page keeps rendering a room that no
   *  longer exists and mints again on the next tap. Use `close()` for that. */
  endSessions(reason: string = END_REASONS.app): void {
    const gone = this.open
    this.open = []
    for (const m of gone) this.end(m, reason)
  }

  /** Put the player in `container` (it fills it) and return the iframe. */
  mount(container: HTMLElement): HTMLIFrameElement {
    if (this.iframe) return this.iframe
    const f = document.createElement('iframe')
    f.className = 'twai-player-frame'
    f.src = this.playerUrl
    f.title = this.opts.look.name
    f.allow = 'camera; microphone; autoplay; screen-wake-lock'
    f.style.cssText = 'display:block;width:100%;height:100%;border:0;background:#000'
    window.addEventListener('message', this.onMessage)
    window.addEventListener('pagehide', this.onPageHide)
    container.appendChild(f)
    this.iframe = f
    return f
  }

  /** Change what the player shows. A new session key or avatar is a new
   *  room; the same room with a new context or theme keeps it. */
  update(next: Partial<Omit<PlayerViewOptions, 'playerUrl'>>): void {
    const prev = this.opts
    this.opts = { ...prev, ...next }
    if (!this.ready) return
    const s = this.opts.session, p = prev.session
    const sameRoom = p.sessionKey === s.sessionKey && prev.look.id === this.opts.look.id
    if (sameRoom) {
      if ((p.opener ?? null) !== (s.opener ?? null)) {
        // the same key and avatar again is a refresh: the room stays and takes
        // the new context and opener together
        this.sendAvatar()
      } else if ((p.context ?? null) !== (s.context ?? null)) {
        this.send({ type: 'TWAI_CONTEXT', v: 1, context: this.contextToSend(s.context, 'TWAI_CONTEXT') })
      }
      const a = JSON.stringify(themeJson(prev.theme)), b = JSON.stringify(themeJson(this.opts.theme))
      if (a !== b && this.caps.has('chipInset')) {
        this.send({ type: 'TWAI_THEME', v: 1, theme: themeJson(this.opts.theme) ?? {} })
      }
    } else {
      this.sendAvatar()
    }
    this.syncCard()
    this.syncTools()
  }

  /** Send the visitor's words as their turn (for pages with their own
   *  speech-to-text). False while the player is not ready or the text is empty. */
  sendText(text: string): boolean {
    const t = text.trim()
    if (!this.ready || !t) return false
    this.send({ type: 'TWAI_SEND', v: 1, text: safeSlice(t, MAX_SEND_CHARS) })
    return true
  }

  /** A hidden host turn the avatar answers (player cap `prompt`). */
  prompt(text: string): boolean {
    const t = text.trim()
    if (!this.ready || !this.caps.has('prompt') || !t) return false
    this.send({ type: 'TWAI_PROMPT', v: 1, text: safeSlice(t, MAX_OPENER_CHARS) })
    return true
  }

  /** Leave the room and unload the player, keeping the frame (it goes
   *  blank): open sessions end through `endSession` (reason `close`), and
   *  `playerReady` turns false, so `sendText` / `prompt` return false until
   *  `reload()`. Ending a session on your server does not do this; call both. */
  close(): void {
    if (!this.iframe || this.closed) return
    this.closed = true
    this.endSessions(END_REASONS.close)
    this.forgetPlayer()
    this.iframe.src = 'about:blank'
  }

  /** Load the player again (after `close()`, or to start over). It says
   *  READY and gets the avatar, card and tools again; `update()` it with a
   *  new `sessionKey` first for a new conversation. */
  reload(): void {
    if (!this.iframe) return
    this.closed = false
    this.forgetPlayer()
    this.iframe.src = this.playerUrl
  }

  /** Remove the player, ending its open sessions. */
  destroy(): void {
    this.endSessions(END_REASONS.destroy)
    window.removeEventListener('message', this.onMessage)
    window.removeEventListener('pagehide', this.onPageHide)
    this.iframe?.remove()
    this.iframe = null
    this.closed = false
    this.forgetPlayer()
  }

  /** The page is gone: nothing more is sent until a player says READY. */
  private forgetPlayer(): void {
    this.ready = false
    this.caps = new Set()
    this.sentCard = this.sentTools = undefined
  }

  private send(msg: Msg): void {
    this.iframe?.contentWindow?.postMessage(msg, this.playerOrigin)
  }

  private emit(e: PlayerEvent): void {
    try { this.opts.onEvent?.(e) } catch { /* the host's handler must not break the protocol */ }
  }

  /** What the page refused before sending, reported as the player would. */
  private refuse(reason: string, ref: string, detail: string): void {
    this.emit({ type: 'error', reason, ref, detail, local: true })
  }

  private end(m: PlayerMint, reason: string): void {
    try {
      const r = this.opts.endSession?.(m, reason)
      if (r && typeof (r as Promise<void>).catch === 'function') (r as Promise<void>).catch(() => { /* reaped anyway */ })
    } catch { /* the gateway reaps it anyway */ }
  }

  /** An over-long context is cut, never dropped, and reported as
   *  `context_truncated` (the player's own rule). */
  private contextToSend(context: string | null | undefined, ref: string): string | null {
    if (!context) return null
    if (context.length <= MAX_CONTEXT_CHARS) return context
    this.refuse(ERROR_REASONS.contextTruncated, ref, `context cut to ${MAX_CONTEXT_CHARS} characters`)
    return safeSlice(context, MAX_CONTEXT_CHARS)
  }

  private sendAvatar(): void {
    const { look, session } = this.opts
    const problem = lookProblem(look, session.sessionKey)
    if (problem) {
      const key = JSON.stringify([look, session.sessionKey])
      if (key !== this.refusedAvatar) this.refuse(ERROR_REASONS.invalidMessage, 'TWAI_PARTNER_AVATAR', problem)
      this.refusedAvatar = key
      return
    }
    this.refusedAvatar = undefined
    const msg: Msg = {
      type: 'TWAI_PARTNER_AVATAR',
      v: 1,
      avatar: {
        id: look.id,
        name: look.name,
        idleUrl: look.idleUrl,
        ...(look.posterUrl ? { posterUrl: look.posterUrl } : {}),
      },
      sessionKey: session.sessionKey,
      context: this.contextToSend(session.context, 'TWAI_PARTNER_AVATAR'),
      opener: session.opener ? safeSlice(session.opener, MAX_OPENER_CHARS) : null,
      autostart: this.opts.autostart ?? false,
    }
    const theme = themeJson(this.opts.theme)
    if (theme) msg.theme = theme
    this.send(msg)
  }

  private syncCard(force = false): void {
    if (!this.ready || !this.caps.has('card')) return
    const card = this.opts.card
    const problem = card ? cardProblem(card) : null
    // a refused card takes the old one off screen: it describes something the
    // page has moved on from
    const json = card && !problem ? cardJson(card) : null
    const key = problem ? `refused:${JSON.stringify(cardJson(card!))}` : JSON.stringify(json)
    if (!force && key === this.sentCard) return
    this.sentCard = key
    if (problem) this.refuse(ERROR_REASONS.invalidMessage, 'TWAI_CARD', problem)
    this.send({ type: 'TWAI_CARD', v: 1, card: json })
  }

  private syncTools(force = false): void {
    if (!this.ready || !this.caps.has('tools')) return
    const tools = this.opts.tools
    const problem = tools ? toolsProblem(tools) : null
    // a refused list clears the player's tools rather than leaving the last
    // good list on: the avatar must never offer what the page took back
    const json = problem ? null : toolsJson(tools)
    const key = problem ? `refused:${JSON.stringify(tools)}` : JSON.stringify(json)
    if (!force && key === this.sentTools) return
    this.sentTools = key
    if (problem) this.refuse(ERROR_REASONS.invalidMessage, 'TWAI_TOOLS', problem)
    this.send({ type: 'TWAI_TOOLS', v: 1, tools: json })
  }

  private async handle(raw: unknown): Promise<void> {
    let m: unknown = raw
    if (typeof m === 'string') {
      if (m.length > 64 * 1024) return
      try { m = JSON.parse(m) } catch { return }
    }
    if (!m || typeof m !== 'object') return
    const msg = m as Msg
    const str = (k: string) => (typeof msg[k] === 'string' ? (msg[k] as string) : undefined)
    switch (msg.type) {
      case 'TWAI_PARTNER_READY': {
        const caps = Array.isArray(msg.caps) ? msg.caps : []
        this.caps = new Set(caps.filter((c): c is string => typeof c === 'string' && c.length <= 32))
        this.ready = true
        this.emit({ type: 'loaded', capabilities: new Set(this.caps) })
        this.sendAvatar()
        // a (re)loaded player starts with no card or tools: always resend
        this.syncCard(true)
        this.syncTools(true)
        return
      }
      case 'TWAI_ERROR': {
        const reason = str('reason')
        if (!reason || reason.length > 40) return
        const ref = str('ref'), detail = str('detail')
        this.emit({
          type: 'error',
          reason,
          ...(ref && ref.length <= 40 ? { ref } : {}),
          ...(detail ? { detail: detail.slice(0, 200) } : {}),
        })
        return
      }
      case 'TWAI_ACTION': {
        const cardId = str('cardId'), actionId = str('actionId')
        if (!cardId || !actionId || cardId.length > 80 || actionId.length > 40) return
        this.emit({ type: 'cardAction', cardId, actionId })
        return
      }
      case 'TWAI_TOOL_CALL': {
        const name = str('name')
        // only a list the page actually sent declares anything
        const tools = this.opts.tools ?? []
        if (!name || toolsProblem(tools) || !tools.some(t => t.name === name)) return
        const args: Record<string, string | number> = {}
        const raw = msg.args
        if (raw && typeof raw === 'object') {
          for (const [k, v] of Object.entries(raw as Msg)) {
            if (typeof v === 'string' || (typeof v === 'number' && Number.isInteger(v))) args[k] = v
          }
        }
        this.emit({ type: 'toolCall', name, args })
        return
      }
      case 'TWAI_MINT_REQUEST': {
        const requestId = str('requestId')
        if (!requestId || requestId.length > 100) return
        await this.answerMint(requestId)
        return
      }
      case 'TWAI_ROOM_READY':
        this.emit({ type: 'roomReady', room: str('room') ?? '' })
        return
      case 'TWAI_TURN_DONE':
        this.emit({ type: 'turnDone' })
        return
      case 'TWAI_ENDED':
        this.emit({ type: 'ended', cause: str('cause') ?? 'ended' })
        return
      default:
        return
    }
  }

  private async answerMint(requestId: string): Promise<void> {
    try {
      const m = await this.opts.mint()
      // the player asked for a new room, so it has left the older ones: free
      // their slots now (twai_home_shopping's HostClient.mint)
      const older = this.open
      this.open = [m]
      for (const o of older) this.end(o, END_REASONS.remint)
      this.send({ type: 'TWAI_MINT_RESULT', v: 1, requestId, livekitUrl: m.livekitUrl, token: m.token, room: m.room })
    } catch (e) {
      const status = e instanceof MintRefused ? e.status : 502
      const error = e instanceof MintRefused ? e.message : 'mint failed'
      this.emit({ type: 'mintFailed', status, error: e })
      const msg: Msg = { type: 'TWAI_MINT_RESULT', v: 1, requestId, status, error }
      // the player honours (0, 3600] seconds and drops anything else
      const wait = e instanceof MintRefused ? e.retryAfterS : undefined
      if (typeof wait === 'number' && wait > 0 && Number.isFinite(wait)) msg.retryAfterS = Math.min(wait, MAX_RETRY_AFTER_S)
      this.send(msg)
    }
  }
}
