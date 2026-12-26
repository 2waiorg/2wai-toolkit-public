/// Typed exceptions and close-code reasons for the twai-api (`/v1/*`)
/// adapter. Mirrors the pattern used by `pipeline_v13_errors.dart` +
/// `mse_stream_errors.dart` so the three adapters expose the same shape
/// to callers.
library;

import 'dart:convert';

import '../../errors.dart';

/// The gateway's error envelope, parsed from an error response body.
///
/// twai-api renders every error as
/// `{"error": {"type", "code", "message", "request_id"}}`
/// (`gateway/app/errors.py`, `gateway/app/main.py`). Older gateways and
/// some customer mint-proxies answered `{"detail": "..."}` instead; that
/// shape is still read as a fallback (a string `detail` becomes [code]
/// AND [message]; any other `detail` value becomes [message] only).
///
/// [requestId] falls back to the `x-request-id` response header when the
/// body does not carry one. Quote it when reporting a problem to 2wai.
class TwaiApiErrorEnvelope {
  const TwaiApiErrorEnvelope({
    this.type,
    this.code,
    this.message,
    this.requestId,
  });

  /// Coarse category: `invalid_request`, `not_found`, `conflict`,
  /// `rate_limit`, `rate_limited`, `permission`, `server`, `upstream`, ...
  final String? type;

  /// Machine-readable code, e.g. `not_available_on_livekit`. Branch on this.
  final String? code;

  /// Human-readable message from the gateway.
  final String? message;

  /// The gateway's `request_id` (`req_...`), for support.
  final String? requestId;

  /// Parse [body]. Never throws: a non-JSON or unexpected body yields an
  /// envelope whose fields are null (except [requestId] when
  /// [requestIdHeader] is given).
  static TwaiApiErrorEnvelope parse(String body, {String? requestIdHeader}) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      decoded = null;
    }
    String? type, code, message, requestId;
    if (decoded is Map) {
      final err = decoded['error'];
      if (err is Map) {
        type = _str(err['type']);
        code = _str(err['code']);
        message = _str(err['message']);
        requestId = _str(err['request_id']);
      } else if (err is String) {
        // Some proxies flatten to {"error": "code"}.
        code = err;
        message = _str(decoded['message']) ?? err;
      }
      if (code == null && message == null) {
        final detail = decoded['detail'];
        if (detail is String) {
          code = detail;
          message = detail;
        } else if (detail != null) {
          message = jsonEncode(detail);
        }
      }
      requestId ??= _str(decoded['request_id']);
    }
    return TwaiApiErrorEnvelope(
      type: type,
      code: code,
      message: message,
      requestId: requestId ?? requestIdHeader,
    );
  }

  static String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

  @override
  String toString() =>
      'TwaiApiErrorEnvelope(type=$type, code=$code, requestId=$requestId)';
}

String _describe(String fallback, String? code, String? gatewayMessage) {
  final b = StringBuffer(fallback);
  if (code != null) b.write(' $code');
  if (gatewayMessage != null && gatewayMessage != code) {
    b.write(': $gatewayMessage');
  }
  return b.toString();
}

/// Base class for every twai-api (`/v1/*`) exception the SDK raises.
///
/// [code], [requestId] and [errorType] come from the gateway's error
/// envelope (see [TwaiApiErrorEnvelope]) and are null for client-side
/// failures (network, parse).
class TwaiApiException implements Exception, TwaiError {
  const TwaiApiException({
    required this.message,
    this.cause,
    this.code,
    this.requestId,
    this.errorType,
  });

  @override
  final String message;
  @override
  final Object? cause;

  /// Gateway error code (`error.code`, or the legacy string `detail`).
  final String? code;

  /// Gateway request id (`error.request_id` or the `x-request-id` header).
  final String? requestId;

  /// Gateway error category (`error.type`).
  final String? errorType;

  @override
  TwaiErrorKind get kind => TwaiErrorKind.unknown;

  @override
  String toString() {
    final rid = requestId == null ? '' : ' [request_id=$requestId]';
    return cause == null
        ? '$runtimeType: $message$rid'
        : '$runtimeType: $message$rid ($cause)';
  }
}

/// Generic HTTP >= 400 from the gateway that isn't 401 / 403 / 429.
///
/// The more specific subclasses below ([TwaiApiConflictException],
/// [TwaiApiTransportRetiredException], [TwaiApiNotFoundException],
/// [TwaiApiInvalidRequestException], [TwaiApiServiceUnavailableException],
/// [TwaiApiUpstreamException]) all extend this, so existing
/// `on TwaiApiHttpException` handlers keep catching them.
class TwaiApiHttpException extends TwaiApiException {
  const TwaiApiHttpException({
    required this.statusCode,
    required this.body,
    String? message,
    super.cause,
    super.code,
    super.requestId,
    super.errorType,
  }) : super(message: message ?? 'HTTP $statusCode');

  final int statusCode;
  final String body;

  @override
  TwaiErrorKind get kind => TwaiErrorKind.transport;
}

/// HTTP 409. Codes: `not_available_on_livekit` (see
/// [TwaiApiNotAvailableOnLiveKitException]), `session_ended`,
/// `stream_not_connected`.
class TwaiApiConflictException extends TwaiApiHttpException {
  const TwaiApiConflictException({
    required super.body,
    super.statusCode = 409,
    super.message,
    super.code,
    super.requestId,
    super.errorType,
  });
}

/// HTTP 409 `not_available_on_livekit` — the route (`/speak`, `/audio`,
/// `/interrupt`, `/token`, `/waiting_state`) drove the retired MSE
/// renderer and does nothing on a LiveKit session. Send the user's turn
/// to the agent on the room's `lk.chat` topic instead (see
/// `TwaiApiLiveKitMint.chat`).
class TwaiApiNotAvailableOnLiveKitException extends TwaiApiConflictException {
  const TwaiApiNotAvailableOnLiveKitException({
    required super.body,
    super.message,
    super.code = 'not_available_on_livekit',
    super.requestId,
    super.errorType,
  });
}

/// The `mse-ws` transport is retired platform-wide.
///
/// Raised in two cases:
///   - the gateway answered HTTP 410 `transport_retired` (an `mse-ws`
///     mint, or an MSE-only route on an old MSE session); or
///   - the deprecated `TwaiApiRestClient.createSession` received a
///     LiveKit mint body (for example from a mint-proxy that drops the
///     `transport` field, so the gateway defaults to `livekit`).
///     [statusCode] is then the 2xx status of that response and
///     [liveKitSessionId] names the session the gateway created; the SDK
///     has already tried to `DELETE` it so it does not hold a slot.
///
/// Migrate to `TwaiApiRestClient.createLiveKitSession`.
class TwaiApiTransportRetiredException extends TwaiApiHttpException {
  const TwaiApiTransportRetiredException({
    required super.body,
    super.statusCode = 410,
    super.message,
    super.code = 'transport_retired',
    super.requestId,
    super.errorType,
    this.liveKitSessionId,
  });

  /// Set only when the gateway minted a LiveKit session in reply to the
  /// MSE-era call.
  final String? liveKitSessionId;
}

/// HTTP 404 with a gateway code. Codes: `no_such_avatar`,
/// `no_such_session`, `no_such_voice`, `no_such_waiting_state`, and the
/// LiveKit-specific ones in [TwaiApiLiveKitNotEnabledException].
///
/// `GET /v1/avatars/{owner}/{name}` raises the dedicated
/// [TwaiApiAvatarNotFoundException] instead (kept for compatibility).
class TwaiApiNotFoundException extends TwaiApiHttpException {
  const TwaiApiNotFoundException({
    required super.body,
    super.statusCode = 404,
    super.message,
    super.code,
    super.requestId,
    super.errorType,
  });
}

/// HTTP 404 `livekit_not_enabled_for_avatar` or
/// `livekit_profile_not_allowed` — the avatar exists but this gateway
/// will not serve it over LiveKit. Not retryable; contact 2wai.
class TwaiApiLiveKitNotEnabledException extends TwaiApiNotFoundException {
  const TwaiApiLiveKitNotEnabledException({
    required super.body,
    super.message,
    super.code,
    super.requestId,
    super.errorType,
  });
}

/// HTTP 422 — the request body was rejected. Codes: `invalid_verbatim`,
/// `unknown_transport`, `mode_not_available`, `invalid_body`,
/// `empty_text`, ...
class TwaiApiInvalidRequestException extends TwaiApiHttpException {
  const TwaiApiInvalidRequestException({
    required super.body,
    super.statusCode = 422,
    super.message,
    super.code,
    super.requestId,
    super.errorType,
  });
}

/// HTTP 501 / 503 — a feature is not available on this gateway.
///
/// Codes: 501 `voice_cloning_unavailable` (permanent: voice cloning
/// through the API is gone; a LiveKit avatar speaks in the voice set in
/// 2wai Studio), 503 `verbatim_unavailable` (retry later, or mint without
/// `verbatim`), 503 `livekit_not_configured`,
/// 503 `catalog_hydrate_not_configured`.
class TwaiApiServiceUnavailableException extends TwaiApiHttpException {
  const TwaiApiServiceUnavailableException({
    required super.statusCode,
    required super.body,
    super.message,
    super.code,
    super.requestId,
    super.errorType,
  });

  /// True for 501: retrying will not help.
  bool get isPermanent => statusCode == 501;
}

/// HTTP 502 / 504 — a service behind the gateway failed. Codes:
/// `upstream_unavailable`, `livekit_broker_unreachable`,
/// `livekit_broker_error`, `livekit_broker_invalid_response`,
/// `gen_timeout`, `gen_unreachable`, `gen_server_error`, ... Usually
/// worth one retry.
class TwaiApiUpstreamException extends TwaiApiHttpException {
  const TwaiApiUpstreamException({
    required super.statusCode,
    required super.body,
    super.message,
    super.code,
    super.requestId,
    super.errorType,
  });
}

/// HTTP 401 — the server key (sk_) is missing, invalid, or revoked.
class TwaiApiUnauthorizedException extends TwaiApiException {
  const TwaiApiUnauthorizedException({
    required this.body,
    super.cause,
    super.code,
    super.requestId,
    super.errorType,
    String? message,
  }) : super(message: message ?? 'twai-api unauthorized (401)');

  final String body;

  @override
  TwaiErrorKind get kind => TwaiErrorKind.unauthorized;
}

/// HTTP 403 — key valid but lacks scope (avatar belongs to another
/// tenant, or the key is admin-only, etc.). The verbatim-speech refusal
/// has its own subclass, [TwaiApiVerbatimNotEnabledException].
class TwaiApiForbiddenException extends TwaiApiException {
  const TwaiApiForbiddenException({
    required this.body,
    super.cause,
    super.code,
    super.requestId,
    super.errorType,
    String? message,
  }) : super(message: message ?? 'twai-api forbidden (403)');

  final String body;

  @override
  TwaiErrorKind get kind => TwaiErrorKind.unauthorized;
}

/// HTTP 403 `verbatim_not_enabled` — the mint asked for `verbatim: true`
/// but 2wai has not enabled verbatim speech (`lk.say`) for this avatar
/// and tenant. Mint without `verbatim` to talk to the avatar's own brain.
class TwaiApiVerbatimNotEnabledException extends TwaiApiForbiddenException {
  const TwaiApiVerbatimNotEnabledException({
    required super.body,
    super.code = 'verbatim_not_enabled',
    super.requestId,
    super.errorType,
    super.message,
  });
}

/// HTTP 429 — per-key or platform-wide cap hit. Codes:
/// `concurrency_cap` (end a session first), `platform_busy`,
/// `livekit_rate_limited`. [retryAfterSeconds] is populated from the
/// `Retry-After` response header when present.
class TwaiApiRateLimitedException extends TwaiApiException {
  const TwaiApiRateLimitedException({
    required this.body,
    this.retryAfterSeconds,
    super.cause,
    super.code,
    super.requestId,
    super.errorType,
    String? message,
  }) : super(message: message ?? 'twai-api rate-limited (429)');

  final String body;
  final int? retryAfterSeconds;

  /// [retryAfterSeconds] as a [Duration], or null when absent.
  Duration? get retryAfter =>
      retryAfterSeconds == null ? null : Duration(seconds: retryAfterSeconds!);

  @override
  TwaiErrorKind get kind => TwaiErrorKind.transport;
}

/// Network / parse failure — server didn't respond, or response wasn't
/// the expected shape. Never carries a status code.
class TwaiApiTransportException extends TwaiApiException {
  const TwaiApiTransportException({required super.message, super.cause});

  @override
  TwaiErrorKind get kind => TwaiErrorKind.transport;
}

/// HTTP 404 from `GET /v1/avatars/{owner}/{name}` — either the avatar
/// does not exist, or it is private and the authenticating `sk_` tenant
/// does not own it (the gateway deliberately returns 404 rather than
/// 403 for the latter case, so it does not leak the existence of
/// avatars outside the tenant). Carries the offending `(owner, name)`
/// pair so the caller can surface a useful message.
class TwaiApiAvatarNotFoundException extends TwaiApiException {
  const TwaiApiAvatarNotFoundException({
    required this.owner,
    required this.name,
    this.detail,
    super.cause,
    super.requestId,
    super.errorType,
  }) : super(message: 'avatar not found: $owner/$name', code: detail);

  final String owner;
  final String name;

  /// The gateway's error code for the 404 (e.g. `"no_such_avatar"`),
  /// read from `error.code` or, on older gateways, a string `detail`.
  /// Same value as [code]. Null for a non-JSON body.
  final String? detail;
}

/// Map a non-2xx gateway response to the most specific typed exception.
///
/// Public so mint-proxy authors and tests holding an HTTP status, body
/// and headers get the SDK's typing. [headers] keys are expected
/// lower-case (as `package:http` provides them).
TwaiApiException twaiApiExceptionFor(
  int statusCode,
  String body, {
  Map<String, String> headers = const {},
}) {
  final env = TwaiApiErrorEnvelope.parse(body,
      requestIdHeader: headers['x-request-id']);
  final code = env.code;
  final rid = env.requestId;
  final type = env.type;
  final gm = env.message;
  switch (statusCode) {
    case 401:
      return TwaiApiUnauthorizedException(
        body: body,
        code: code,
        requestId: rid,
        errorType: type,
        message: _describe('twai-api unauthorized (401)', code, gm),
      );
    case 403:
      final msg = _describe('twai-api forbidden (403)', code, gm);
      if (code == 'verbatim_not_enabled') {
        return TwaiApiVerbatimNotEnabledException(
            body: body, requestId: rid, errorType: type, message: msg);
      }
      return TwaiApiForbiddenException(
          body: body,
          code: code,
          requestId: rid,
          errorType: type,
          message: msg);
    case 429:
      final ra = headers['retry-after'];
      return TwaiApiRateLimitedException(
        body: body,
        retryAfterSeconds: ra == null ? null : int.tryParse(ra.trim()),
        code: code,
        requestId: rid,
        errorType: type,
        message: _describe('twai-api rate-limited (429)', code, gm),
      );
  }
  final msg = _describe('HTTP $statusCode', code, gm);
  if (statusCode == 410 || code == 'transport_retired') {
    return TwaiApiTransportRetiredException(
      body: body,
      statusCode: statusCode,
      message: msg,
      code: code ?? 'transport_retired',
      requestId: rid,
      errorType: type,
    );
  }
  switch (statusCode) {
    case 409:
      if (code == 'not_available_on_livekit') {
        return TwaiApiNotAvailableOnLiveKitException(
            body: body, message: msg, requestId: rid, errorType: type);
      }
      return TwaiApiConflictException(
          body: body,
          message: msg,
          code: code,
          requestId: rid,
          errorType: type);
    case 404:
      if (code == 'livekit_not_enabled_for_avatar' ||
          code == 'livekit_profile_not_allowed') {
        return TwaiApiLiveKitNotEnabledException(
            body: body,
            message: msg,
            code: code,
            requestId: rid,
            errorType: type);
      }
      return TwaiApiNotFoundException(
          body: body,
          message: msg,
          code: code,
          requestId: rid,
          errorType: type);
    case 422:
      return TwaiApiInvalidRequestException(
          body: body,
          message: msg,
          code: code,
          requestId: rid,
          errorType: type);
    case 501:
    case 503:
      return TwaiApiServiceUnavailableException(
          statusCode: statusCode,
          body: body,
          message: msg,
          code: code,
          requestId: rid,
          errorType: type);
    case 502:
    case 504:
      return TwaiApiUpstreamException(
          statusCode: statusCode,
          body: body,
          message: msg,
          code: code,
          requestId: rid,
          errorType: type);
  }
  return TwaiApiHttpException(
    statusCode: statusCode,
    body: body,
    message: msg,
    code: code,
    requestId: rid,
    errorType: type,
  );
}

// ── WebSocket close-code reasons ───────────────────────────────────────

/// Why the twai-api WS `/v1/stream` closed. Sealed hierarchy so callers
/// can `switch` exhaustively. Mirrors `MseStreamCloseReason`'s design.
sealed class TwaiApiCloseReason {
  const TwaiApiCloseReason();
}

/// Clean close (code 1000) — either the SDK closed the socket or the
/// server shut it down normally (e.g. session DELETE).
class TwaiApiNormalClose extends TwaiApiCloseReason {
  const TwaiApiNormalClose();
}

/// The `client_token` was rejected — expired past its 3600s TTL, or the
/// gateway couldn't verify the signature. WS close code 4401.
class TwaiApiTokenRejected extends TwaiApiCloseReason {
  const TwaiApiTokenRejected(this.reason);
  final String reason;
}

/// The session config the WS tried to attach to no longer matches the
/// active session state — avatar deleted, voice deleted, session already
/// DELETEd on the REST side, etc. WS close code 4403.
class TwaiApiConfigMismatch extends TwaiApiCloseReason {
  const TwaiApiConfigMismatch(this.reason);
  final String reason;
}

/// Any other close — logged with the raw code + reason.
class TwaiApiOtherClose extends TwaiApiCloseReason {
  const TwaiApiOtherClose(this.code, this.reason);
  final int code;
  final String reason;
}

/// Map an observed close code + reason to the typed enum. Handles the
/// codes documented on `gateway/app/services/relay.py`.
TwaiApiCloseReason twaiApiCloseFor(int? code, String? reason) {
  final r = reason ?? '';
  switch (code) {
    case 1000:
      return const TwaiApiNormalClose();
    case 4401:
      return TwaiApiTokenRejected(r);
    case 4403:
      return TwaiApiConfigMismatch(r);
    default:
      return TwaiApiOtherClose(code ?? -1, r);
  }
}
