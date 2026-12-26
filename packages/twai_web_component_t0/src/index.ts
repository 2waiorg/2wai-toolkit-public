/**
 * @2wai/web-component-t0 — the toolkit's transitional JS T0 (LiveKit)
 * <twai-avatar-t0> custom element.
 *
 * No side effect on import. Consumers call `defineTwaiAvatarT0(tag?)` to
 * register the element — tag defaults to `<twai-avatar-t0>`.
 *
 * When Mason's upstream `@twai/web-component` ships its T0 shape (twai-web-sdk
 * PR #3 → sub-project 3), this package is deprecated and consumers migrate.
 * Wire, event names, and callable surface are byte-parallel to that PR so a
 * migration is a rename, not a rewrite.
 */
export {
  TwaiAvatarT0Element,
  defineTwaiAvatarT0,
} from './twaiAvatar.js'
export {
  LiveKitAvatarView,
} from './livekitView.js'
export type {
  LiveKitAvatarViewOptions,
  LiveKitAvatarViewCallbacks,
  MintClosure,
} from './livekitView.js'

// The hosted 2wai player (recommended): <twai-player>, the same player 2wai.ai
// uses, in an iframe. Register with defineTwaiPlayer(tag?).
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
