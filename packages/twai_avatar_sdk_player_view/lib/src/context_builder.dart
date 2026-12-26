/// A builder for [TwaiPlayerSession.context], the hidden block that rides
/// every turn. Generalised from twai_home_shopping's `product_context.dart`
/// (proven 2026-11-20 against a real Studio avatar: the right price, and "I
/// don't have that detail" for what is not listed), keeping its wording and
/// its cutting order; only the shopping names are gone.
library;

import 'limits.dart';
import 'types.dart';

/// One entry of a [TwaiContextBuilder.catalog] list, e.g. a product of
/// today's show: its [id] (a SKU), [name], and an optional [detail] (a
/// display price).
class TwaiContextItem {
  const TwaiContextItem(this.id, this.name, {this.detail});
  final String id;
  final String name;
  final String? detail;
}

/// A name cut to its first four words, for a shortened catalog list.
String twaiShortName(String name) {
  final words = name.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  return words.length <= 4 ? name : words.take(4).join(' ');
}

/// Builds the hidden context block, cut to [budget] characters.
///
/// ```dart
/// final context = (TwaiContextBuilder(header: '[PRODUCT ON SCREEN]', audience: 'shopper')
///       ..onScreen('Air Fryer', id: 'E-319761', idLabel: 'SKU')
///       ..screen('the product card is open')
///       ..state('Cart', ['1 × Lamp (E-1)'], note: 'subtotal \$24.99')
///       ..actions(canAct: true)
///       ..fact("Today's special", '\$74.99, down from the retail price of \$149.98')
///       ..facts('Specs', ['5 qt', 'Two baskets'])
///       ..approvedClaims(['Dishwasher-safe baskets'])
///       ..catalog("Today's show", show, idLabel: 'SKU', detailLabel: 'price')
///       ..extra('Q: Is it loud? A: About 50 dB.')
///       ..neverSay(['a percentage of oil saved'])
///       ..onlyTheseFacts(topic: 'product'))
///     .build();
/// ```
///
/// The block, in order: the [header]; the [onScreen] line; the live
/// [screen] and [state] lines; the [actions] rule; the [earlier] line; the
/// body ([line], [fact], [facts], [approvedClaims], [section]) in the order
/// added; the [catalog]; the [actions] summary. Then the [extra]s. Then the
/// protected end: [alreadySaid], [neverSay], [note]s, and the
/// [onlyTheseFacts] rule.
///
/// Over [budget], in order (product_context.dart's order): the extras go,
/// from the end; the catalog's names shorten to four words; the earlier line
/// goes; the catalog keeps only ids and details; then whole lines go from
/// the end of the head, keeping the header and the line after it. The end
/// of the block is never cut while it fits on its own.
class TwaiContextBuilder {
  /// [header] opens the block, e.g. `[PRODUCT ON SCREEN]`; say plainly what
  /// the visitor is looking at next. [audience] is who the avatar is talking
  /// to, used in the generated sentences (`shopper`, `student`, `patient`).
  /// [budget] defaults to the player's cap, [kTwaiMaxContextChars]; stay a
  /// little under it to choose what goes yourself (twai_home_shopping
  /// budgets 3,500).
  TwaiContextBuilder({
    this.header = '[ON SCREEN]',
    this.audience = 'visitor',
    int budget = kTwaiMaxContextChars,
  }) : budget = budget.clamp(1, kTwaiMaxContextChars);

  final String header;
  final String audience;
  final int budget;

  String? _onScreen;
  final List<String> _live = [];
  String? _actionRule;
  bool _canAct = false;
  String? _actionSummary;
  String? _earlier;
  final List<String> _body = [];
  String? _catalogLabel;
  List<TwaiContextItem> _catalog = const [];
  String _idLabel = 'id';
  String? _detailLabel;
  final List<String> _extras = [];
  String? _alreadySaid;
  List<String> _neverSay = const [];
  final List<String> _notes = [];
  String? _closingRule;

  /// The item on screen now: "The visitor is looking at: Air Fryer, SKU
  /// E-319761." With no item on screen, add a [line] instead, e.g. "No
  /// product is on screen: the shopper is browsing today's show. Help them
  /// pick one."
  void onScreen(String name, {String? id, String idLabel = 'id'}) {
    final ref = id == null || id.isEmpty ? '' : ', $idLabel $id';
    _onScreen = 'The $audience is looking at: $name$ref.';
  }

  /// What the visitor's screen shows right now. Keep it current and
  /// rebuild the block whenever it changes: without it an avatar will say a
  /// panel is open, or the cart full, when neither is true.
  void screen(String description) {
    if (description.trim().isEmpty) return;
    _live.add('Their screen right now: $description. This is kept up to date; trust it over anything said earlier.');
  }

  /// A live list, e.g. the cart: "Cart right now: 2 × Lamp (E-1) (subtotal
  /// $49.98)." At most [maxItems] items, then a count of the rest, so a long
  /// list can't crowd the facts out. [empty] is said when there are none.
  void state(String label, List<String> items, {String? note, String empty = 'empty', int maxItems = 6}) {
    final shown = items.length <= maxItems
        ? items.join('; ')
        : '${items.take(maxItems).join('; ')}; and ${items.length - maxItems} more';
    final n = note == null || note.isEmpty ? '' : ' ($note)';
    _live.add('$label right now: ${items.isEmpty ? empty : '$shown$n'}.');
  }

  /// What the avatar may do in the app. With [canAct] (you gave the player
  /// host tools): call the matching tool and never claim an action she did
  /// not take. Without: she can't change anything and says which button to
  /// tap. [summary], when given with [canAct], names the tools in a line of
  /// its own after the catalog, e.g. "Your host_ tools: show a product from
  /// the show, add to or remove from the cart."
  void actions({required bool canAct, String? summary}) {
    _canAct = canAct;
    if (canAct) {
      _actionRule = 'When they ask you to do something in the app, call the matching host_ tool, then say it is done in a '
          'few words. If you have no host_ tool for it this turn, say which button to tap instead. Never say '
          'you did something you did not do with a tool.';
      _actionSummary = summary == null || summary.trim().isEmpty ? null : summary.trim();
    } else {
      _actionRule = "You cannot change anything in the $audience's app yourself. If they ask you to do something "
          'in it, tell them which button to tap. Never say you did it.';
      _actionSummary = null;
    }
  }

  /// What the visitor looked at before, oldest first, in the same
  /// conversation, so the avatar can compare when asked without inventing
  /// current facts for them.
  void earlier(List<String> names) {
    _earlier = names.isEmpty
        ? null
        : 'Earlier in this conversation they looked at: ${names.join('; ')}. Talk about what is on screen now; '
            'you have no current facts for the earlier ones beyond what you already said.';
  }

  /// A line of the body, as written.
  void line(String text) {
    if (text.trim().isNotEmpty) _body.add(text.trim());
  }

  /// A key fact: "Shipping: Free." Match the screen: if the card strikes
  /// through a price, quote that same price here.
  void fact(String label, String value) {
    if (value.trim().isNotEmpty) _body.add('$label: ${_stop(value.trim())}');
  }

  /// A list of facts on one line: "Specs: 5 qt; Two baskets."
  void facts(String label, List<String> values) {
    final v = values.where((s) => s.trim().isNotEmpty).toList();
    if (v.isNotEmpty) _body.add('$label: ${_stop(v.join('; '))}');
  }

  /// The claims legal or the brand approved: "Approved claims: ...".
  void approvedClaims(List<String> claims) => facts('Approved claims', claims);

  /// A labelled group of lines, e.g. `section('[STEP 2 OF 5]', [...])`.
  void section(String title, List<String> lines) {
    final l = lines.where((s) => s.trim().isNotEmpty).toList();
    if (title.trim().isEmpty && l.isEmpty) return;
    _body.add([if (title.trim().isNotEmpty) title.trim(), ...l].join('\n'));
  }

  /// A list the avatar can pick from (e.g. today's show), on one line:
  /// "Today's show (SKU: name, price): E-1: Lamp, $75.00; ...". Shortened
  /// before the head is cut: names to four words, then ids and details
  /// only. With [actions] `canAct`, she is told to pick ids only from it.
  void catalog(String label, List<TwaiContextItem> items, {String idLabel = 'id', String? detailLabel}) {
    _catalogLabel = items.isEmpty ? null : label;
    _catalog = List.of(items);
    _idLabel = idLabel;
    _detailLabel = detailLabel;
  }

  /// Optional: dropped first, from the end, when the block is over budget.
  /// Add the most useful first (FAQs: "Q: ... A: ...").
  void extra(String text) {
    if (text.trim().isNotEmpty) _extras.add(text.trim());
  }

  /// What the avatar already said out loud outside the room (e.g. a recorded
  /// intro clip), so she doesn't greet twice. Protected.
  void alreadySaid(String words) {
    _alreadySaid = words.trim().isEmpty
        ? null
        : 'You already greeted them and introduced what is on screen in a recorded clip, saying: '
            '"${words.trim()}" '
            "Don't greet them or introduce it again; wait for their question and answer it.";
  }

  /// What she must never say (legal or brand rules): "Never say: ...".
  /// Protected.
  void neverSay(List<String> phrases) => _neverSay = phrases.where((s) => s.trim().isNotEmpty).toList();

  /// A protected line, e.g. "Checkout in this demo is a mock: no real
  /// payment is taken."
  void note(String text) {
    if (text.trim().isNotEmpty) _notes.add(text.trim());
  }

  /// The closing rule that keeps prices and claims right: "For product
  /// questions use only these facts. If something is not listed, say you do
  /// not have that detail." Protected, and always the last line.
  void onlyTheseFacts({String? topic}) {
    final t = topic == null || topic.trim().isEmpty ? 'Use' : 'For ${topic.trim()} questions use';
    _closingRule = '$t only these facts. If something is not listed, say you do not have that detail.';
  }

  /// The block, at most [budget] characters, never splitting a surrogate
  /// pair.
  String build() {
    final tail = <String>[
      if (_alreadySaid != null) _alreadySaid!,
      if (_neverSay.isNotEmpty) 'Never say: ${_stop(_neverSay.join('; '))}',
      ..._notes,
      if (_closingRule != null) _closingRule!,
    ];
    String compose(List<String> h, List<String> ex) => [...h, ...ex, ...tail].join('\n');

    var kept = List<String>.of(_extras);
    var text = compose(_head(), kept);
    while (text.length > budget && kept.isNotEmpty) {
      kept = kept.sublist(0, kept.length - 1);
      text = compose(_head(), kept);
    }
    for (final h in [
      _head(catalogMode: 1),
      _head(catalogMode: 1, withEarlier: false),
      _head(catalogMode: 2, withEarlier: false),
    ]) {
      if (text.length <= budget) return text;
      text = compose(h, const []);
    }
    if (text.length <= budget) return text;
    // Last resort: whole lines go from the end of the head, never the end of
    // the block. The header and the line after it (what is on screen) stay.
    final top = _head(catalogMode: 2, withEarlier: false);
    while (top.length > 2 && compose(top, const []).length > budget) {
      top.removeLast();
    }
    text = compose(top, const []);
    if (text.length <= budget) return text;
    // Still over: the end alone does not fit. Keep the end, as
    // product_context.dart does, so the rules survive.
    var start = text.length - budget;
    final c = text.codeUnitAt(start);
    if (c >= 0xdc00 && c <= 0xdfff) start += 1;
    return text.substring(start);
  }

  /// catalogMode: 0 full names, 1 four-word names, 2 ids and details only.
  List<String> _head({int catalogMode = 0, bool withEarlier = true}) => [
        header,
        if (_onScreen != null) _onScreen!,
        ..._live,
        if (_actionRule != null)
          _canAct && _catalogLabel != null
              ? '$_actionRule Pick ${_idLabel}s only from the "$_catalogLabel" list.'
              : _actionRule!,
        if (_earlier != null && withEarlier) _earlier!,
        ..._body,
        if (_catalogLabel != null) _catalogLine(catalogMode),
        if (_actionSummary != null) _actionSummary!,
      ];

  String _catalogLine(int mode) {
    final d = _detailLabel;
    String detail(TwaiContextItem i) => d == null || i.detail == null ? '' : ', ${i.detail}';
    if (mode >= 2) {
      final shape = d == null ? _idLabel : '$_idLabel, $d';
      final list = _catalog.map((i) => d == null || i.detail == null ? i.id : '${i.id} ${i.detail}').join('; ');
      return '$_catalogLabel ($shape; the names are on screen in the app): $list.';
    }
    final name = mode == 1 ? 'short name' : 'name';
    final shape = d == null ? '$_idLabel: $name' : '$_idLabel: $name, $d';
    final list = _catalog
        .map((i) => '${i.id}: ${mode == 1 ? twaiShortName(i.name) : i.name}${detail(i)}')
        .join('; ');
    return '$_catalogLabel ($shape): $list.';
  }

  static String _stop(String s) => s.endsWith('.') || s.endsWith('!') || s.endsWith('?') ? s : '$s.';
}
