/// REST + WebSocket clients for the twai-api (`/v1/*`) wire.
///
/// - [TwaiApiRestClient] wraps the control-plane calls. Current:
///   `POST /v1/sessions` (LiveKit, [TwaiApiRestClient.createLiveKitSession]),
///   `DELETE /v1/sessions/{sid}`, `GET /v1/avatars/{owner}/{name}`.
///   Deprecated (retired `mse-ws` transport; 409 `not_available_on_livekit`
///   on LiveKit sessions): `createSession`, `/speak`, `/interrupt`.
/// - [TwaiApiWsClient] (deprecated) wraps the retired `/v1/stream`
///   WebSocket.
///
/// Non-2xx responses are parsed from the gateway's
/// `{"error": {"type", "code", "message", "request_id"}}` envelope into
/// typed exceptions (see `twaiApiExceptionFor` in `twai_api_errors.dart`).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../credentials.dart';
import '../mse_stream/mse_stream_client.dart' show WebSocketChannelFactory;
import '../mse_stream/mse_stream_config.dart' show SpeakingEvent;
import 'twai_api_config.dart';
import 'twai_api_errors.dart';

/// REST client for the twai-api control plane. In dev mode this sits in
/// the SDK process holding an sk_ key; in prod split-plane a customer's
/// server holds the sk_ and the browser SDK talks to a mint-proxy that
/// mirrors this shape.
class TwaiApiRestClient {
  TwaiApiRestClient({
    required Uri baseUrl,
    required TwaiCredentials credentials,
    http.Client? httpClient,
  })  : baseUrl = _normalizeBase(baseUrl),
        _credentials = credentials,
        _http = httpClient ?? http.Client(),
        _ownsClient = httpClient == null;

  /// Base URL for `/v1/*` — e.g.
  /// `https://twai-api.<...>.azurecontainerapps.io` (direct-to-gateway),
  /// `http://127.0.0.1:8787` (local CORS proxy for dev), or
  /// `https://myapp.com/twai` (customer mint-proxy at a URL prefix, prod
  /// split-plane). Trailing slash is added automatically so a `/twai`
  /// prefix is preserved when joining paths.
  final Uri baseUrl;

  /// Ensure the path ends with `/` so `baseUrl.resolve('v1/sessions')`
  /// preserves any URL prefix (`/twai/v1/sessions` rather than replacing
  /// `twai` with `v1/sessions`). Called once in the constructor.
  static Uri _normalizeBase(Uri u) {
    if (u.path.endsWith('/')) return u;
    return u.replace(path: '${u.path.isEmpty ? "" : u.path}/');
  }

  final TwaiCredentials _credentials;
  final http.Client _http;
  final bool _ownsClient;

  /// The credentials used to sign every REST call. `sk_` lives here in
  /// dev mode; in prod split-plane the customer's server holds the sk_
  /// and this SDK-side client either uses anonymous credentials + a
  /// per-request cookie, or a customer-defined mint-proxy Bearer.
  TwaiCredentials get credentials => _credentials;

  /// POST /v1/sessions with `transport: "mse-ws"` — the retired MSE-era
  /// mint, which returned `{session_id, client_token, websocket_url}`.
  ///
  /// The gateway now answers an `mse-ws` mint with HTTP 410
  /// `transport_retired`, which this method surfaces as
  /// [TwaiApiTransportRetiredException]. If a LiveKit body comes back
  /// instead (e.g. a mint-proxy dropped the `transport` field and the
  /// gateway defaulted to `livekit`), the method best-effort `DELETE`s
  /// that session so it does not hold a concurrency slot, then throws
  /// the same exception with [TwaiApiTransportRetiredException.liveKitSessionId]
  /// set. A legacy `websocket_url` body (old gateway, test double) still
  /// parses.
  @Deprecated('mse-ws is retired: the gateway answers 410 transport_retired. '
      'Use createLiveKitSession.')
  Future<TwaiApiSessionMint> createSession(TwaiApiSessionRequest req) async {
    final resp = await _post(
      baseUrl.resolve('v1/sessions'),
      body: jsonEncode(req.toJson()),
    );
    // Gateway returns 201 on create (app/routers/sessions.py).
    _throwIfNotOk(resp, expected: {201, 200});
    return _decodeMint(resp);
  }

  /// POST /v1/sessions with `transport: "livekit"` -- mint an
  /// Adapter-5 (LiveKit/WebRTC) session. LiveKit is the gateway's only
  /// streaming transport.
  ///
  /// Returns the LiveKit connection tuple plus the room's chat contract:
  /// `{session_id, livekit_url, participant_token, room_name,
  /// agent_identity, chat, expires_at[, verbatim][, voice_id_ignored]}`.
  ///
  /// Requires the gateway's LiveKit transport to be configured AND the
  /// target avatar to have `livekit_profile` set to a slug in the
  /// gateway's allowlist. Fail-closed. Typed failures:
  ///   - 404 `no_such_avatar` → [TwaiApiNotFoundException];
  ///     `livekit_not_enabled_for_avatar` / `livekit_profile_not_allowed`
  ///     → [TwaiApiLiveKitNotEnabledException]
  ///   - 403 `verbatim_not_enabled` → [TwaiApiVerbatimNotEnabledException]
  ///   - 422 `invalid_verbatim` / `unknown_transport` →
  ///     [TwaiApiInvalidRequestException]
  ///   - 429 `concurrency_cap` / `platform_busy` / `livekit_rate_limited`
  ///     → [TwaiApiRateLimitedException] (with `retryAfterSeconds`)
  ///   - 503 `verbatim_unavailable` / `livekit_not_configured` →
  ///     [TwaiApiServiceUnavailableException]
  ///   - 502 `upstream_unavailable` / `livekit_broker_*` →
  ///     [TwaiApiUpstreamException]
  Future<TwaiApiLiveKitMint> createLiveKitSession(
      TwaiApiLiveKitSessionRequest req) async {
    final resp = await _post(
      baseUrl.resolve('v1/sessions'),
      body: jsonEncode(req.toJson()),
    );
    _throwIfNotOk(resp, expected: {201, 200});
    final Object? decoded;
    try {
      decoded = jsonDecode(resp.body);
    } on FormatException catch (e) {
      throw TwaiApiTransportException(
        message: 'Bad JSON in /v1/sessions LiveKit response: ${resp.body}',
        cause: e,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw TwaiApiTransportException(
        message: 'Expected JSON object, got ${decoded.runtimeType}',
      );
    }
    try {
      return TwaiApiLiveKitMint.fromJson(decoded);
    } on FormatException catch (e) {
      throw TwaiApiTransportException(
        message: 'Malformed LiveKit mint response: ${resp.body}',
        cause: e,
      );
    }
  }

  /// POST /v1/sessions/{sid}/speak — enqueue TTS + video for the
  /// literal text on an MSE-era session.
  ///
  /// On a LiveKit session the gateway answers 409
  /// `not_available_on_livekit` ([TwaiApiNotAvailableOnLiveKitException]);
  /// on an old MSE session, 410 ([TwaiApiTransportRetiredException]).
  /// Send the turn on the room's `chat.send_topic` instead, or mint with
  /// `verbatim: true` and use `chat.say_topic` for exact speech.
  @Deprecated('Returns 409 not_available_on_livekit on LiveKit sessions. '
      'Send turns on the room chat topic (TwaiApiLiveKitMint.chat).')
  Future<void> speak(String sessionId, String text, {String? voiceId}) async {
    final resp = await _post(
      baseUrl.resolve('v1/sessions/$sessionId/speak'),
      body: speakBodyJson(text, voiceId: voiceId),
    );
    _throwIfNotOk(resp, expected: {200, 202});
  }

  /// POST /v1/sessions/{sid}/interrupt — flush the current utterance on
  /// an MSE-era session. 409 `not_available_on_livekit` on LiveKit
  /// sessions ([TwaiApiNotAvailableOnLiveKitException]).
  @Deprecated('Returns 409 not_available_on_livekit on LiveKit sessions.')
  Future<void> interrupt(String sessionId) async {
    final resp = await _post(
      baseUrl.resolve('v1/sessions/$sessionId/interrupt'),
    );
    _throwIfNotOk(resp, expected: {200, 202});
  }

  /// DELETE /v1/sessions/{sid} — end the session. The WS relay will
  /// close server-side after this.
  Future<void> deleteSession(String sessionId) async {
    final http.Response resp;
    try {
      resp = await _http.delete(
        baseUrl.resolve('v1/sessions/$sessionId'),
        headers: _credentials.httpHeaders(),
      );
    } on Exception catch (e) {
      throw TwaiApiTransportException(
        message: 'DELETE /v1/sessions/$sessionId failed: $e',
        cause: e,
      );
    }
    _throwIfNotOk(resp, expected: {200, 204});
  }

  /// GET /v1/avatars/{owner}/{name} — resolve an avatar handle to a
  /// playable [TwaiApiAvatar] record. For public avatars, returns the
  /// record alone. For private avatars owned by the authenticating
  /// `sk_` tenant, returns the record AND a view token the SDK threads
  /// through to subsequent session mints.
  ///
  /// Throws:
  ///   - [TwaiApiAvatarNotFoundException] on 404 (avatar does not
  ///     exist OR is private and the authenticating tenant does not
  ///     own it — the gateway returns 404 rather than 403 for the
  ///     latter so the response doesn't leak existence outside the
  ///     tenant).
  ///   - [TwaiApiUnauthorizedException] / [TwaiApiForbiddenException] /
  ///     [TwaiApiRateLimitedException] / [TwaiApiHttpException] /
  ///     [TwaiApiTransportException] per the standard ladder.
  ///
  /// See `docs/catalog_hydrate_plan.md` for the gateway contract and
  /// the full [TwaiApiAvatar] shape.
  Future<TwaiApiAvatarResult> getAvatar({
    required String owner,
    required String name,
  }) async {
    final path = 'v1/avatars/'
        '${Uri.encodeComponent(owner)}/'
        '${Uri.encodeComponent(name)}';
    final resp = await _get(baseUrl.resolve(path));

    // 404 branches to a typed exception BEFORE the generic ladder so
    // callers can `catch (TwaiApiAvatarNotFoundException)` without
    // string-matching the body.
    if (resp.statusCode == 404) {
      // `{"error": {"code": "no_such_avatar", ...}}` today; a legacy
      // `{"detail": "..."}` body is still read. Non-JSON → null detail.
      final env = TwaiApiErrorEnvelope.parse(resp.body,
          requestIdHeader: resp.headers['x-request-id']);
      throw TwaiApiAvatarNotFoundException(
        owner: owner,
        name: name,
        detail: env.code,
        requestId: env.requestId,
        errorType: env.type,
      );
    }

    _throwIfNotOk(resp, expected: {200});

    final Object? decoded;
    try {
      decoded = jsonDecode(resp.body);
    } on FormatException catch (e) {
      throw TwaiApiTransportException(
        message: 'Bad JSON in /v1/avatars/$owner/$name response: ${resp.body}',
        cause: e,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw TwaiApiTransportException(
        message: 'Expected JSON object from /v1/avatars/$owner/$name, '
            'got ${decoded.runtimeType}',
      );
    }
    try {
      return TwaiApiAvatarResult.fromJson(decoded);
    } on Exception catch (e) {
      throw TwaiApiTransportException(
        message: 'Malformed avatar response: ${resp.body}',
        cause: e,
      );
    }
  }

  /// Release the internal HTTP client (if we created it).
  void close() {
    if (_ownsClient) _http.close();
  }

  Future<http.Response> _get(Uri url) async {
    try {
      return await _http.get(url, headers: _credentials.httpHeaders());
    } on Exception catch (e) {
      throw TwaiApiTransportException(
        message: 'GET $url failed: $e',
        cause: e,
      );
    }
  }

  Future<http.Response> _post(Uri url, {String? body}) async {
    final headers = <String, String>{
      if (body != null) 'Content-Type': 'application/json',
      ..._credentials.httpHeaders(),
    };
    try {
      return await _http.post(url, headers: headers, body: body);
    } on Exception catch (e) {
      throw TwaiApiTransportException(
        message: 'POST $url failed: $e',
        cause: e,
      );
    }
  }

  void _throwIfNotOk(http.Response resp, {required Set<int> expected}) {
    if (expected.contains(resp.statusCode)) return;
    throw twaiApiExceptionFor(resp.statusCode, resp.body,
        headers: resp.headers);
  }

  Future<TwaiApiSessionMint> _decodeMint(http.Response resp) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(resp.body);
    } on FormatException catch (e) {
      throw TwaiApiTransportException(
        message: 'Bad JSON in /v1/sessions response: ${resp.body}',
        cause: e,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw TwaiApiTransportException(
        message: 'Expected JSON object, got ${decoded.runtimeType}',
      );
    }
    // The gateway defaults to `livekit` when `transport` is absent, so a
    // mint-proxy that drops the field gets a LiveKit body here. That
    // session cannot play on this MSE path: free its slot, then fail with
    // a typed error rather than a "missing websocket_url" parse crash.
    final isLiveKit = decoded['transport'] == 'livekit' ||
        (decoded['websocket_url'] == null && decoded['livekit_url'] != null);
    if (isLiveKit) {
      final sid = decoded['session_id'];
      if (sid is String && sid.isNotEmpty) {
        try {
          await deleteSession(sid);
        } on Exception {
          // Best effort: a mint-proxy may not expose DELETE. The gateway
          // reaps abandoned sessions on its own.
        }
      }
      throw TwaiApiTransportRetiredException(
        statusCode: resp.statusCode,
        body: resp.body,
        message: 'POST /v1/sessions returned a LiveKit session; the mse-ws '
            'transport is retired. Use createLiveKitSession.',
        requestId: resp.headers['x-request-id'],
        liveKitSessionId: sid is String ? sid : null,
      );
    }
    try {
      return TwaiApiSessionMint.fromJson(decoded);
    } on FormatException catch (e) {
      throw TwaiApiTransportException(
        message: 'Malformed /v1/sessions response: ${resp.body}',
        cause: e,
      );
    }
  }
}

/// WebSocket client for `/v1/stream`. Connects to the URL returned by
/// [TwaiApiRestClient.createSession] and demuxes server frames.
///
/// Wire (per `apps/twai_api_demo/lib/main.dart` — the zero-SDK reference):
/// - First text frame: `{"type":"session.ready"}` when the relay's upstream
///   is up and ready to accept `/speak` calls.
/// - Later text frames: `{"type":"speaking","value":"start|stop","pts":...}`.
/// - Binary frames: fMP4 init segment (once) then media segments (repeated).
///
/// **Retired** with the `mse-ws` transport: the gateway no longer mints
/// `/v1/stream` sessions. LiveKit sessions connect with `livekit_client`
/// using a [TwaiApiLiveKitMint].
@Deprecated('mse-ws is retired. Use createLiveKitSession + livekit_client.')
class TwaiApiWsClient {
  TwaiApiWsClient({WebSocketChannelFactory? channelFactory})
      : _channelFactory = channelFactory ?? WebSocketChannel.connect;

  final WebSocketChannelFactory _channelFactory;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  bool _connected = false;

  final _ready = Completer<void>();
  final _binaryFrames = StreamController<Uint8List>();
  final _speakingEvents = StreamController<SpeakingEvent>();
  final _done = Completer<TwaiApiCloseReason>();

  /// Fires once when the gateway sends `session.ready`. Callers can
  /// await this before calling `/speak` to avoid a `stream_not_connected`
  /// bounce from the relay.
  Future<void> get ready => _ready.future;

  /// fMP4 binary frames from the server — init segment, then media
  /// segments.
  Stream<Uint8List> get binaryFrames => _binaryFrames.stream;

  /// `speaking` events (start/stop) with playback timestamps.
  Stream<SpeakingEvent> get speakingEvents => _speakingEvents.stream;

  /// Resolves when the WS closes.
  Future<TwaiApiCloseReason> get done => _done.future;

  /// Open the WebSocket at [url]. Does NOT send any handshake — the URL
  /// already carries the client_token as `?token=`. Server sends
  /// `session.ready` when the upstream muse socket is up.
  Future<void> connect(Uri url) async {
    if (_connected) {
      throw StateError('TwaiApiWsClient.connect called twice');
    }
    _connected = true;
    final ch = _channelFactory(url);
    _channel = ch;
    await ch.ready;
    _sub = ch.stream.listen(
      _onFrame,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: false,
    );
  }

  void _onFrame(dynamic frame) {
    if (frame is Uint8List) {
      _binaryFrames.add(frame);
    } else if (frame is List<int>) {
      _binaryFrames.add(Uint8List.fromList(frame));
    } else if (frame is String) {
      _handleText(frame);
    }
  }

  void _handleText(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    switch (decoded['type']) {
      case 'session.ready':
        if (!_ready.isCompleted) _ready.complete();
      case 'speaking':
        try {
          _speakingEvents.add(SpeakingEvent.fromJson(decoded));
        } on FormatException {
          // Malformed — drop silently.
        }
      case 'session.closing':
      case null:
      default:
        // Unknown types get dropped so a future gateway addition doesn't
        // crash old SDKs. Diagnostics can bolt on later via a raw-frame
        // Stream if we need one.
        break;
    }
  }

  void _onError(Object error, StackTrace st) {
    if (!_done.isCompleted) {
      _done.complete(TwaiApiOtherClose(-1, error.toString()));
    }
    if (!_ready.isCompleted) {
      _ready.completeError(error, st);
    }
    if (!_binaryFrames.isClosed) _binaryFrames.addError(error, st);
    if (!_speakingEvents.isClosed) _speakingEvents.addError(error, st);
  }

  void _onDone() {
    final ch = _channel;
    final reason = twaiApiCloseFor(ch?.closeCode, ch?.closeReason);
    if (!_done.isCompleted) _done.complete(reason);
    if (!_ready.isCompleted) {
      _ready.completeError(
        TwaiApiTransportException(message: 'WS closed before session.ready'),
      );
    }
    if (!_binaryFrames.isClosed) _binaryFrames.close();
    if (!_speakingEvents.isClosed) _speakingEvents.close();
  }

  /// Close the WebSocket cleanly (code 1000). Non-blocking on the close
  /// handshake — some platforms hang on `close()` waiting for the peer.
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete(const TwaiApiNormalClose());
    final ch = _channel;
    if (ch != null) {
      unawaited(ch.sink.close(1000).catchError((_) {}));
    }
    await _sub?.cancel();
    if (!_binaryFrames.isClosed) await _binaryFrames.close();
    if (!_speakingEvents.isClosed) await _speakingEvents.close();
  }
}
