// Player v165 parity: retryAfterS, the player's own checks run in the app,
// error and end constants, and the session ledger.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twai_avatar_sdk_player_view/twai_avatar_sdk_player_view.dart';

const look = TwaiPartnerLook(
  id: 'gen-abcdefghijklmnopqrstuvwxyz',
  name: 'Kara',
  idleUrl: 'https://cdn.example.com/idle.mp4',
);
const session = TwaiPlayerSession(sessionKey: 'dev1:E-1:run1', context: 'product A', opener: 'Hi');
const ready = {'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['card', 'theme', 'prompt', 'tools', 'chipInset']};

class Rig {
  final sent = <Map<String, Object?>>[];
  final events = <TwaiPlayerEvent>[];
  final ended = <(String, String)>[];
  var n = 0;
  Future<TwaiPlayerMint> Function()? mint;
  late final PartnerHost host = PartnerHost(
    send: sent.add,
    mint: () => (mint ?? _next)(),
    onEvent: events.add,
    onEndSession: (m, why) => ended.add((m.room, why)),
  );

  Future<TwaiPlayerMint> _next() async {
    n++;
    return TwaiPlayerMint(livekitUrl: 'wss://lk.example.com', token: 't$n', room: 'room-$n', sessionId: 'sid-$n');
  }

  List<TwaiPlayerError> get errors => events.whereType<TwaiPlayerError>().toList();
}

/// Local refusals are reported in a microtask (never during a build).
Future<void> settle() => Future<void>.delayed(Duration.zero);

TwaiHostTool tool(String name, {String description = 'Does it.', List<TwaiToolParam> parameters = const []}) =>
    TwaiHostTool(name: name, description: description, parameters: parameters);

void main() {
  group('retryAfterS', () {
    test('a refused mint forwards retryAfterS', () async {
      final r = Rig()..mint = () async => throw const TwaiMintRefused(503, 'busy', 12);
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'r1'});
      expect(r.sent.single, {
        'type': 'TWAI_MINT_RESULT', 'v': 1, 'requestId': 'r1', 'status': 503, 'error': 'busy', 'retryAfterS': 12,
      });
    });

    test('over an hour is capped at the player limit; zero or less is left out', () async {
      final r = Rig()..mint = () async => throw const TwaiMintRefused(429, '', 99999);
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'r1'});
      expect(r.sent.last['retryAfterS'], kTwaiMaxRetryAfterS);
      r.mint = () async => throw const TwaiMintRefused(429, '', 0);
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'r2'});
      expect(r.sent.last.containsKey('retryAfterS'), isFalse);
    });

    test('fromHttp reads Retry-After for 429 and 503 only', () {
      expect(TwaiMintRefused.fromHttp(503, retryAfter: '7').retryAfterS, 7);
      expect(TwaiMintRefused.fromHttp(429, retryAfter: ' 2.5 ').retryAfterS, 2.5);
      expect(TwaiMintRefused.fromHttp(500, retryAfter: '7').retryAfterS, isNull);
      expect(TwaiMintRefused.fromHttp(503).retryAfterS, isNull);
    });

    test('Retry-After as seconds or an HTTP date', () {
      final now = DateTime.utc(2026, 12, 24, 12);
      expect(twaiParseRetryAfter('120'), 120);
      expect(twaiParseRetryAfter('Thu, 24 Dec 2026 12:00:30 GMT', now: now), 30);
      expect(twaiParseRetryAfter('Thu, 24 Dec 2026 11:00:00 GMT', now: now), isNull, reason: 'in the past');
      for (final bad in [null, '', '-3', 'soon', 'NaN']) {
        expect(twaiParseRetryAfter(bad), isNull, reason: '$bad');
      }
    });
  });

  group('tools are checked as the player checks them', () {
    final cases = <String, List<TwaiHostTool>>{
      'more than 8 tools': [for (var i = 0; i < 9; i++) tool('host_tool_$i')],
      'a name without host_': [tool('add_to_cart')],
      'a name with capitals': [tool('host_AddToCart')],
      'a name over 40 characters': [tool('host_${'a' * 36}')],
      'the same name twice': [tool('host_add'), tool('host_add')],
      'an empty description': [tool('host_add', description: '  ')],
      'a description over 300': [tool('host_add', description: 'd' * 301)],
      'more than 4 parameters': [
        tool('host_add', parameters: [for (final p in ['a', 'b', 'c', 'd', 'e']) TwaiToolParam.string(p)]),
      ],
      'a bad parameter name': [tool('host_add', parameters: [const TwaiToolParam.string('Sku')])],
      'a parameter twice': [tool('host_add', parameters: [const TwaiToolParam.string('sku'), const TwaiToolParam.integer('sku')])],
      'a parameter description over 200': [tool('host_add', parameters: [TwaiToolParam.string('sku', description: 'd' * 201)])],
      'an empty enum': [tool('host_add', parameters: [const TwaiToolParam.string('sku', enumValues: [])])],
      'more than 40 enum values': [
        tool('host_add', parameters: [TwaiToolParam.string('sku', enumValues: [for (var i = 0; i < 41; i++) 'E-$i'])]),
      ],
      'an enum value with a bad character': [tool('host_add', parameters: [const TwaiToolParam.string('sku', enumValues: ['E-1', 'x<y'])])],
    };
    cases.forEach((what, tools) {
      test('refused: $what', () => expect(twaiToolsProblem(tools), isNotNull));
    });

    test('a valid list at the limits passes', () {
      final tools = [
        for (var i = 0; i < 8; i++)
          tool('host_t$i', description: 'd' * 300, parameters: [
            TwaiToolParam.string('sku', description: 'd' * 200, enumValues: [for (var j = 0; j < 40; j++) 'E-$j : a/b.c']),
            const TwaiToolParam.integer('qty', minimum: 1, maximum: 9),
            const TwaiToolParam.string('c'),
            const TwaiToolParam.string('d'),
          ]),
      ];
      expect(twaiToolsProblem(tools), isNull);
      expect(twaiToolsProblem([tool('host_${'a' * 35}')]), isNull, reason: '40 characters is the longest name');
    });

    test('a refused list is not sent: the player is cleared and the app told', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: true, tools: [tool('host_add')]);
      await r.host.onPlayerMessage(ready);
      expect(r.sent.where((m) => m['type'] == 'TWAI_TOOLS').single['tools'], isNotNull);
      r.sent.clear();
      r.host.configure(look: look, session: session, autostart: true, tools: [tool('add')]);
      expect(r.sent.single, {'type': 'TWAI_TOOLS', 'v': 1, 'tools': null});
      await settle();
      final e = r.errors.single;
      expect(e.local, isTrue);
      expect(e.toolsRefused, isTrue);
      expect(e.reason, TwaiErrorReason.invalidMessage);
      expect(e.detail, contains('host_'));
      // The same bad list again is neither resent nor reported again.
      r.host.configure(look: look, session: session, autostart: true, tools: [tool('add')]);
      await settle();
      expect(r.sent, hasLength(1));
      expect(r.errors, hasLength(1));
    });

    test('a tool call is dropped while the list is refused', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: true, tools: [tool('host_add'), tool('host_add')]);
      await r.host.onPlayerMessage(ready);
      await r.host.onPlayerMessage({'type': 'TWAI_TOOL_CALL', 'v': 1, 'name': 'host_add', 'args': {}});
      expect(r.events.whereType<TwaiToolCall>(), isEmpty);
    });

    test('a player TWAI_ERROR for tools sets toolsRefused, not local', () async {
      final r = Rig();
      await r.host.onPlayerMessage({'type': 'TWAI_ERROR', 'v': 1, 'reason': 'invalid_message', 'ref': 'TWAI_TOOLS'});
      final e = r.errors.single;
      expect(e.toolsRefused, isTrue);
      expect(e.local, isFalse);
    });
  });

  group('card, avatar and text checks', () {
    test('a card with a bad action id is refused and the old card taken down', () async {
      final r = Rig();
      const good = TwaiCard(id: 'E-1', title: 'Lock', action: TwaiCardAction(id: 'add', label: 'Add'));
      r.host.configure(look: look, session: session, autostart: false, card: good);
      await r.host.onPlayerMessage(ready);
      r.sent.clear();
      const bad = TwaiCard(id: 'E-1', title: 'Lock', action: TwaiCardAction(id: 'add to cart', label: 'Add'));
      r.host.configure(look: look, session: session, autostart: false, card: bad);
      expect(r.sent.single, {'type': 'TWAI_CARD', 'v': 1, 'card': null});
      await settle();
      expect(r.errors.single.cardRefused, isTrue);
      expect(r.errors.single.local, isTrue);
    });

    test('card checks: id, title, action id and label', () {
      expect(twaiCardProblem(const TwaiCard(id: '', title: 't')), isNotNull);
      expect(twaiCardProblem(const TwaiCard(id: 'x', title: '  ')), isNotNull);
      expect(twaiCardProblem(TwaiCard(id: 'x', title: 't', action: TwaiCardAction(id: 'a' * 41, label: 'Go'))), isNotNull);
      expect(twaiCardProblem(const TwaiCard(id: 'x', title: 't', action: TwaiCardAction(id: 'go', label: ' '))), isNotNull);
      expect(twaiCardProblem(const TwaiCard(id: 'x', title: 't', action: TwaiCardAction(id: 'a_b-C9', label: 'Go'))), isNull);
    });

    test('a localhost http image passes in development, as in the player', () {
      expect(const TwaiCard(id: 'x', title: 't', imageUrl: 'http://localhost:8080/a.jpg').toJson()['imageUrl'], isNotNull);
      expect(const TwaiCard(id: 'x', title: 't', imageUrl: 'http://cdn.example.com/a.jpg').toJson()['imageUrl'], isNull);
    });

    test('a bad look or session key is refused before it is sent, once', () async {
      final r = Rig();
      const badLook = TwaiPartnerLook(id: 'x', name: 'Kara', idleUrl: 'https://cdn.example.com/idle.mp4');
      r.host.configure(look: badLook, session: session, autostart: false);
      await r.host.onPlayerMessage(ready);
      expect(r.sent.where((m) => m['type'] == 'TWAI_PARTNER_AVATAR'), isEmpty);
      r.host.configure(look: badLook, session: session, autostart: false);
      await settle();
      expect(r.errors.single.avatarRefused, isTrue);
      expect(twaiLookProblem(look, 'k' * 201), contains('sessionKey'));
      expect(twaiLookProblem(look, ''), contains('sessionKey'));
      expect(twaiLookProblem(const TwaiPartnerLook(id: 'gen-1', name: 'K', idleUrl: 'http://cdn.example.com/i.mp4'), 'k'), contains('idleUrl'));
      expect(twaiLookProblem(TwaiPartnerLook(id: 'gen-1', name: 'n' * 81, idleUrl: 'https://cdn.example.com/i.mp4'), 'k'), contains('name'));
      expect(twaiLookProblem(look, 'k'), isNull);
    });

    test('a long context is cut to 3,600 and reported as context_truncated', () async {
      final r = Rig();
      final long = TwaiPlayerSession(sessionKey: 'k1', context: 'c' * 5000);
      r.host.configure(look: look, session: long, autostart: false);
      await r.host.onPlayerMessage(ready);
      expect((r.sent.first['context'] as String).length, kTwaiMaxContextChars);
      await settle();
      expect(r.errors.single.reason, TwaiErrorReason.contextTruncated);
      expect(r.errors.single.ref, 'TWAI_PARTNER_AVATAR');
      r.host.configure(look: look, session: TwaiPlayerSession(sessionKey: 'k1', context: 'd' * 4000), autostart: false);
      expect(r.sent.last['type'], 'TWAI_CONTEXT');
      expect((r.sent.last['context'] as String).length, kTwaiMaxContextChars);
    });

    test('a long opener is cut to 500 (the player would refuse the whole handoff)', () async {
      final r = Rig();
      r.host.configure(look: look, session: TwaiPlayerSession(sessionKey: 'k1', opener: 'o' * 900), autostart: false);
      await r.host.onPlayerMessage(ready);
      expect((r.sent.first['opener'] as String).length, kTwaiMaxOpenerChars);
    });

    test('cuts never split a surrogate pair', () async {
      expect(twaiSafeSlice('${'a' * 4}\u{1F600}', 5), 'aaaa');
      final r = Rig();
      await r.host.onPlayerMessage(ready);
      r.host.sendText('${'a' * 999}\u{1F600}');
      expect((r.sent.last['text'] as String).length, 999);
    });
  });

  test('error reasons and end causes match the player', () {
    expect(TwaiErrorReason.all, {'invalid_message', 'context_truncated', 'connect_failed', 'mint_failed'});
    expect(TwaiEndCause.all, {'agent-ended', 'transport-ended', 'ended'});
  });

  group('session ledger', () {
    test('a new mint ends the rooms before it, after it succeeds', () async {
      final r = Rig();
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'a'});
      expect(r.ended, isEmpty);
      expect(r.host.openSessions.single.sessionId, 'sid-1');
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'b'});
      expect(r.ended, [('room-1', TwaiEndReason.remint)]);
      expect(r.host.openSessions.single.room, 'room-2');
    });

    test('a failed mint ends nothing', () async {
      final r = Rig();
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'a'});
      r.mint = () async => throw const TwaiMintRefused(429);
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'b'});
      expect(r.ended, isEmpty);
      expect(r.host.openSessions, hasLength(1));
    });

    test('endSessions ends every open room once, and a throwing callback is harmless', () async {
      final r = Rig();
      await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'a'});
      r.host.endSessions(TwaiEndReason.background);
      r.host.endSessions(TwaiEndReason.background);
      expect(r.ended, [('room-1', TwaiEndReason.background)]);
      final h = PartnerHost(
        send: (_) {},
        mint: () async => const TwaiPlayerMint(livekitUrl: 'wss://x', token: 't', room: 'r'),
        onEndSession: (_, __) => throw StateError('offline'),
      );
      await h.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'a'});
      h.endSessions(TwaiEndReason.app);
      expect(h.openSessions, isEmpty);
    });
  });

  group('web helpers, off the web', () {
    testWidgets('TwaiTapThrough returns its child off the web', (tester) async {
      await tester.pumpWidget(const Directionality(
        textDirection: TextDirection.ltr,
        child: TwaiTapThrough(child: Text('cart')),
      ));
      expect(find.text('cart'), findsOneWidget);
    });

    test('sound may start without a tap off the web', () async {
      expect(await twaiSoundAllowedWithoutTap(), isTrue);
      await twaiWhenSoundAllowed();
    });
  });
}
