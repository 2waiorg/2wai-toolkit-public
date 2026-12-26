/// Internal construction seam for the `lk.chat` envelope.
///
/// Kept separate from [LiveKitEngine] so the cross-SDK conformance vectors can
/// exercise the exact production builder without constructing a LiveKit room.
/// This file is intentionally not exported from the Transport 0 barrel.
library;

import 'dart:convert';

import 'package:twai_avatar_sdk_core/twai_avatar_sdk_core.dart'
    show TwaiApiChatContract, TwaiApiChatFormat;
import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// The send topic when a room carries no chat contract.
const String liveKitDefaultChatTopic = 'lk.chat';

/// The caps on `host_tools`: at most this many tools, and at most
/// [liveKitMaxHostToolsJson] characters of JSON. `@twai/core` 0.3.2
/// `MAX_HOST_TOOLS` / `MAX_HOST_TOOLS_JSON` (callProtocol.js, "the host's
/// caps", livealman-host #116); the player's own list cap is the same 8
/// (avatar-player `TOOL_LIMITS.tools`, src/partner/protocol.ts).
const int liveKitMaxHostTools = 8;
const int liveKitMaxHostToolsJson = 8000;

Map<String, Object?> buildLiveKitChatEnvelope(
  String text, {
  Map<String, Object?>? extra,
}) {
  return <String, Object?>{
    if (extra != null) ...extra,
    'v': 1,
    'request_id': _uuid.v4(),
    'text': text,
  };
}

/// How one turn goes out on the wire.
enum LiveKitChatEncoding {
  /// The user's words as they are.
  text,

  /// `{...extra, "v": 1, "request_id", "text"}` as JSON.
  envelope,
}

/// One turn, ready to publish: what to send and on which topic.
class LiveKitChatPublish {
  const LiveKitChatPublish({
    required this.topic,
    required this.payload,
    required this.encoding,
  });

  final String topic;
  final String payload;
  final LiveKitChatEncoding encoding;
}

/// The `TwaiApiChatContract` send rule (alignment plan §4 item 1):
///
///   - plain text only when the turn carries no extra fields AND the room
///     says `format: text`;
///   - the v1 envelope whenever `avatar_state_block`, `host_tools` or any
///     other field rides along (what avatar-player does: its
///     `stateBlockExtra()` only ever sends extras in an envelope);
///   - the envelope on `json-v1`, on `format: unknown` (including any
///     format this SDK version does not know), and when the room has no
///     contract at all. That last case is every host-built mint, and the
///     envelope is what Transport 0 sent before the contract existed.
LiveKitChatEncoding liveKitChatEncodingFor(
  TwaiApiChatContract? chat, {
  required bool hasExtra,
}) {
  if (!hasExtra && chat?.format == TwaiApiChatFormat.text) {
    return LiveKitChatEncoding.text;
  }
  return LiveKitChatEncoding.envelope;
}

/// Build one `lk.chat` turn.
///
/// [avatarStateBlock] and [hostTools] are the two fields the player sends
/// per turn (avatar-player `stateBlockExtra()`, src/main.ts). They are
/// laid over [extra] under their wire names; an empty or null value is
/// omitted, as the player omits it, so it cannot flip a text room to the
/// envelope. The engine's own `v`, `request_id` and `text` always win over
/// anything in [extra] (see [buildLiveKitChatEnvelope]).
///
/// Throws [ArgumentError] for a [hostTools] list over the host's caps,
/// rather than sending something the host will refuse mid-turn.
LiveKitChatPublish buildLiveKitChatPublish(
  String text, {
  TwaiApiChatContract? chat,
  Map<String, Object?>? extra,
  String? avatarStateBlock,
  List<Map<String, Object?>>? hostTools,
}) {
  final fields = <String, Object?>{
    if (extra != null) ...extra,
  };
  if (avatarStateBlock != null && avatarStateBlock.isNotEmpty) {
    fields['avatar_state_block'] = avatarStateBlock;
  }
  if (hostTools != null) {
    validateLiveKitHostTools(hostTools);
    if (hostTools.isNotEmpty) fields['host_tools'] = hostTools;
  }
  final topic = chat?.sendTopic ?? liveKitDefaultChatTopic;
  final encoding = liveKitChatEncodingFor(chat, hasExtra: fields.isNotEmpty);
  return LiveKitChatPublish(
    topic: topic,
    encoding: encoding,
    payload: encoding == LiveKitChatEncoding.text
        ? text
        : jsonEncode(buildLiveKitChatEnvelope(text, extra: fields)),
  );
}

/// Throws [ArgumentError] when [hostTools] is over [liveKitMaxHostTools]
/// entries or [liveKitMaxHostToolsJson] characters of JSON. The same two
/// checks `buildCallRpcPayload` makes in `@twai/core` 0.3.2; the host
/// shape-checks each tool again.
void validateLiveKitHostTools(List<Map<String, Object?>> hostTools) {
  if (hostTools.length > liveKitMaxHostTools) {
    throw ArgumentError.value(
      hostTools.length,
      'hostTools',
      'host_tools must be a list of at most $liveKitMaxHostTools',
    );
  }
  final json = jsonEncode(hostTools);
  if (json.length > liveKitMaxHostToolsJson) {
    throw ArgumentError.value(
      json.length,
      'hostTools',
      'host_tools is over $liveKitMaxHostToolsJson chars',
    );
  }
}
