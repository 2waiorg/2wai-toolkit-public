/**
 * The player's limits and checks for what a host sends, copied from the
 * player's contract (avatar-player `src/partner/protocol.ts`, v165). The
 * player drops a message that fails these and answers `TWAI_ERROR`; checking
 * them here catches a bad list or card on the page, before it leaves, and
 * reports it even before the player loads.
 *
 * A port of the Flutter toolkit's limits.dart
 * (twai_avatar_sdk_player_view/lib/src/limits.dart). Keep the two, and
 * protocol.ts, in step. Where docs/partner-protocol.md and protocol.ts
 * differ, protocol.ts wins.
 */
import type { HostTool, PlayerCard, PlayerLook } from './playerView.js'

/** `TWAI_ERROR` reasons the player sends (protocol.ts `PartnerErrorReason`).
 *  `mint_failed` is declared by the protocol but player v165 never sends it. */
export const ERROR_REASONS = {
  invalidMessage: 'invalid_message',
  contextTruncated: 'context_truncated',
  connectFailed: 'connect_failed',
  mintFailed: 'mint_failed',
} as const

/** `TWAI_ENDED` causes: the session's own (@twai/core's `ended` event),
 *  or `ended` when it gave none. */
export const END_CAUSES = {
  agentEnded: 'agent-ended',
  transportEnded: 'transport-ended',
  ended: 'ended',
} as const

/** Why `endSession` was called. `pagehide`: only a request that outlives the
 *  page arrives (`fetch` with `keepalive: true`, or `navigator.sendBeacon`). */
export const END_REASONS = {
  remint: 'remint',
  pagehide: 'pagehide',
  destroy: 'destroy',
  app: 'app',
  /** `close()`: the page unloaded the player but kept the view. */
  close: 'close',
} as const

export const MAX_CONTEXT_CHARS = 3600
export const MAX_OPENER_CHARS = 500
export const MAX_SEND_CHARS = 1000
export const MAX_SESSION_KEY_CHARS = 200
export const MAX_NAME_CHARS = 80
/** The longest wait the player honours in a refused mint's `retryAfterS`. */
export const MAX_RETRY_AFTER_S = 3600

export const TOOL_LIMITS = { tools: 8, params: 4, enumValues: 40, description: 300, paramDescription: 200 } as const
export const CARD_LIMITS = {
  id: 80, eyebrow: 24, title: 120, price: 24, compareAt: 24, note: 32,
  detail: 140, details: 5, fine: 120, actionLabel: 24,
} as const

const LOOK_ID_RE = /^[A-Za-z0-9_-]{2,128}$/
const ACTION_ID_RE = /^[A-Za-z0-9_-]{1,40}$/
const HOST_TOOL_NAME_RE = /^host_[a-z][a-z0-9_]{1,34}$/
const TOOL_PARAM_RE = /^[a-z][a-z0-9_]{0,31}$/
const ENUM_VALUE_RE = /^[A-Za-z0-9 ._:/-]{1,64}$/

/** Cut to at most `max` UTF-16 units without splitting a surrogate pair. */
export function safeSlice(s: string, max: number): string {
  if (s.length <= max) return s
  let end = max
  const c = s.charCodeAt(end - 1)
  if (c >= 0xd800 && c <= 0xdbff) end -= 1
  return s.slice(0, end)
}

/** https only, except plain http on this machine for development. */
export function isAllowedMediaUrl(x: unknown): x is string {
  if (typeof x !== 'string' || x.length > 2048) return false
  try {
    const u = new URL(x)
    if (u.protocol === 'https:') return true
    return u.protocol === 'http:' && (u.hostname === 'localhost' || u.hostname === '127.0.0.1')
  } catch {
    return false
  }
}

/** Why the player would refuse this avatar handoff, or null. */
export function lookProblem(look: PlayerLook, sessionKey: string): string | null {
  if (!LOOK_ID_RE.test(look.id)) return 'look id must match [A-Za-z0-9_-]{2,128}'
  if (!look.name || look.name.length > MAX_NAME_CHARS) return `look name must be 1 to ${MAX_NAME_CHARS} characters`
  if (!isAllowedMediaUrl(look.idleUrl)) return 'idleUrl must be https'
  if (look.posterUrl && !isAllowedMediaUrl(look.posterUrl)) return 'posterUrl must be https'
  if (!sessionKey || sessionKey.length > MAX_SESSION_KEY_CHARS) return `sessionKey must be 1 to ${MAX_SESSION_KEY_CHARS} characters`
  return null
}

/** Why the player would refuse this card as `cardJson` sends it, or null.
 *  Over-long text is already cut; what is left is what cutting cannot fix. */
export function cardProblem(card: PlayerCard): string | null {
  if (!card.id) return 'card id is empty'
  if (!card.title?.trim()) return 'card title is empty'
  if (card.action) {
    if (!ACTION_ID_RE.test(card.action.id)) return 'action id must match [A-Za-z0-9_-]{1,40}'
    if (!card.action.label?.trim()) return 'action label is empty'
  }
  return null
}

/** Why the player would refuse this tool list, or null. One bad tool refuses
 *  the whole list, as in the player. */
export function toolsProblem(tools: readonly HostTool[]): string | null {
  if (tools.length > TOOL_LIMITS.tools) return `at most ${TOOL_LIMITS.tools} tools`
  const names = new Set<string>()
  for (const t of tools) {
    if (typeof t.name !== 'string' || !HOST_TOOL_NAME_RE.test(t.name)) return `${t.name}: a tool name must match host_[a-z][a-z0-9_]{1,34}`
    if (names.has(t.name)) return `${t.name}: declared twice`
    names.add(t.name)
    if (typeof t.description !== 'string' || !t.description.trim() || t.description.length > TOOL_LIMITS.description) {
      return `${t.name}: description must be 1 to ${TOOL_LIMITS.description} characters`
    }
    const params = t.parameters ?? []
    if (!Array.isArray(params) || params.length > TOOL_LIMITS.params) return `${t.name}: at most ${TOOL_LIMITS.params} parameters`
    const seen = new Set<string>()
    for (const p of params) {
      const where = `${t.name}.${p.name}`
      if (typeof p.name !== 'string' || !TOOL_PARAM_RE.test(p.name)) return `${where}: a parameter name must match [a-z][a-z0-9_]{0,31}`
      if (seen.has(p.name)) return `${where}: declared twice`
      seen.add(p.name)
      const type = p.type ?? 'string'
      if (type !== 'string' && type !== 'integer') return `${where}: type must be string or integer`
      if (p.description !== undefined && (typeof p.description !== 'string' || p.description.length > TOOL_LIMITS.paramDescription)) {
        return `${where}: description over ${TOOL_LIMITS.paramDescription} characters`
      }
      if (p.required !== undefined && typeof p.required !== 'boolean') return `${where}: required must be true or false`
      if (p.enum !== undefined) {
        if (type !== 'string') return `${where}: enum is for string parameters`
        if (!Array.isArray(p.enum) || p.enum.length < 1 || p.enum.length > TOOL_LIMITS.enumValues) {
          return `${where}: enum must have 1 to ${TOOL_LIMITS.enumValues} values`
        }
        for (const v of p.enum) {
          if (typeof v !== 'string' || !ENUM_VALUE_RE.test(v)) return `${where}: enum value "${v}" must match [A-Za-z0-9 ._:/-]{1,64}`
        }
      }
      for (const k of ['minimum', 'maximum'] as const) {
        if (p[k] === undefined) continue
        if (type !== 'integer' || !Number.isInteger(p[k])) return `${where}: ${k} must be an integer, on an integer parameter`
      }
    }
  }
  return null
}

/** Seconds from an HTTP `Retry-After` header: delta-seconds or an HTTP date,
 *  measured from `now`. Null when absent, unreadable or not in the future. */
export function parseRetryAfter(header: string | null | undefined, now: number = Date.now()): number | null {
  const h = header?.trim()
  if (!h) return null
  if (/^\d+(\.\d+)?$/.test(h)) {
    const n = Number(h)
    return n > 0 ? n : null
  }
  const at = Date.parse(h)
  if (Number.isNaN(at)) return null
  const s = (at - now) / 1000
  return s > 0 ? s : null
}
