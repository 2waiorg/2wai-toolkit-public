// TwaiPlayerController.close() and reload(): the player is unloaded and the
// host forgets it, so the controller stops reporting ready. Driven through
// the real TwaiPlayerView with a stand-in for the iframe or WebView.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twai_avatar_sdk_player_view/src/player_page.dart';
import 'package:twai_avatar_sdk_player_view/src/player_view.dart' show debugPlayerPlatformView;
import 'package:twai_avatar_sdk_player_view/twai_avatar_sdk_player_view.dart';

const look = TwaiPartnerLook(id: 'gen-abcdefghijklmnopqrstuvwxyz', name: 'Kara', idleUrl: 'https://cdn.example.com/idle.mp4');
const session = TwaiPlayerSession(sessionKey: 'dev1:E-1:run1', context: 'product A');
const card = TwaiCard(id: 'E-1', title: 'Lock', price: r'$74.99', action: TwaiCardAction(id: 'add', label: 'Add to cart'));
const tools = [TwaiHostTool(name: 'host_add_to_cart', description: 'Add the item to the cart.')];
const ready = {
  'type': 'TWAI_PARTNER_READY',
  'v': 1,
  'caps': ['card', 'prompt', 'tools'],
};

class FakePage {
  final sent = <Map<String, Object?>>[];
  final calls = <String>[];
  void Function(Object? raw)? deliver;

  Widget build({
    required String playerUrl,
    required void Function(PartnerSend send) onSendReady,
    required void Function(Object? raw) onMessage,
    required void Function(PlayerPageControl page) onPageControl,
  }) {
    if (deliver == null) {
      deliver = onMessage;
      onSendReady(sent.add);
      onPageControl(PlayerPageControl(unload: () => calls.add('unload'), reload: () => calls.add('reload')));
    }
    return const SizedBox();
  }

  List<Object?> get types => [for (final m in sent) m['type']];
}

void main() {
  late FakePage page;
  late TwaiPlayerController controller;
  late List<List<String?>> ended;
  late int mints;

  setUp(() {
    page = FakePage();
    controller = TwaiPlayerController();
    ended = [];
    mints = 0;
    debugPlayerPlatformView = page.build;
  });
  tearDown(() => debugPlayerPlatformView = null);

  Future<void> pump(WidgetTester tester, {TwaiPlayerSession s = session}) => tester.pumpWidget(TwaiPlayerView(
        look: look,
        session: s,
        card: card,
        tools: tools,
        controller: controller,
        mint: () async {
          mints++;
          return TwaiPlayerMint(livekitUrl: 'wss://lk', token: 't$mints', room: 'room-$mints', sessionId: 'sid-$mints');
        },
        onEndSession: (m, why) => ended.add([m.sessionId, why]),
      ));

  Future<void> deliver(WidgetTester tester, Map<String, Object?> msg) async {
    page.deliver!(msg);
    await tester.pump();
  }

  testWidgets('close unloads the page, ends what is open and stops reporting ready', (tester) async {
    await pump(tester);
    await deliver(tester, ready);
    await deliver(tester, {'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'a'});
    expect(controller.isReady, isTrue);
    expect(controller.readiness.value, isTrue);

    controller.close();
    await tester.pump();
    expect(page.calls, ['unload']);
    expect(ended, [
      ['sid-1', TwaiEndReason.close],
    ]);
    expect(controller.openSessions, isEmpty);
    expect(controller.isReady, isFalse);
    expect(controller.readiness.value, isFalse);
    expect(controller.capabilities, isEmpty);
    page.sent.clear();
    expect(controller.sendText('hello'), isFalse);
    expect(controller.prompt('introduce it'), isFalse);
    expect(page.sent, isEmpty);

    // A second close does nothing more.
    controller.close();
    expect(page.calls, ['unload']);
  });

  testWidgets('messages still in flight from the closed page are dropped', (tester) async {
    await pump(tester);
    await deliver(tester, ready);
    controller.close();
    page.sent.clear();
    await deliver(tester, ready);
    await deliver(tester, {'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'late'});
    expect(controller.isReady, isFalse);
    expect(page.sent, isEmpty);
    expect(mints, 0);
  });

  testWidgets('reload loads the player again, and READY gets everything again', (tester) async {
    await pump(tester);
    await deliver(tester, ready);
    controller.close();
    // A new conversation for the reopened player; nothing reaches the closed page.
    page.sent.clear();
    await pump(tester, s: const TwaiPlayerSession(sessionKey: 'dev1:E-1:run2', context: 'product A'));
    expect(page.sent, isEmpty);

    controller.reload();
    await tester.pump();
    expect(page.calls, ['unload', 'reload']);
    expect(controller.isReady, isFalse, reason: 'not until the new page says READY');

    await deliver(tester, ready);
    expect(page.types, ['TWAI_PARTNER_AVATAR', 'TWAI_CARD', 'TWAI_TOOLS']);
    expect(page.sent.first['sessionKey'], 'dev1:E-1:run2');
    expect(controller.isReady, isTrue);
    expect(controller.readiness.value, isTrue);
    expect(controller.sendText('hello'), isTrue);
  });

  testWidgets('endSessions ends the rooms but leaves the player up', (tester) async {
    await pump(tester);
    await deliver(tester, ready);
    await deliver(tester, {'type': 'TWAI_MINT_REQUEST', 'v': 1, 'requestId': 'a'});
    controller.endSessions();
    expect(ended, [
      ['sid-1', TwaiEndReason.app],
    ]);
    expect(page.calls, isEmpty);
    expect(controller.isReady, isTrue);
  });

  test('PartnerHost.reset forgets the player but keeps what the app configured', () async {
    final sent = <Map<String, Object?>>[];
    final host = PartnerHost(send: sent.add, mint: () async => const TwaiPlayerMint(livekitUrl: 'wss://lk', token: 't', room: 'r'));
    host.configure(look: look, session: session, autostart: true, card: card, tools: tools);
    await host.onPlayerMessage(ready);
    expect(host.playerReady, isTrue);
    host.reset();
    sent.clear();
    expect(host.playerReady, isFalse);
    expect(host.capabilities, isEmpty);
    expect(host.sendText('hi'), isFalse);
    expect(host.prompt('hi'), isFalse);
    host.configure(look: look, session: const TwaiPlayerSession(sessionKey: 'k2'), autostart: true, card: card, tools: tools);
    expect(sent, isEmpty);
    await host.onPlayerMessage(ready);
    expect([for (final m in sent) m['type']], ['TWAI_PARTNER_AVATAR', 'TWAI_CARD', 'TWAI_TOOLS']);
    expect(sent.first['sessionKey'], 'k2');
  });
}
