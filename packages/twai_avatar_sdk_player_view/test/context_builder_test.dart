// TwaiContextBuilder: the shape and wording of twai_home_shopping's
// product_context.dart, and its cutting order.
import 'package:flutter_test/flutter_test.dart';
import 'package:twai_avatar_sdk_player_view/twai_avatar_sdk_player_view.dart';

TwaiContextBuilder shop({int budget = 3500}) =>
    TwaiContextBuilder(header: '[PRODUCT ON SCREEN]', audience: 'shopper', budget: budget)
      ..onScreen('Lamp', id: 'E-1', idLabel: 'SKU');

List<TwaiContextItem> show(int n, {String name = 'Lamp'}) =>
    [for (var i = 0; i < n; i++) TwaiContextItem('E-$i', '$name $i', detail: '\$75.00')];

void main() {
  group('shape and wording', () {
    test('header, then what is on screen', () {
      final c = shop().build();
      expect(c.split('\n').take(2), ['[PRODUCT ON SCREEN]', 'The shopper is looking at: Lamp, SKU E-1.']);
    });

    test('default header and audience; no id', () {
      final c = (TwaiContextBuilder()..onScreen('Chapter 3')).build();
      expect(c, '[ON SCREEN]\nThe visitor is looking at: Chapter 3.');
    });

    test('nothing on screen: a plain line instead', () {
      final c = (TwaiContextBuilder()
            ..line("No product is on screen: the shopper is browsing today's show. Help them pick one."))
          .build();
      expect(c, contains('No product is on screen'));
      expect(c, isNot(contains('looking at')));
    });

    test('live screen and state lines', () {
      final c = (shop()
            ..screen("the menu of today's show is open over you and the Lamp card")
            ..state('Cart', ['2 × Lamp (E-1)'], note: r'subtotal $100.00'))
          .build();
      expect(c, contains("Their screen right now: the menu of today's show is open over you and the Lamp card. "
          'This is kept up to date; trust it over anything said earlier.'));
      expect(c, contains(r'Cart right now: 2 × Lamp (E-1) (subtotal $100.00).'));
    });

    test('an empty state says empty; a long one is counted', () {
      expect((shop()..state('Cart', const [])).build(), contains('Cart right now: empty.'));
      final long = (shop()..state('Cart', [for (var i = 0; i < 9; i++) 'item $i'])).build();
      expect(long, contains('item 5; and 3 more.'));
      expect(long, isNot(contains('item 6')));
    });

    test('with tools: call the tool, never claim an action; pick ids from the list', () {
      final c = (shop()
            ..actions(canAct: true, summary: 'Your host_ tools: add to or remove from the cart.')
            ..catalog("Today's show", show(2), idLabel: 'SKU', detailLabel: 'price'))
          .build();
      expect(c, contains('call the matching host_ tool, then say it is done in a few words'));
      expect(c, contains('Never say you did something you did not do with a tool.'));
      expect(c, contains('Pick SKUs only from the "Today\'s show" list.'));
      // The summary follows the catalog.
      expect(c.indexOf('Your host_ tools'), greaterThan(c.indexOf("Today's show (")));
    });

    test('without tools: she says which button to tap', () {
      final c = (shop()..actions(canAct: false, summary: 'ignored')).build();
      expect(c, contains("You cannot change anything in the shopper's app yourself."));
      expect(c, contains('Never say you did it.'));
      expect(c, isNot(contains('ignored')));
    });

    test('facts, approved claims, sections, in the order added', () {
      final c = (shop()
            ..fact("Today's special", r'$74.99, down from the retail price of $149.98')
            ..facts('Specs', ['5 qt', '', 'Two baskets'])
            ..approvedClaims(['Dishwasher-safe baskets'])
            ..section('[STEP 2 OF 5]', ['Measure twice.'])
            ..fact('Shipping', 'Free.'))
          .build();
      final lines = c.split('\n');
      expect(lines.sublist(2), [
        r"Today's special: $74.99, down from the retail price of $149.98.",
        'Specs: 5 qt; Two baskets.',
        'Approved claims: Dishwasher-safe baskets.',
        '[STEP 2 OF 5]',
        'Measure twice.',
        'Shipping: Free.',
      ]);
    });

    test('empty facts are left out', () {
      final c = (shop()
            ..fact('Shipping', ' ')
            ..facts('Specs', const [])
            ..approvedClaims(const []))
          .build();
      expect(c.split('\n'), hasLength(2));
    });

    test('earlier items, with the no-current-facts rule', () {
      final c = (shop()..earlier(['Lamp', 'Laptop'])).build();
      expect(c, contains('Earlier in this conversation they looked at: Lamp; Laptop. Talk about what is on screen '
          'now; you have no current facts for the earlier ones beyond what you already said.'));
      expect((shop()..earlier(const [])).build(), isNot(contains('Earlier')));
    });

    test('catalog line, with and without details', () {
      final c = (shop()..catalog("Today's show", show(2), idLabel: 'SKU', detailLabel: 'price')).build();
      expect(c, contains(r"Today's show (SKU: name, price): E-0: Lamp 0, $75.00; E-1: Lamp 1, $75.00."));
      final plain = (shop()..catalog('Chapters', const [TwaiContextItem('c1', 'Intro')])).build();
      expect(plain, contains('Chapters (id: name): c1: Intro.'));
      expect((shop()..catalog('Empty', const [])).build(), isNot(contains('Empty')));
    });

    test('the protected end, in order, closing rule last', () {
      final c = (shop()
            ..extra('Q: Clean? A: Dishwasher-safe.')
            ..alreadySaid('Hi, this is the Lamp.')
            ..neverSay(['a percentage of oil saved'])
            ..note('Checkout in this demo is a mock: no real payment is taken.')
            ..onlyTheseFacts(topic: 'product'))
          .build();
      final lines = c.split('\n');
      expect(lines.sublist(lines.length - 5), [
        'Q: Clean? A: Dishwasher-safe.',
        'You already greeted them and introduced what is on screen in a recorded clip, saying: '
            '"Hi, this is the Lamp." Don\'t greet them or introduce it again; wait for their question and answer it.',
        'Never say: a percentage of oil saved.',
        'Checkout in this demo is a mock: no real payment is taken.',
        'For product questions use only these facts. If something is not listed, say you do not have that detail.',
      ]);
    });

    test('closing rule without a topic', () {
      expect((shop()..onlyTheseFacts()).build(),
          endsWith('\nUse only these facts. If something is not listed, say you do not have that detail.'));
    });
  });

  group('budget', () {
    test('defaults to the player cap and never exceeds it', () {
      expect(TwaiContextBuilder().budget, kTwaiMaxContextChars);
      expect(TwaiContextBuilder(budget: 99999).budget, kTwaiMaxContextChars);
      final c = (TwaiContextBuilder()..line('x' * 5000)).build();
      expect(c.length, lessThanOrEqualTo(kTwaiMaxContextChars));
    });

    test('a short block keeps its extras and full names', () {
      final c = (shop()
            ..catalog("Today's show", [const TwaiContextItem('E-1', 'Big Bright Desk Lamp Deluxe', detail: r'$9')],
                idLabel: 'SKU', detailLabel: 'price')
            ..extra('Q: Clean? A: Dishwasher-safe.'))
          .build();
      expect(c, contains('Big Bright Desk Lamp Deluxe'));
      expect(c, contains('Q: Clean?'));
    });

    test('extras go first, from the end', () {
      final b = shop(budget: 280)
        ..extra('Q: one? A: ${'a' * 40}')
        ..extra('Q: two? A: ${'b' * 40}')
        ..extra('Q: three? A: ${'c' * 40}')
        ..onlyTheseFacts(topic: 'product');
      final c = b.build();
      expect(c.length, lessThanOrEqualTo(280));
      expect(c, contains('Q: two?'));
      expect(c, contains('Q: one?'));
      expect(c, isNot(contains('Q: three?')));
      expect(c, endsWith('say you do not have that detail.'));
    });

    test('then catalog names shorten to four words', () {
      final long = 'Extra Long Product Name With Many Words';
      final items = show(20, name: long);
      final full = (shop()..catalog("Today's show", items, idLabel: 'SKU', detailLabel: 'price')).build();
      final b = shop(budget: full.length - 1)
        ..earlier(['Lamp'])
        ..catalog("Today's show", items, idLabel: 'SKU', detailLabel: 'price')
        ..extra('Q: gone? A: yes.');
      final c = b.build();
      expect(c, isNot(contains('Q: gone?')));
      expect(c, contains("Today's show (SKU: short name, price): E-0: Extra Long Product Name, \$75.00;"));
    });

    test('then the earlier line goes, then the catalog keeps ids and details', () {
      final items = show(40, name: 'Extra Long Product Name With Many Words');
      final b = shop(budget: 900)
        ..earlier(['Lamp', 'Laptop'])
        ..catalog("Today's show", items, idLabel: 'SKU', detailLabel: 'price')
        ..onlyTheseFacts(topic: 'product');
      final c = b.build();
      expect(c.length, lessThanOrEqualTo(900));
      expect(c, isNot(contains('Earlier in this conversation')));
      expect(c, contains(r"Today's show (SKU, price; the names are on screen in the app): E-0 $75.00; E-1 $75.00"));
      expect(c, endsWith('say you do not have that detail.'));
    });

    test('ids-only catalog without details', () {
      final items = [for (var i = 0; i < 60; i++) TwaiContextItem('c$i', 'Chapter number $i of the long book')];
      final c = (TwaiContextBuilder(budget: 600)..catalog('Chapters', items)).build();
      expect(c, contains('Chapters (id; the names are on screen in the app): c0; c1;'));
    });

    test('last resort: head lines go from the end; header, on-screen line and the end stay', () {
      final b = shop(budget: 400)
        ..screen('s' * 100)
        ..fact('A', 'a' * 100)
        ..fact('B', 'b' * 100)
        ..neverSay(['n' * 50])
        ..onlyTheseFacts(topic: 'product');
      final c = b.build();
      expect(c.length, lessThanOrEqualTo(400));
      expect(c, startsWith('[PRODUCT ON SCREEN]\nThe shopper is looking at: Lamp, SKU E-1.'));
      expect(c, isNot(contains('B: bbb')));
      expect(c, contains('Never say: nnn'));
      expect(c, endsWith('say you do not have that detail.'));
    });

    test('an end too long for the budget keeps its end', () {
      final c = (TwaiContextBuilder(budget: 50)
            ..note('z' * 100)
            ..onlyTheseFacts())
          .build();
      expect(c.length, 50);
      expect(c, endsWith('say you do not have that detail.'));
    });

    test('never splits a surrogate pair', () {
      // Each emoji is two UTF-16 units; any odd cut would split one.
      for (var budget = 40; budget < 60; budget++) {
        final c = (TwaiContextBuilder(budget: budget)..note('😀' * 60)).build();
        expect(c.length, lessThanOrEqualTo(budget));
        final first = c.codeUnitAt(0);
        expect(first >= 0xdc00 && first <= 0xdfff, isFalse, reason: 'budget $budget starts on a low surrogate');
        final last = c.codeUnitAt(c.length - 1);
        expect(last >= 0xd800 && last <= 0xdbff, isFalse, reason: 'budget $budget ends on a high surrogate');
      }
    });

    test('a built block goes through the player host uncut', () async {
      final sent = <Map<String, Object?>>[];
      final events = <TwaiPlayerEvent>[];
      final host = PartnerHost(send: sent.add, mint: () async => throw UnimplementedError(), onEvent: events.add);
      final context = (TwaiContextBuilder()..line('x' * 9000)).build();
      host.configure(
        look: const TwaiPartnerLook(id: 'gen-abc', name: 'Kara', idleUrl: 'https://cdn.example.com/i.mp4'),
        session: TwaiPlayerSession(sessionKey: 'k1', context: context),
        autostart: false,
      );
      await host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': <String>[]});
      await Future<void>.delayed(Duration.zero);
      expect(sent.single['context'], context);
      expect(events.whereType<TwaiPlayerError>(), isEmpty);
    });
  });

  test('twaiShortName', () {
    expect(twaiShortName('One Two Three Four Five'), 'One Two Three Four');
    expect(twaiShortName('Lamp'), 'Lamp');
  });
}
