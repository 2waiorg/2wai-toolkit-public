/// The engine contract surface — spec §6, Dart port of
/// `packages/core/src/engineTypes.ts` on twai-web-sdk
/// `feat/livekit-engine`.
///
/// Pure types plus the mint + send error hierarchy: no transport, no
/// widget code, no runtime behaviour beyond the [Error] subclasses. The
/// engine, its hosts, and the conformance vectors all name these
/// shapes, so changing one is a contract change rather than a refactor.
///
/// Provenance: event payloads are the callback set PP's lean
/// `livekit_transport.ts` already hands its controller;
/// [MintRateLimited] is that file's `LiveKitTokenRateLimitError`
/// promoted into the shared taxonomy. `transcript` is additive — no PP
/// callback counterpart.
library;

// Reuse the reducer's terminal-kind enum from the existing (soon to be
// orphaned) LiveKit code — same protocol, same values, same 26
// conformance scenarios that guard it.
import 'package:twai_avatar_sdk_core/twai_avatar_sdk_core.dart'
    show TwaiApiChatContract, TwaiApiLiveKitMint;

import '../reply_stream.dart' show ReplyTerminalKind;
export '../reply_stream.dart' show ReplyTerminalKind;

/// Result of a successful mint call — either the room to join, or an
/// explicit "chat is off here" verdict.
sealed class MintResult {
  const MintResult();
}

class MintResultEnabled extends MintResult {
  final String url;
  final String token;
  final String room;

  /// How to talk to the agent in this room: the gateway mint's `chat`
  /// object ([TwaiApiLiveKitMint.chat]). Decides whether
  /// [LiveKitEngine.send] publishes plain text or the v1 envelope, and on
  /// which topic. Null (a host token endpoint with no contract, or an
  /// older gateway) behaves as `format: unknown`: the envelope on
  /// `lk.chat`, which is what every Transport 0 room took before the
  /// contract existed.
  final TwaiApiChatContract? chat;

  const MintResultEnabled({
    required this.url,
    required this.token,
    required this.room,
    this.chat,
  });

  /// The room a `POST /v1/sessions` LiveKit mint names, chat contract
  /// included.
  factory MintResultEnabled.fromTwaiApiMint(TwaiApiLiveKitMint mint) =>
      MintResultEnabled(
        url: mint.livekitUrl.toString(),
        token: mint.participantToken,
        room: mint.roomName,
        chat: mint.chat,
      );
}

class MintResultDisabled extends MintResult {
  const MintResultDisabled();
}

/// The engine's observable state.
///
/// - `idle`: pre-connect, or after a failed / disabled mint.
/// - `minting`: host's mint closure in flight.
/// - `joining`: from `warming` event fire until the agent is seen.
/// - `warming`: agent here, renderer has not painted yet.
/// - `ready`: video up, and the agent reported a started
///   `lk.agent.state` (or, for an agent that never reports one, the
///   settle window elapsed) with the room still live.
/// - `ended`: teardown has begun; the session is not reusable.
enum EngineState { idle, minting, joining, warming, ready, ended }

// ─── Event payloads ────────────────────────────────────────────

class WarmingEvent {
  final String room;
  const WarmingEvent({required this.room});
}

class ReadyEvent {
  final String room;
  const ReadyEvent({required this.room});
}

class SpeakingActiveEvent {
  final bool active;
  const SpeakingActiveEvent({required this.active});
}

class ReplyStartEvent {
  final String replyId;
  const ReplyStartEvent({required this.replyId});
}

class ReplyTextEvent {
  final String replyId;
  final String text;
  const ReplyTextEvent({required this.replyId, required this.text});
}

class ReplyCompleteEvent {
  final String replyId;
  final String text;
  final ReplyTerminalKind kind;
  const ReplyCompleteEvent({
    required this.replyId,
    required this.text,
    required this.kind,
  });
}

class ControlEvent {
  final Map<String, Object?> event;
  const ControlEvent({required this.event});
}

/// The AGENT's reply arriving on the `lk.transcription` fallback path, and
/// nothing else (`transcript` in `@twai/core` 0.3.2). The user's own speech
/// is [UserTranscriptEvent]; a reply delivered over `2wai.reply` emits
/// reply events and no [TranscriptEvent].
class TranscriptEvent {
  final String participant;
  final String text;
  final bool finalChunk;
  const TranscriptEvent({
    required this.participant,
    required this.text,
    required this.finalChunk,
  });
}

/// The agent's `lk.agent.state` changed (`agent:state` in `@twai/core`
/// 0.3.2). Emitted on change only. Values are livekit-agents' own:
/// `initializing`, `listening`, `thinking`, `speaking`, and whatever a
/// newer agent adds.
class AgentStateEvent {
  final String state;
  const AgentStateEvent({required this.state});
}

/// The USER's own speech, transcribed by the agent (`user:transcript` in
/// `@twai/core` 0.3.2).
///
/// livekit-agents publishes user transcripts on `lk.transcription` as
/// non-delta streams: each stream carries the segment's full text so far,
/// so this fires once per stream, at its end, with the whole text. The
/// last stream of a segment has [isFinal] true. A host renders one caption
/// per [segmentId] and replaces its text on every event.
///
/// Never mixed into [TranscriptEvent], which stays the agent's words on the
/// fallback reply path only.
class UserTranscriptEvent {
  /// `lk.segment_id`, or the stream id when the agent sent none.
  final String segmentId;
  final String text;

  /// `lk.transcription_final` == "true".
  final bool isFinal;

  const UserTranscriptEvent({
    required this.segmentId,
    required this.text,
    required this.isFinal,
  });
}

enum EndedCause { agentEnded, transportEnded }

class EndedEvent {
  final EndedCause cause;
  const EndedEvent({required this.cause});
}

enum NoticeKind { sessionsBusy, rendererTimeout }

class NoticeEvent {
  final NoticeKind kind;
  const NoticeEvent({required this.kind});
}

// ─── Error hierarchy ───────────────────────────────────────────

/// Narrowing discriminant for the mint errors. Prefer this over
/// `is`/`runtimeType`, which are ambiguous across duplicate copies of
/// the package.
enum MintErrorKind { mintRateLimited, mintUnavailable }

/// 429 from mint. **Terminal**: hosts show the wait and MUST NOT
/// auto-retry (the server-side silent-session guard depends on this —
/// spec §6.2).
class MintRateLimited implements Exception {
  final MintErrorKind kind = MintErrorKind.mintRateLimited;
  final int retryAfterSeconds;

  MintRateLimited(int retryAfterSecondsInput)
      // Retry-After arrives off a header, so absent / garbage is the
      // normal case. Clamp here rather than at each call site so a
      // host can render this directly and never show "retry after
      // NaNs"; a zero or negative wait can never be read as "retry
      // immediately".
      : retryAfterSeconds = (retryAfterSecondsInput > 0 &&
                retryAfterSecondsInput.isFinite)
            ? retryAfterSecondsInput
            : 60;

  @override
  String toString() =>
      'MintRateLimited: mint rate limited; retry after ${retryAfterSeconds}s';
}

/// `send()` on a session whose renderer has not painted yet.
///
/// Typed for the same reason the mint errors are: hosts branch on kind
/// to tell "too early, the room is still warming" apart from "the send
/// failed" without matching on an English message.
///
/// **Not a mint error**: no `retryAfterSeconds`, no `detail` — the
/// remedy is neither a wait nor an explanation, it is the `ready`
/// event, which is already on its way.
class SessionNotReady implements Exception {
  final String message;
  const SessionNotReady([this.message = 'LiveKit session is not ready']);

  @override
  String toString() => 'SessionNotReady: $message';
}

/// 503 / network / malformed mint payload.
class MintUnavailable implements Exception {
  final MintErrorKind kind = MintErrorKind.mintUnavailable;
  /// The reason, unprefixed — the [toString] is this wrapped for display.
  final String detail;
  final Object? cause;

  MintUnavailable(this.detail, {this.cause});

  @override
  String toString() => 'MintUnavailable: mint unavailable: $detail';
}
