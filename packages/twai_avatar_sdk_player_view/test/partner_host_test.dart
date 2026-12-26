import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:twai_avatar_sdk_player_view/twai_avatar_sdk_player_view.dart';

const look = TwaiPartnerLook(
  id: 'gen-abcdefghijklmnopqrstuvwxyz',
  name: 'Kara',
  idleUrl: 'https://cdn.example.com/idle.mp4',
  posterUrl: 'https://cdn.example.com/poster.jpg',
);
const session = TwaiPlayerSession(sessionKey: 'dev1:E-1:run1', context: 'product A', opener: 'Hi');

class Rig {
  final sent = <Map<String, Object?>>[];
  final events = <TwaiPlayerEvent>[];
  Future<TwaiPlayerMint> Function() mint =
      () async => const TwaiPlayerMint(livekitUrl: 'wss://lk.example.com', token: 'tok', room: 'ppstg-x-1');
  late final PartnerHost host = PartnerHost(send: sent.add, mint: () => mint(), onEvent: events.add);
}

void main() {
  test('sends nothing until the player says it is ready, then the avatar', () async {
    final r = Rig();
    r.host.configure(look: look, session: session, autostart: true);
    expect(r.sent, isEmpty);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1});
    expect(r.sent, hasLength(1));
    expect(r.sent.single, {
      'type': 'TWAI_PARTNER_AVATAR',
      'v': 1,
      'avatar': look.toJson(),
      'sessionKey': 'dev1:E-1:run1',
      'context': 'product A',
      'opener': 'Hi',
      'autostart': true,
    });
    expect(r.events.single, isA<TwaiPlayerLoaded>());
  });

  test('accepts the JSON string a native channel delivers', () async {
    final r = Rig();
    r.host.configure(look: look, session: session, autostart: true);
    await r.host.onPlayerMessage(jsonEncode({'type': 'TWAI_PARTNER_READY', 'v': 1}));
    expect(r.sent.single['type'], 'TWAI_PARTNER_AVATAR');
  });

  test('answers a mint request with the token, matched by request id', () async {
    final r = Rig();
    await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'req-7'});
    expect(r.sent.single, {
      'type': 'TWAI_MINT_RESULT',
      'v': 1,
      'requestId': 'req-7',
      'livekitUrl': 'wss://lk.example.com',
      'token': 'tok',
      'room': 'ppstg-x-1',
    });
  });

  test('a refused mint passes its status through', () async {
    final r = Rig()..mint = () async => throw const TwaiMintRefused(429, 'cap');
    await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'r1'});
    expect(r.sent.single, {'type': 'TWAI_MINT_RESULT', 'v': 1, 'requestId': 'r1', 'status': 429, 'error': 'cap'});
    expect((r.events.single as TwaiMintFailed).status, 429);
  });

  test('any other mint failure is a 502 without leaking the error text', () async {
    final r = Rig()..mint = () async => throw StateError('secret detail');
    await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'r1'});
    expect(r.sent.single['status'], 502);
    expect(r.sent.single['error'], 'mint failed');
  });

  test('ignores a mint request without a usable id', () async {
    final r = Rig();
    await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1});
    await r.host.onPlayerMessage({'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'x' * 101});
    expect(r.sent, isEmpty);
  });

  test('same session, new context: only a context update, the room stays', () async {
    final r = Rig();
    r.host.configure(look: look, session: session, autostart: false);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1});
    r.sent.clear();
    r.host.configure(
      look: look,
      session: const TwaiPlayerSession(sessionKey: 'dev1:E-1:run1', context: 'product A, updated', opener: 'Hi'),
      autostart: false,
    );
    expect(r.sent, [
      {'type': 'TWAI_CONTEXT', 'v': 1, 'context': 'product A, updated'},
    ]);
  });

  test('same session, new opener: the avatar again on the same key (a refresh, not a new room)', () async {
    // A shopper who switches products before tapping start must hear the
    // opener for the product on screen, not the first one.
    final r = Rig();
    r.host.configure(look: look, session: session, autostart: false);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1});
    r.sent.clear();
    r.host.configure(
      look: look,
      session: const TwaiPlayerSession(sessionKey: 'dev1:E-1:run1', context: 'product B', opener: 'Tell me about B'),
      autostart: false,
    );
    expect(r.sent.single['type'], 'TWAI_PARTNER_AVATAR');
    expect(r.sent.single['sessionKey'], 'dev1:E-1:run1');
    expect(r.sent.single['context'], 'product B');
    expect(r.sent.single['opener'], 'Tell me about B');
  });

  test('a rebuild with nothing changed sends nothing', () async {
    final r = Rig();
    r.host.configure(look: look, session: session, autostart: false);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1});
    r.sent.clear();
    r.host.configure(look: look, session: session, autostart: false);
    expect(r.sent, isEmpty);
  });

  test('a new session key is a new avatar handoff (new room)', () async {
    final r = Rig();
    r.host.configure(look: look, session: session, autostart: false);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1});
    r.sent.clear();
    r.host.configure(
      look: look,
      session: const TwaiPlayerSession(sessionKey: 'dev1:E-2:run1', context: 'product B'),
      autostart: false,
    );
    expect(r.sent.single['type'], 'TWAI_PARTNER_AVATAR');
    expect(r.sent.single['sessionKey'], 'dev1:E-2:run1');
  });

  test('reports room ready, turn done and ended', () async {
    final r = Rig();
    await r.host.onPlayerMessage({'type': 'TWAI_ROOM_READY', 'v': 1, 'room': 'ppstg-x-1'});
    await r.host.onPlayerMessage({'type': 'TWAI_TURN_DONE', 'v': 1});
    await r.host.onPlayerMessage({'type': 'TWAI_ENDED', 'v': 1, 'cause': 'agent-ended'});
    expect((r.events[0] as TwaiRoomReady).room, 'ppstg-x-1');
    expect(r.events[1], isA<TwaiTurnDone>());
    expect((r.events[2] as TwaiSessionEnded).cause, 'agent-ended');
  });

  test('sendText: only once the player is ready, trimmed and bounded', () async {
    final r = Rig();
    expect(r.host.sendText('hello'), isFalse);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1});
    r.sent.clear();
    expect(r.host.sendText('   '), isFalse);
    expect(r.host.sendText('  is it waterproof?  '), isTrue);
    expect(r.sent.single, {'type': 'TWAI_SEND', 'v': 1, 'text': 'is it waterproof?'});
    r.host.sendText('x' * 1500);
    expect((r.sent.last['text'] as String).length, 1000);
  });

  test('prompt: only to a player with the prompt cap, trimmed and capped at 500', () async {
    final r = Rig();
    expect(r.host.prompt('introduce it'), isFalse);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['card']});
    r.sent.clear();
    expect(r.host.prompt('introduce it'), isFalse, reason: 'an older player would refuse it');
    expect(r.sent, isEmpty);
    await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['card', 'prompt']});
    r.sent.clear();
    expect(r.host.prompt('   '), isFalse);
    expect(r.host.prompt('  introduce the fryer  '), isTrue);
    expect(r.sent.single, {'type': 'TWAI_PROMPT', 'v': 1, 'text': 'introduce the fryer'});
    r.host.prompt('x' * 900);
    expect((r.sent.last['text'] as String).length, 500);
  });

  group('host tools', () {
    const tools = [
      TwaiHostTool(name: 'host_add_to_cart', description: 'Add to cart.', parameters: [
        TwaiToolParam.string('sku', enumValues: ['E-1', 'E-2']),
        TwaiToolParam.integer('quantity', required: false, minimum: 1, maximum: 9),
      ]),
    ];

    test('sent only to a player with cap tools, again after READY, once per change', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: true, tools: tools);
      await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['card']});
      expect(r.sent.where((m) => m['type'] == 'TWAI_TOOLS'), isEmpty);
      await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['card', 'tools']});
      final sent = r.sent.where((m) => m['type'] == 'TWAI_TOOLS').toList();
      expect(sent, hasLength(1));
      expect((sent.single['tools'] as List).single['parameters'][0]['enum'], ['E-1', 'E-2']);
      r.sent.clear();
      r.host.configure(look: look, session: session, autostart: true, tools: tools);
      expect(r.sent.where((m) => m['type'] == 'TWAI_TOOLS'), isEmpty);
      r.host.configure(look: look, session: session, autostart: true);
      expect(r.sent.where((m) => m['type'] == 'TWAI_TOOLS').single['tools'], isNull);
    });

    test('a tool call becomes TwaiToolCall, only for a declared tool, with plain args', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: true, tools: tools);
      await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['tools']});
      r.events.clear();
      await r.host.onPlayerMessage({'type': 'TWAI_TOOL_CALL', 'v': 1, 'name': 'host_add_to_cart', 'args': {'sku': 'E-2', 'quantity': 3, 'x': [1]}});
      await r.host.onPlayerMessage({'type': 'TWAI_TOOL_CALL', 'v': 1, 'name': 'host_wipe', 'args': {}});
      final call = r.events.single as TwaiToolCall;
      expect(call.name, 'host_add_to_cart');
      expect(call.str('sku'), 'E-2');
      expect(call.integer('quantity'), 3);
      expect(call.args.containsKey('x'), isFalse);
    });
  });

  test('junk is ignored', () async {
    final r = Rig();
    for (final junk in [null, 42, '{broken', {'type': 'GEN_AVATAR'}, 'x' * 70000]) {
      await r.host.onPlayerMessage(junk);
    }
    expect(r.sent, isEmpty);
    expect(r.events, isEmpty);
  });

  group('card, theme and capabilities', () {
    const card = TwaiCard(
      id: 'E-319761',
      title: 'Airbolt Smart Lock (2-pack)',
      price: r'$74.99',
      compareAt: r'$149.98',
      action: TwaiCardAction(id: 'add', label: 'Add to cart'),
    );
    const theme = TwaiPlayerTheme(accent: '#c04a2e');
    const ready = {'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['card', 'theme']};

    test('a capable player gets the avatar with the theme, then the card', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: false, theme: theme, card: card);
      await r.host.onPlayerMessage(ready);
      expect(r.sent.map((m) => m['type']), ['TWAI_PARTNER_AVATAR', 'TWAI_CARD']);
      expect(r.sent.first['theme'], {'accent': '#c04a2e'});
      expect(r.sent.last['card'], card.toJson());
      final loaded = r.events.single as TwaiPlayerLoaded;
      expect(loaded.supportsCard, isTrue);
      expect(r.host.capabilities, {'card', 'theme'});
    });

    test('a top inset rides the avatar, and a change reaches a chipInset player in the same room', () async {
      final r = Rig();
      const bar = TwaiPlayerTheme(accent: '#d4af37', topInset: 102.6);
      r.host.configure(look: look, session: session, autostart: false, theme: bar);
      await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': ['theme', 'chipInset']});
      expect(r.sent.single['theme'], {'accent': '#d4af37', 'topInset': 103});
      r.sent.clear();
      r.host.configure(look: look, session: session, autostart: false, theme: bar);
      expect(r.sent, isEmpty);
      r.host.configure(look: look, session: session, autostart: false,
          theme: const TwaiPlayerTheme(accent: '#d4af37'));
      expect(r.sent.single, {'type': 'TWAI_THEME', 'v': 1, 'theme': {'accent': '#d4af37'}});
    });

    test('an older player never gets TWAI_THEME', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: false, theme: const TwaiPlayerTheme(topInset: 90));
      await r.host.onPlayerMessage(ready);
      r.sent.clear();
      r.host.configure(look: look, session: session, autostart: false, theme: const TwaiPlayerTheme());
      expect(r.sent, isEmpty);
    });

    test('an older player (no caps) never gets a card, and says so', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: false, card: card);
      await r.host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1});
      expect(r.sent.map((m) => m['type']), ['TWAI_PARTNER_AVATAR']);
      expect((r.events.single as TwaiPlayerLoaded).supportsCard, isFalse);
    });

    test('a changed card is resent in the same room; an unchanged one is not', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: false, card: card);
      await r.host.onPlayerMessage(ready);
      r.sent.clear();
      r.host.configure(look: look, session: session, autostart: false, card: card);
      expect(r.sent, isEmpty);
      const added = TwaiCard(id: 'E-319761', title: 'Airbolt Smart Lock (2-pack)',
          action: TwaiCardAction(id: 'add', label: 'Add another'));
      r.host.configure(look: look, session: session, autostart: false, card: added);
      expect(r.sent.single['type'], 'TWAI_CARD');
      r.host.configure(look: look, session: session, autostart: false);
      expect(r.sent.last, {'type': 'TWAI_CARD', 'v': 1, 'card': null});
    });

    test('a reloaded player gets the card again', () async {
      final r = Rig();
      r.host.configure(look: look, session: session, autostart: false, card: card);
      await r.host.onPlayerMessage(ready);
      await r.host.onPlayerMessage(ready);
      expect(r.sent.where((m) => m['type'] == 'TWAI_CARD'), hasLength(2));
    });

    test('the action press becomes an event; malformed ones are dropped', () async {
      final r = Rig();
      await r.host.onPlayerMessage({'type': 'TWAI_ACTION', 'v': 1, 'cardId': 'E-319761', 'actionId': 'add'});
      await r.host.onPlayerMessage({'type': 'TWAI_ACTION', 'v': 1, 'cardId': 7, 'actionId': 'add'});
      await r.host.onPlayerMessage({'type': 'TWAI_ACTION', 'v': 1, 'cardId': 'x', 'actionId': ''});
      final e = r.events.single as TwaiCardActionPressed;
      expect(e.cardId, 'E-319761');
      expect(e.actionId, 'add');
    });

    test('a refused card comes back as an error event the app can act on', () async {
      final r = Rig();
      await r.host.onPlayerMessage({'type': 'TWAI_ERROR', 'v': 1, 'reason': 'invalid_message', 'ref': 'TWAI_CARD'});
      await r.host.onPlayerMessage({'type': 'TWAI_ERROR', 'v': 1, 'reason': 42});
      final e = r.events.single as TwaiPlayerError;
      expect(e.cardRefused, isTrue);
      expect(e.reason, 'invalid_message');
    });

    test('an id over 80 characters is cut plainly, never with an ellipsis', () {
      final j = TwaiCard(id: 'x' * 90, title: 't').toJson();
      expect(j['id'], 'x' * 80);
    });

    test('the card is cut to the player limits before it leaves the app', () {
      final long = TwaiCard(
        id: 'x',
        title: 'T' * 200,
        imageUrl: 'http://insecure.example.com/a.jpg',
        details: ['a', ' ', 'b', 'c', 'd', 'e', 'f'],
        action: const TwaiCardAction(id: 'add', label: 'A very long label for a button'),
      ).toJson();
      expect((long['title'] as String).length, 120);
      expect(long.containsKey('imageUrl'), isFalse);
      expect(long['details'], ['a', 'b', 'c', 'd', 'e']);
      expect(((long['action'] as Map)['label'] as String).length, 24);
    });
  });
}
