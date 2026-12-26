/// Tests for the REST client against the LiveKit-only gateway
/// (2waiorg/twai-api PRs #11-#14, 2026-11-20/21):
///   - LiveKit mint parsing (chat contract, verbatim, voice_id_ignored)
///   - the `{"error": {...}}` envelope → typed exceptions, with the
///     legacy `{"detail": ...}` fallback
///   - nullable catalog media URLs
///   - the retired MSE `createSession` path failing with a typed error
///
/// Fixtures mirror `gateway/app/routers/sessions.py` (create_session +
/// chat_contract), `gateway/app/errors.py` and `gateway/app/main.py`.
// ignore_for_file: deprecated_member_use, deprecated_member_use_from_same_package
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:twai_avatar_sdk_core/twai_avatar_sdk_core.dart';

final _baseUrl = Uri.parse('https://api.example.test');

Map<String, dynamic> _liveKitMintBody({
  bool withChat = true,
  bool verbatim = false,
  bool voiceIdIgnored = false,
  String format = 'text',
}) =>
    {
      'session_id': 'ses_lk1',
      'transport': 'livekit',
      'livekit_url': 'wss://lk.example.test',
      'room_name': 'livealman-abc123',
      'participant_token': 'eyJ.lk.tok',
      'agent_identity': 'viewer-xyz',
      if (withChat)
        'chat': {
          'send_topic': 'lk.chat',
          'format': format,
          'reply_topic': 'lk.transcription',
          if (verbatim) 'say_topic': 'lk.say',
          if (verbatim) 'say_status_topic': 'lk.say.status',
        },
      'expires_at': null,
      if (verbatim) 'verbatim': true,
      if (voiceIdIgnored) 'voice_id_ignored': true,
    };

String _envelope(String type, String code, String message,
        {String requestId = 'req_123'}) =>
    jsonEncode({
      'error': {
        'type': type,
        'code': code,
        'message': message,
        'request_id': requestId,
      }
    });

TwaiApiRestClient _client(MockClientHandler handler) => TwaiApiRestClient(
      baseUrl: _baseUrl,
      credentials: const TwaiApiKeyCredentials.devOnly('sk_test_x'),
      httpClient: MockClient(handler),
    );

void main() {
  group('TwaiApiLiveKitSessionRequest', () {
    test('omits verbatim when null (byte-identical to pre-verbatim body)', () {
      const req = TwaiApiLiveKitSessionRequest(avatarId: 'avt_1');
      expect(req.toJson(), {
        'avatar_id': 'avt_1',
        'mode': 'video',
        'transport': 'livekit',
      });
    });

    test('sends verbatim + user_id when set', () {
      const req = TwaiApiLiveKitSessionRequest(
          avatarId: 'avt_1', userId: 'u-1', verbatim: true);
      expect(req.toJson(), {
        'avatar_id': 'avt_1',
        'mode': 'video',
        'transport': 'livekit',
        'user_id': 'u-1',
        'verbatim': true,
      });
    });
  });

  group('TwaiApiLiveKitMint.fromJson', () {
    test('plain room: chat contract parsed, verbatim false', () {
      final m = TwaiApiLiveKitMint.fromJson(_liveKitMintBody());
      expect(m.sessionId, 'ses_lk1');
      expect(m.livekitUrl.toString(), 'wss://lk.example.test');
      expect(m.roomName, 'livealman-abc123');
      expect(m.participantToken, 'eyJ.lk.tok');
      expect(m.agentIdentity, 'viewer-xyz');
      expect(m.verbatim, isFalse);
      expect(m.voiceIdIgnored, isFalse);
      expect(m.expiresAt, isNull);
      final chat = m.chat!;
      expect(chat.sendTopic, 'lk.chat');
      expect(chat.format, TwaiApiChatFormat.text);
      expect(chat.formatRaw, 'text');
      expect(chat.replyTopic, 'lk.transcription');
      expect(chat.sayTopic, isNull);
      expect(chat.sayStatusTopic, isNull);
    });

    test('verbatim room: say topics + verbatim + voice_id_ignored', () {
      final m = TwaiApiLiveKitMint.fromJson(
          _liveKitMintBody(verbatim: true, voiceIdIgnored: true));
      expect(m.verbatim, isTrue);
      expect(m.voiceIdIgnored, isTrue);
      expect(m.chat!.sayTopic, 'lk.say');
      expect(m.chat!.sayStatusTopic, 'lk.say.status');
    });

    test('missing chat does not throw; chat is null', () {
      final m = TwaiApiLiveKitMint.fromJson(_liveKitMintBody(withChat: false));
      expect(m.chat, isNull);
      expect(TwaiApiChatContract.fallback.sendTopic, 'lk.chat');
      expect(TwaiApiChatContract.fallback.format, TwaiApiChatFormat.unknown);
    });

    test('format unknown / json-v1 / future value keep the raw string', () {
      expect(
          TwaiApiLiveKitMint.fromJson(_liveKitMintBody(format: 'unknown'))
              .chat!
              .format,
          TwaiApiChatFormat.unknown);
      expect(
          TwaiApiLiveKitMint.fromJson(_liveKitMintBody(format: 'json-v1'))
              .chat!
              .format,
          TwaiApiChatFormat.jsonV1);
      final future =
          TwaiApiLiveKitMint.fromJson(_liveKitMintBody(format: 'json-v2'))
              .chat!;
      expect(future.format, TwaiApiChatFormat.unknown);
      expect(future.formatRaw, 'json-v2');
    });

    test('expires_at parses when the gateway sets it', () {
      final body = _liveKitMintBody()..['expires_at'] = '2026-12-24T10:00:00Z';
      expect(TwaiApiLiveKitMint.fromJson(body).expiresAt,
          DateTime.utc(2026, 12, 24, 10));
    });

    test('toJson round-trips', () {
      final m = TwaiApiLiveKitMint.fromJson(
          _liveKitMintBody(verbatim: true, voiceIdIgnored: true));
      final again = TwaiApiLiveKitMint.fromJson(m.toJson());
      expect(again.chat!.sayTopic, 'lk.say');
      expect(again.verbatim, isTrue);
      expect(again.voiceIdIgnored, isTrue);
      expect(again.roomName, m.roomName);
    });

    test('missing participant_token → FormatException', () {
      final body = _liveKitMintBody()..remove('participant_token');
      expect(() => TwaiApiLiveKitMint.fromJson(body), throwsFormatException);
    });
  });

  group('createLiveKitSession', () {
    test('POSTs verbatim and parses the mint', () async {
      late http.Request captured;
      final rest = _client((req) async {
        captured = req;
        return http.Response(jsonEncode(_liveKitMintBody(verbatim: true)), 201);
      });
      final m = await rest.createLiveKitSession(
          const TwaiApiLiveKitSessionRequest(
              avatarId: 'gen-x', verbatim: true));
      expect(jsonDecode(captured.body)['verbatim'], true);
      expect(jsonDecode(captured.body)['transport'], 'livekit');
      expect(m.verbatim, isTrue);
      expect(m.chat!.sayTopic, 'lk.say');
    });

    test('mint without chat object still succeeds', () async {
      final rest = _client((_) async =>
          http.Response(jsonEncode(_liveKitMintBody(withChat: false)), 201));
      final m = await rest.createLiveKitSession(
          const TwaiApiLiveKitSessionRequest(avatarId: 'avt_1'));
      expect(m.chat, isNull);
    });
  });

  group('error envelope → typed exceptions', () {
    Future<Object> mintError(int status, String body,
        {Map<String, String> headers = const {}}) async {
      final rest =
          _client((_) async => http.Response(body, status, headers: headers));
      try {
        await rest.createLiveKitSession(
            const TwaiApiLiveKitSessionRequest(avatarId: 'avt_1'));
      } catch (e) {
        return e;
      }
      fail('expected a throw');
    }

    final cases = <(int, String, String, TypeMatcher<Object>)>[
      (
        409,
        'conflict',
        'not_available_on_livekit',
        isA<TwaiApiNotAvailableOnLiveKitException>()
      ),
      (409, 'conflict', 'session_ended', isA<TwaiApiConflictException>()),
      (
        410,
        'invalid_request',
        'transport_retired',
        isA<TwaiApiTransportRetiredException>()
      ),
      (
        501,
        'invalid_request',
        'voice_cloning_unavailable',
        isA<TwaiApiServiceUnavailableException>()
      ),
      (
        403,
        'permission',
        'verbatim_not_enabled',
        isA<TwaiApiVerbatimNotEnabledException>()
      ),
      (
        503,
        'server',
        'verbatim_unavailable',
        isA<TwaiApiServiceUnavailableException>()
      ),
      (
        503,
        'server',
        'livekit_not_configured',
        isA<TwaiApiServiceUnavailableException>()
      ),
      (404, 'not_found', 'no_such_avatar', isA<TwaiApiNotFoundException>()),
      (
        404,
        'not_found',
        'livekit_profile_not_allowed',
        isA<TwaiApiLiveKitNotEnabledException>()
      ),
      (
        404,
        'not_found',
        'livekit_not_enabled_for_avatar',
        isA<TwaiApiLiveKitNotEnabledException>()
      ),
      (
        422,
        'invalid_request',
        'invalid_verbatim',
        isA<TwaiApiInvalidRequestException>()
      ),
      (
        422,
        'invalid_request',
        'unknown_transport',
        isA<TwaiApiInvalidRequestException>()
      ),
      (502, 'server', 'upstream_unavailable', isA<TwaiApiUpstreamException>()),
      (
        502,
        'server',
        'livekit_broker_unreachable',
        isA<TwaiApiUpstreamException>()
      ),
      (401, 'auth', 'invalid_key', isA<TwaiApiUnauthorizedException>()),
      (500, 'server', 'internal_error', isA<TwaiApiHttpException>()),
    ];

    for (final (status, type, code, matcher) in cases) {
      test('$status $code', () async {
        final e =
            await mintError(status, _envelope(type, code, 'msg for $code'));
        expect(e, matcher);
        final ex = e as TwaiApiException;
        expect(ex.code, code);
        expect(ex.requestId, 'req_123');
        expect(ex.errorType, type);
        expect(ex.message, contains(code));
        expect(ex.message, contains('msg for $code'));
        if (ex is TwaiApiHttpException) expect(ex.statusCode, status);
      });
    }

    test('subtypes stay catchable as the pre-existing types', () async {
      final e409 = await mintError(
          409, _envelope('conflict', 'not_available_on_livekit', 'm'));
      expect(e409, isA<TwaiApiHttpException>());
      final e403 = await mintError(
          403, _envelope('permission', 'verbatim_not_enabled', 'm'));
      expect(e403, isA<TwaiApiForbiddenException>());
    });

    test('501 is permanent, 503 is not', () async {
      final e501 = await mintError(
          501, _envelope('invalid_request', 'voice_cloning_unavailable', 'm'));
      final e503 = await mintError(
          503, _envelope('server', 'verbatim_unavailable', 'm'));
      expect((e501 as TwaiApiServiceUnavailableException).isPermanent, isTrue);
      expect((e503 as TwaiApiServiceUnavailableException).isPermanent, isFalse);
    });

    for (final code in [
      'concurrency_cap',
      'platform_busy',
      'livekit_rate_limited',
    ]) {
      test('429 $code carries code + retryAfter', () async {
        final e = await mintError(
          429,
          _envelope('rate_limit', code, 'slow down'),
          headers: {'retry-after': '10'},
        );
        expect(e, isA<TwaiApiRateLimitedException>());
        final rl = e as TwaiApiRateLimitedException;
        expect(rl.code, code);
        expect(rl.requestId, 'req_123');
        expect(rl.retryAfterSeconds, 10);
        expect(rl.retryAfter, const Duration(seconds: 10));
      });
    }

    test('429 without Retry-After → retryAfter null', () async {
      final e =
          await mintError(429, _envelope('rate_limit', 'platform_busy', 'm'));
      expect((e as TwaiApiRateLimitedException).retryAfter, isNull);
    });

    test('request_id falls back to the x-request-id header', () async {
      final e = await mintError(502, 'Bad Gateway',
          headers: {'x-request-id': 'req_hdr'});
      final ex = e as TwaiApiUpstreamException;
      expect(ex.requestId, 'req_hdr');
      expect(ex.code, isNull);
      expect(ex.body, 'Bad Gateway');
    });

    test('legacy {"detail": "..."} body still yields a code', () async {
      final e = await mintError(404, jsonEncode({'detail': 'no_such_avatar'}));
      expect(e, isA<TwaiApiNotFoundException>());
      expect((e as TwaiApiException).code, 'no_such_avatar');
    });

    test('FastAPI-style list detail → message only, no code', () {
      final env = TwaiApiErrorEnvelope.parse(jsonEncode({
        'detail': [
          {
            'loc': ['body'],
            'msg': 'field required'
          }
        ]
      }));
      expect(env.code, isNull);
      expect(env.message, contains('field required'));
    });

    test('non-JSON body → empty envelope, never throws', () {
      final env = TwaiApiErrorEnvelope.parse('<html>oops</html>');
      expect(env.code, isNull);
      expect(env.message, isNull);
      expect(env.requestId, isNull);
    });
  });

  group('getAvatar error envelope', () {
    test('404 envelope → TwaiApiAvatarNotFoundException with code + requestId',
        () async {
      final rest = _client((_) async => http.Response(
          _envelope('not_found', 'no_such_avatar', 'Avatar not found.'), 404));
      try {
        await rest.getAvatar(owner: '2wai', name: 'ghost');
        fail('expected throw');
      } on TwaiApiAvatarNotFoundException catch (e) {
        expect(e.detail, 'no_such_avatar');
        expect(e.code, 'no_such_avatar');
        expect(e.requestId, 'req_123');
        expect(e.owner, '2wai');
      }
    });

    test('503 catalog_hydrate_not_configured → ServiceUnavailable', () async {
      final rest = _client((_) async => http.Response(
          _envelope('server', 'catalog_hydrate_not_configured', 'm'), 503));
      await expectLater(rest.getAvatar(owner: '2wai', name: 'x'),
          throwsA(isA<TwaiApiServiceUnavailableException>()));
    });
  });

  group('catalog media nullability (gateway #13)', () {
    Map<String, dynamic> avatar({Object? greeting, Object? displayName}) => {
          'owner': '2wai',
          'name': 'kai',
          'display_name': displayName,
          'avatar_id': 'gen-abc',
          'listed': true,
          'idle_url': null,
          'poster_url': null,
          'greeting': greeting,
        };

    test('null idle/poster/greeting.video_url + null display_name parse', () {
      final a = TwaiApiAvatar.fromJson(avatar(greeting: {
        'id': 'grt_gen-abc',
        'video_url': null,
        'text': 'Hi there',
        'kind': 'intro',
        'consumption_key': null,
      }));
      expect(a.idleUrl, isNull);
      expect(a.posterUrl, isNull);
      expect(a.greeting, isNull,
          reason: 'unplayable greeting treated as absent');
      expect(a.displayName, 'kai', reason: 'falls back to name');
    });

    test('greeting with a video_url survives', () {
      final a = TwaiApiAvatar.fromJson(avatar(
        displayName: 'Kai',
        greeting: {
          'id': 'grt_1',
          'video_url': 'https://cdn.example.test/g.mp4',
          'text': null,
          'kind': null,
        },
      ));
      expect(a.displayName, 'Kai');
      expect(a.greeting!.videoUrl.toString(), 'https://cdn.example.test/g.mp4');
      expect(a.greeting!.text, '');
      expect(a.greeting!.kind, 'intro');
    });

    test(
        'TwaiApiGreetingPayload.fromJson throws FormatException on null '
        'video_url; tryFromJson returns null', () {
      final g = {'id': 'g', 'video_url': null, 'text': 't', 'kind': 'intro'};
      expect(() => TwaiApiGreetingPayload.fromJson(g), throwsFormatException);
      expect(TwaiApiGreetingPayload.tryFromJson(g), isNull);
    });

    test('getAvatar end-to-end with null media', () async {
      final rest = _client((_) async =>
          http.Response(jsonEncode({'avatar': avatar(greeting: null)}), 200));
      final r = await rest.getAvatar(owner: '2wai', name: 'kai');
      expect(r.avatar.idleUrl, isNull);
      expect(r.avatar.greeting, isNull);
    });
  });

  group('retired createSession (mse-ws)', () {
    test('410 transport_retired → TwaiApiTransportRetiredException', () async {
      final rest = _client((_) async => http.Response(
          _envelope('invalid_request', 'transport_retired',
              "transport 'mse-ws' is retired. Use 'livekit' (the default)."),
          410));
      try {
        await rest.createSession(const TwaiApiSessionRequest(avatarId: 'a'));
        fail('expected throw');
      } on TwaiApiTransportRetiredException catch (e) {
        expect(e.statusCode, 410);
        expect(e.code, 'transport_retired');
        expect(e.liveKitSessionId, isNull);
      }
    });

    test('LiveKit body (proxy dropped transport) → typed error + DELETE',
        () async {
      final calls = <String>[];
      final rest = _client((req) async {
        calls.add('${req.method} ${req.url.path}');
        if (req.method == 'DELETE') return http.Response('', 204);
        return http.Response(jsonEncode(_liveKitMintBody()), 201);
      });
      try {
        await rest.createSession(const TwaiApiSessionRequest(avatarId: 'a'));
        fail('expected throw');
      } on TwaiApiTransportRetiredException catch (e) {
        expect(e.liveKitSessionId, 'ses_lk1');
        expect(e.statusCode, 201);
        expect(e.message, contains('createLiveKitSession'));
      }
      expect(calls, ['POST /v1/sessions', 'DELETE /v1/sessions/ses_lk1']);
    });

    test('LiveKit body + failing DELETE still throws the typed error',
        () async {
      final rest = _client((req) async {
        if (req.method == 'DELETE') return http.Response('nope', 405);
        return http.Response(jsonEncode(_liveKitMintBody()), 201);
      });
      await expectLater(
        rest.createSession(const TwaiApiSessionRequest(avatarId: 'a')),
        throwsA(isA<TwaiApiTransportRetiredException>()),
      );
    });

    test(
        'TwaiApiChatSession.connect surfaces it as ChatSessionConnectException',
        () async {
      final rest = _client((_) async => http.Response(
          _envelope('invalid_request', 'transport_retired', 'retired'), 410));
      final session = TwaiApiChatSession(restClient: rest);
      try {
        await session.connect(const Avatar(id: 'avt_1'));
        fail('expected throw');
      } on ChatSessionConnectException catch (e) {
        expect(e.cause, isA<TwaiApiTransportRetiredException>());
      }
    });
  });

  group('deprecated MSE control routes on a LiveKit session', () {
    test('speak → 409 not_available_on_livekit', () async {
      final rest = _client((_) async => http.Response(
          _envelope('invalid_request', 'not_available_on_livekit',
              '/speak is not available on LiveKit sessions.'),
          409));
      await expectLater(rest.speak('ses_lk1', 'hi'),
          throwsA(isA<TwaiApiNotAvailableOnLiveKitException>()));
    });

    test('interrupt → 409 not_available_on_livekit', () async {
      final rest = _client((_) async => http.Response(
          _envelope('invalid_request', 'not_available_on_livekit', 'm'), 409));
      await expectLater(rest.interrupt('ses_lk1'),
          throwsA(isA<TwaiApiNotAvailableOnLiveKitException>()));
    });
  });
}
