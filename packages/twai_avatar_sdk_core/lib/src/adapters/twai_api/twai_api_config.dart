/// Value types for the twai-api (`/v1/*`) wire.
///
/// The gateway (`c:\Dev\twai-api`) is a pure REST + WS relay: it holds no
/// LLM, no per-turn state — it mints sessions, ships fMP4 over WS, and
/// forwards `POST /speak` text to muse. The customer supplies the brain.
///
/// See `apps/twai_api_demo/lib/main.dart` for a zero-SDK reference that
/// exercises the same wire; this file is the SDK-side value-type layer
/// underneath that same wire.
library;

import 'dart:convert';

/// The MSE-era (`transport: "mse-ws"`) `POST /v1/sessions` request body.
///
/// **Retired.** MSE-over-WebSocket was retired platform-wide; the gateway
/// answers an `mse-ws` mint with HTTP 410 `transport_retired`, and
/// `livekit` is the default transport. Use [TwaiApiLiveKitSessionRequest]
/// with `TwaiApiRestClient.createLiveKitSession`.
///
/// The body names `transport: "mse-ws"` explicitly so the gateway refuses
/// it up front (410, surfaced as `TwaiApiTransportRetiredException`)
/// instead of minting a LiveKit session this caller cannot play, which
/// would also hold one of the key's concurrency slots.
class TwaiApiSessionRequest {
  const TwaiApiSessionRequest({
    required this.avatarId,
    this.voiceId,
    this.mode = 'video',
  });

  final String avatarId;
  final String? voiceId;
  final String mode;

  Map<String, dynamic> toJson() => {
        'avatar_id': avatarId,
        'mode': mode,
        'transport': 'mse-ws',
        if (voiceId != null) 'voice_id': voiceId,
      };
}

/// The MSE-era `POST /v1/sessions` response — the "session mint".
/// Everything the SDK needed to open a WS and start streaming.
///
/// **Retired** with the `mse-ws` transport; the gateway no longer returns
/// this shape. See [TwaiApiLiveKitMint].
///
/// In prod split-plane, this exact shape is what a customer's mint-proxy
/// returns to the SDK (verbatim passthrough from the gateway's response).
class TwaiApiSessionMint {
  const TwaiApiSessionMint({
    required this.sessionId,
    required this.clientToken,
    required this.websocketUrl,
    this.transport,
  });

  /// Server-assigned session id — used on all subsequent control-plane
  /// calls (`/speak`, `/interrupt`, `DELETE`).
  final String sessionId;

  /// Short-TTL (default 3600s) HS256 JWT the SDK sends as `?token=` on
  /// the WS URL. Not needed for HTTP calls — those use the server key.
  final String clientToken;

  /// Fully-qualified WebSocket URL, `client_token` already appended as
  /// `?token=`. The SDK connects to this verbatim.
  final Uri websocketUrl;

  /// Opaque server hint (e.g. `'ws_v1'`) — logged for diagnostics.
  final String? transport;

  factory TwaiApiSessionMint.fromJson(Map<String, dynamic> json) {
    final wsUrlRaw = json['websocket_url'];
    if (wsUrlRaw is! String) {
      throw const FormatException('missing websocket_url');
    }
    return TwaiApiSessionMint(
      sessionId: json['session_id'] as String,
      clientToken: json['client_token'] as String,
      websocketUrl: Uri.parse(wsUrlRaw),
      transport: json['transport'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'session_id': sessionId,
        'client_token': clientToken,
        'websocket_url': websocketUrl.toString(),
        if (transport != null) 'transport': transport,
      };

  @override
  String toString() =>
      'TwaiApiSessionMint(sessionId=$sessionId, ws=$websocketUrl)';
}

/// Handy JSON body builder for `POST /v1/sessions/{sid}/speak`.
String speakBodyJson(String text, {String? voiceId}) => jsonEncode({
      'text': text,
      if (voiceId != null) 'voice_id': voiceId,
    });

// -------------------------------------------------------------------------
// LiveKit transport (Adapter 5) — POST /v1/sessions {transport: "livekit"}
// -------------------------------------------------------------------------

/// `POST /v1/sessions` body variant that requests the LiveKit transport.
///
/// Same endpoint as [TwaiApiSessionRequest], different `transport`
/// field. The response envelope differs — see [TwaiApiLiveKitMint].
///
/// `userId` is the brain-scoped opaque identifier; passing the same
/// value across sessions gives the brain memory continuity for that
/// end-user. Null = the gateway synthesises a per-session id (no
/// memory).
///
/// [verbatim] asks for verbatim speech ("bring your own brain"). When
/// granted, the mint's [TwaiApiLiveKitMint.chat] carries `say_topic` /
/// `say_status_topic` and each text stream sent on `lk.say` is spoken
/// exactly, without the avatar's brain. 2wai enables it per avatar and
/// tenant; otherwise the gateway answers 403 `verbatim_not_enabled`
/// (`TwaiApiVerbatimNotEnabledException`) or 503 `verbatim_unavailable`
/// (`TwaiApiServiceUnavailableException`). Null (the default) omits the
/// field, so the body is byte-identical to before.
///
/// [voiceId] is accepted for older integrations but ignored on LiveKit:
/// the avatar speaks in the voice set on it in 2wai Studio, and the mint
/// reports [TwaiApiLiveKitMint.voiceIdIgnored].
class TwaiApiLiveKitSessionRequest {
  const TwaiApiLiveKitSessionRequest({
    required this.avatarId,
    this.voiceId,
    this.userId,
    this.mode = 'video',
    this.verbatim,
  });

  final String avatarId;
  final String? voiceId;
  final String? userId;
  final String mode;
  final bool? verbatim;

  Map<String, dynamic> toJson() => {
        'avatar_id': avatarId,
        'mode': mode,
        'transport': 'livekit',
        if (voiceId != null) 'voice_id': voiceId,
        if (userId != null) 'user_id': userId,
        if (verbatim != null) 'verbatim': verbatim,
      };
}

/// The `chat.format` value on a LiveKit mint.
///
///   - [text]: send the user's words as they are on the send topic.
///   - [jsonV1]: the older `{"v":1,...}` JSON envelope. The gateway no
///     longer returns it, but profile rooms still accept the envelope.
///   - [unknown]: the gateway does not recognise the room; a client
///     should not guess. Also used for any value this SDK version does
///     not know ([TwaiApiChatContract.formatRaw] keeps the wire string).
enum TwaiApiChatFormat {
  text,
  jsonV1,
  unknown;

  static TwaiApiChatFormat parse(String? raw) {
    switch (raw) {
      case 'text':
        return TwaiApiChatFormat.text;
      case 'json-v1':
        return TwaiApiChatFormat.jsonV1;
      default:
        return TwaiApiChatFormat.unknown;
    }
  }
}

/// How the client talks to the agent in a LiveKit room: the mint's
/// `chat` object (`gateway/app/routers/sessions.py::chat_contract`).
///
/// The gateway never sees a turn. The client publishes it straight to
/// the agent on [sendTopic] and reads the agent's words on [replyTopic].
/// [sayTopic] / [sayStatusTopic] are present only on a verbatim room.
class TwaiApiChatContract {
  const TwaiApiChatContract({
    required this.sendTopic,
    required this.format,
    required this.formatRaw,
    required this.replyTopic,
    this.sayTopic,
    this.sayStatusTopic,
  });

  /// Contract to assume when a mint carried no `chat` object (older
  /// gateways, or a mint-proxy that strips it): `lk.chat` /
  /// `lk.transcription`, format unknown.
  static const fallback = TwaiApiChatContract(
    sendTopic: 'lk.chat',
    format: TwaiApiChatFormat.unknown,
    formatRaw: 'unknown',
    replyTopic: 'lk.transcription',
  );

  /// Topic to publish the user's turn on (today `lk.chat`).
  final String sendTopic;

  /// Parsed [formatRaw].
  final TwaiApiChatFormat format;

  /// The wire `format` string, verbatim (`text`, `unknown`, ...).
  final String formatRaw;

  /// Topic the agent's words arrive on (today `lk.transcription`).
  final String replyTopic;

  /// Verbatim rooms only: topic for lines the avatar speaks exactly
  /// (today `lk.say`).
  final String? sayTopic;

  /// Verbatim rooms only: topic the agent answers `accepted` /
  /// `refused` / `done` on (today `lk.say.status`).
  final String? sayStatusTopic;

  factory TwaiApiChatContract.fromJson(Map<String, dynamic> json) {
    final raw = json['format'];
    final formatRaw = raw is String ? raw : 'unknown';
    return TwaiApiChatContract(
      sendTopic: _nonEmptyOr(json['send_topic'], 'lk.chat'),
      format: TwaiApiChatFormat.parse(formatRaw),
      formatRaw: formatRaw,
      replyTopic: _nonEmptyOr(json['reply_topic'], 'lk.transcription'),
      sayTopic: _nonEmptyOrNull(json['say_topic']),
      sayStatusTopic: _nonEmptyOrNull(json['say_status_topic']),
    );
  }

  Map<String, dynamic> toJson() => {
        'send_topic': sendTopic,
        'format': formatRaw,
        'reply_topic': replyTopic,
        if (sayTopic != null) 'say_topic': sayTopic,
        if (sayStatusTopic != null) 'say_status_topic': sayStatusTopic,
      };

  @override
  String toString() => 'TwaiApiChatContract(send=$sendTopic, '
      'format=$formatRaw, reply=$replyTopic, say=$sayTopic)';
}

String _nonEmptyOr(Object? v, String fallback) =>
    v is String && v.isNotEmpty ? v : fallback;

String? _nonEmptyOrNull(Object? v) => v is String && v.isNotEmpty ? v : null;

/// `POST /v1/sessions` response for `transport: "livekit"`.
///
/// The SDK hands these fields to `livekit_client`:
///   `Room().connect(livekitUrl, participantToken)`
///
/// Note on `agent_identity`: despite the name, the gateway fills it with
/// the identity the participant token gives YOUR client (it reads
/// `viewer-...`); the agent is the other participant in the room
/// (`gateway/app/routers/sessions.py`).
///
/// [chat] says how to talk to the agent. It is null when the response
/// carried no `chat` object; assume [TwaiApiChatContract.fallback] then.
/// Missing optional fields never throw. Only a missing `livekit_url`,
/// `session_id`, `room_name` or `participant_token` does
/// ([FormatException]).
class TwaiApiLiveKitMint {
  const TwaiApiLiveKitMint({
    required this.sessionId,
    required this.livekitUrl,
    required this.roomName,
    required this.participantToken,
    this.agentIdentity,
    this.chat,
    this.verbatim = false,
    this.voiceIdIgnored = false,
    this.expiresAt,
  });

  final String sessionId;
  final Uri livekitUrl;
  final String roomName;
  final String participantToken;
  final String? agentIdentity;

  /// The room's chat contract (`chat`), or null when absent.
  final TwaiApiChatContract? chat;

  /// True when the gateway granted verbatim speech (`"verbatim": true` on
  /// the response). [chat] then carries the `lk.say` topics.
  final bool verbatim;

  /// True when the request carried a `voice_id`, which a LiveKit avatar
  /// ignores (it speaks in the voice set on it in 2wai Studio).
  final bool voiceIdIgnored;

  /// Session expiry when the gateway sets one (`expires_at`; null today).
  final DateTime? expiresAt;

  factory TwaiApiLiveKitMint.fromJson(Map<String, dynamic> json) {
    final urlRaw = json['livekit_url'];
    if (urlRaw is! String) {
      throw const FormatException('missing livekit_url');
    }
    String req(String key) {
      final v = json[key];
      if (v is! String) throw FormatException('missing $key');
      return v;
    }

    final chatRaw = json['chat'];
    final expRaw = json['expires_at'];
    final agent = json['agent_identity'];
    return TwaiApiLiveKitMint(
      sessionId: req('session_id'),
      livekitUrl: Uri.parse(urlRaw),
      roomName: req('room_name'),
      participantToken: req('participant_token'),
      agentIdentity: agent is String ? agent : null,
      chat: chatRaw is Map
          ? TwaiApiChatContract.fromJson(chatRaw.cast<String, dynamic>())
          : null,
      verbatim: json['verbatim'] == true,
      voiceIdIgnored: json['voice_id_ignored'] == true,
      expiresAt: expRaw is String ? DateTime.tryParse(expRaw) : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'session_id': sessionId,
        'transport': 'livekit',
        'livekit_url': livekitUrl.toString(),
        'room_name': roomName,
        'participant_token': participantToken,
        if (agentIdentity != null) 'agent_identity': agentIdentity,
        if (chat != null) 'chat': chat!.toJson(),
        if (verbatim) 'verbatim': true,
        if (voiceIdIgnored) 'voice_id_ignored': true,
        if (expiresAt != null) 'expires_at': expiresAt!.toIso8601String(),
      };

  @override
  String toString() =>
      'TwaiApiLiveKitMint(sessionId=$sessionId, room=$roomName)';
}

// ── Catalog hydrate ─────────────────────────────────────────────────────
//
// `GET /v1/avatars/{owner}/{name}` — resolve an avatar by (owner, name)
// to a playable record. See docs/catalog_hydrate_plan.md for the full
// design + the gateway contract.
//
// The gateway proxies gen-2wai's `GET /api/gen/avatar-page/{owner}/{name}`
// (slim developer-facing shape), strips social fields, enriches the
// greeting payload with id/kind/consumption_key from the richer
// internal catalog row, and (for private avatars owned by the
// authenticating sk_ tenant) also mints and returns a view token so
// the SDK can authenticate subsequent session mints.
//
// Owner slug convention: `"2wai"` for house avatars (per gen-2wai's
// `HOUSE_OWNER` constant); lowercase, URL-safe, hyphen-separated for
// user- and enterprise-owned avatars.

/// Response from `GET /v1/avatars/{owner}/{name}`. Wraps the hydrated
/// [TwaiApiAvatar] and (for private tenant-owned avatars) a
/// [ViewTokenCredentials] the consumer should use when minting the
/// session for this avatar.
class TwaiApiAvatarResult {
  const TwaiApiAvatarResult({required this.avatar, this.viewToken});

  final TwaiApiAvatar avatar;

  /// Non-null when the avatar is private (`avatar.listed == false`)
  /// and the authenticating `sk_` tenant owns it. Pass to the next
  /// session mint — e.g. by rebuilding the [TwaiApiRestClient] with
  /// this as the `credentials:` arg, or by threading it through to
  /// the engine's mint closure. Server-side TTL defaults to 300 s;
  /// consumers that keep the token should re-mint before expiry.
  ///
  /// Null when the avatar is public — no extra auth beyond the
  /// original `sk_` is needed.
  final Object? viewToken;

  factory TwaiApiAvatarResult.fromJson(Map<String, dynamic> json) =>
      TwaiApiAvatarResult(
        avatar: TwaiApiAvatar.fromJson(
            (json['avatar'] as Map).cast<String, dynamic>()),
        // Deliberately `Object?` + late typing: `ViewTokenCredentials`
        // lives in credentials.dart (same package) but importing it
        // here would create a wide import surface for the common case
        // (public avatar, no view token). The sdk-layer caller that
        // actually consumes the token performs the cast — see
        // `TwaiApiRestClient.getAvatar` wrapper for the typed shape.
        viewToken: json['view_token'],
      );
}

/// Hydrated avatar record. Shape is explicitly minimal — the gateway
/// strips gen-2wai's internal viewer fields (`delivery`, `chatEncoding`,
/// `lipsync_engine`, `brain_model`, `brain_avatar`, `media` manifest,
/// `actions`, `gestures`, `outfits[]` variants, `tagline`) and social
/// / UGC fields (`description`, `topics`, `likeCount`, `likedByMe`,
/// `shareUrl`, `publicName`, `house`, `ownerDisplay`).
///
/// Everything the SDK needs for playback is here:
///   - [avatarId] is the ONLY mint input (server resolves profile +
///     default voice from it).
///   - [idleUrl] / [posterUrl] are signed URLs (12 h TTL from gen-2wai's
///     SAS tokens). Nullable because gen-2wai's `AvatarPage` carries
///     them nullable.
///   - [greeting] is non-null when the server has an active greeting
///     configured. Pass to `TwaiGreeting.fromCatalog(greeting)` for
///     one-line Phase-2 integration.
class TwaiApiAvatar {
  const TwaiApiAvatar({
    required this.owner,
    required this.name,
    required this.displayName,
    required this.avatarId,
    required this.listed,
    this.idleUrl,
    this.posterUrl,
    this.greeting,
  });

  /// Owner slug — `"2wai"` for house avatars, lowercase handle for
  /// user- and enterprise-owned avatars.
  final String owner;

  /// URL-safe avatar handle under [owner] — e.g. `"brian-alman"`,
  /// `"krystal-casual"`.
  final String name;

  /// Human-facing display name — e.g. `"Dr. Brian Alman"`, `"Krystal"`.
  /// The gateway may send `display_name: null`; the SDK then falls back
  /// to [name], so this is never null.
  final String displayName;

  /// The `avt_*` record id. Pass to
  /// [TwaiApiLiveKitSessionRequest.avatarId] on the next mint.
  final String avatarId;

  /// True when the avatar is on gen-2wai's public catalog. False for
  /// unlisted / private avatars — in that case the containing
  /// [TwaiApiAvatarResult.viewToken] is non-null.
  final bool listed;

  /// Signed MP4 URL for the looping idle video. Nullable per gen-2wai.
  final Uri? idleUrl;

  /// Signed JPG URL for the idle's first frame. Nullable per gen-2wai.
  final Uri? posterUrl;

  /// Active greeting, or null when the avatar has none configured.
  ///
  /// Also null when the gateway sent a greeting whose `video_url` is null
  /// or unparseable (gateway #13 made catalog media URLs nullable). A
  /// greeting with no video cannot play, so it is treated as absent
  /// rather than failing the whole avatar parse.
  final TwaiApiGreetingPayload? greeting;

  factory TwaiApiAvatar.fromJson(Map<String, dynamic> json) {
    final name = json['name'] as String;
    final dn = json['display_name'];
    final g = json['greeting'];
    return TwaiApiAvatar(
      owner: json['owner'] as String,
      name: name,
      displayName: dn is String && dn.isNotEmpty ? dn : name,
      avatarId: json['avatar_id'] as String,
      listed: json['listed'] == true,
      idleUrl: _parseUriOrNull(json['idle_url']),
      posterUrl: _parseUriOrNull(json['poster_url']),
      greeting: g is Map
          ? TwaiApiGreetingPayload.tryFromJson(g.cast<String, dynamic>())
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'owner': owner,
        'name': name,
        'display_name': displayName,
        'avatar_id': avatarId,
        'listed': listed,
        if (idleUrl != null) 'idle_url': idleUrl.toString(),
        if (posterUrl != null) 'poster_url': posterUrl.toString(),
        if (greeting != null) 'greeting': greeting!.toJson(),
      };

  @override
  String toString() =>
      'TwaiApiAvatar(owner=$owner, name=$name, avatarId=$avatarId, listed=$listed)';
}

/// Hydrated greeting payload — matches the shape that
/// `TwaiGreeting.fromCatalog(payload)` in the Flutter SDK consumes
/// one-line.
///
/// Wire kind is `"intro"` or `"return"` (gen-2wai convention). The
/// Flutter adapter maps `"return"` to `GreetingKind.returning`
/// (because `return` is a reserved Dart keyword).
class TwaiApiGreetingPayload {
  const TwaiApiGreetingPayload({
    required this.id,
    required this.videoUrl,
    required this.text,
    required this.kind,
    this.consumptionKey,
  });

  /// Gateway-synthesised id (either `grt_*` for intro, `rg_*` for
  /// returning). Opaque to the SDK; useful for host-side analytics
  /// correlation.
  final String id;

  /// Signed MP4 URL for the pre-rendered greeting video.
  final Uri videoUrl;

  /// The script the greeting speaks — displayable as a caption /
  /// transcript.
  final String text;

  /// Wire kind: `"intro"` (first-visit) or `"return"` (return visit).
  /// String rather than an enum so the core adapter stays enum-free;
  /// the Flutter SDK converts to [GreetingKind] in
  /// `TwaiGreeting.fromCatalog`.
  final String kind;

  /// gen-2wai's `rg-{id}-{epoch}` hand-off key — present only when
  /// [kind] is `"return"`. Pass back to the server's `POST
  /// /v1/greetings/played` route when the greeting plays audibly, so
  /// the server marks it consumed and does not serve it again.
  final String? consumptionKey;

  /// Parse a greeting. Throws [FormatException] when `video_url` (or
  /// `id`) is missing, null or unparseable: a greeting without a video
  /// cannot play. [TwaiApiAvatar.fromJson] uses [tryFromJson] and treats
  /// such a greeting as absent. A null `text` becomes `""` and a null
  /// `kind` becomes `"intro"`.
  factory TwaiApiGreetingPayload.fromJson(Map<String, dynamic> json) {
    final videoUrl = _parseUriOrNull(json['video_url']);
    if (videoUrl == null) {
      throw const FormatException('greeting has no video_url');
    }
    final id = json['id'];
    if (id is! String) throw const FormatException('greeting has no id');
    final text = json['text'];
    final kind = json['kind'];
    final ck = json['consumption_key'];
    return TwaiApiGreetingPayload(
      id: id,
      videoUrl: videoUrl,
      text: text is String ? text : '',
      kind: kind is String && kind.isNotEmpty ? kind : 'intro',
      consumptionKey: ck is String ? ck : null,
    );
  }

  /// Like [TwaiApiGreetingPayload.fromJson], but returns null instead of
  /// throwing when the greeting cannot play (no `video_url`, no `id`).
  static TwaiApiGreetingPayload? tryFromJson(Map<String, dynamic> json) {
    try {
      return TwaiApiGreetingPayload.fromJson(json);
    } on FormatException {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'video_url': videoUrl.toString(),
        'text': text,
        'kind': kind,
        if (consumptionKey != null) 'consumption_key': consumptionKey,
      };
}

Uri? _parseUriOrNull(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  try {
    return Uri.parse(raw);
  } on FormatException {
    return null;
  }
}
