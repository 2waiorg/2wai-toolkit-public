/**
 * @2wai/web-component-t0/t0: the transitional JS T0 (LiveKit)
 * <twai-avatar-t0> custom element, which draws the video itself.
 *
 * A separate entry from the package root on purpose: it imports @twai/core,
 * @twai/mic and livekit-client (optional peer dependencies from twai-web-sdk,
 * which is not public), and the root entry (<twai-player>) must build and load
 * without them. Build it with `npm run build:t0`; see the README.
 *
 * No side effect on import. Consumers call `defineTwaiAvatarT0(tag?)` to
 * register the element; the tag defaults to `<twai-avatar-t0>`.
 *
 * When Mason's upstream `@twai/web-component` ships its T0 shape (twai-web-sdk
 * PR #3 → sub-project 3), this entry is deprecated and consumers migrate.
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
