/**
 * @2wai/web-component-t0, main entry: <twai-player>, the hosted 2wai player.
 *
 * Self-contained: this entry and everything it imports have no npm
 * dependencies, so a clone of the public repo builds and loads it with no
 * other checkout. Register the tag with `defineTwaiPlayer(tag?)`; importing
 * has no side effect.
 *
 * <twai-avatar-t0> (the element that draws the LiveKit video itself) is NOT
 * exported here. It needs @twai/core and @twai/mic from twai-web-sdk and lives
 * in the separate `@2wai/web-component-t0/t0` entry (src/t0.ts).
 */

// The hosted 2wai player: <twai-player>, the same player 2wai.ai uses, in an
// iframe.
export { TwaiPlayerElement, defineTwaiPlayer, mintFromUrl, endFromUrl } from './twaiPlayer.js'
export { PlayerView, MintRefused, DEFAULT_PLAYER_URL, cardJson } from './playerView.js'
export {
  ERROR_REASONS,
  END_CAUSES,
  END_REASONS,
  TOOL_LIMITS,
  CARD_LIMITS,
  MAX_CONTEXT_CHARS,
  MAX_OPENER_CHARS,
  MAX_SEND_CHARS,
  MAX_SESSION_KEY_CHARS,
  MAX_RETRY_AFTER_S,
  toolsProblem,
  cardProblem,
  lookProblem,
  parseRetryAfter,
  safeSlice,
} from './partnerLimits.js'
export { soundAllowedWithoutTap, whenSoundAllowed } from './sound.js'
export type {
  PlayerViewOptions,
  PlayerLook,
  PlayerSession,
  PlayerTheme,
  PlayerCard,
  HostTool,
  HostToolParam,
  PlayerMint,
  PlayerEvent,
} from './playerView.js'
