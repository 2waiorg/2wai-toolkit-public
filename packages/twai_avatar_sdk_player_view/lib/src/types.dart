/// Public types for [TwaiPlayerView].
library;

import 'limits.dart';

/// The live 2wai avatar player in partner mode. Every app that uses this
/// widget renders the same player, so a player release reaches all of them
/// with no app rebuild.
const String kTwaiPlayerUrl =
    'https://player.2wai.ai/?embed=partner';

/// The avatar to show, as the Developer API describes it
/// (`GET /v1/avatars/{owner}/{name}`: `avatar_id`, `display_name`,
/// `idle_url`, `poster_url`).
class TwaiPartnerLook {
  const TwaiPartnerLook({
    required this.id,
    required this.name,
    required this.idleUrl,
    this.posterUrl,
  });

  /// The `avatar_id` your server mints with (`gen-...` or `avt_...`).
  final String id;
  final String name;

  /// https idle loop shown before and between replies.
  final String idleUrl;
  final String? posterUrl;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'idleUrl': idleUrl,
        if (posterUrl != null) 'posterUrl': posterUrl,
      };
}

/// One conversation. A new [sessionKey] is a new room: the player tears
/// down and asks for a fresh mint, so your server can derive a fresh brain
/// user id from it (one per device, per product, per demo run is the
/// pattern). Changing only [context] keeps the room.
class TwaiPlayerSession {
  const TwaiPlayerSession({
    required this.sessionKey,
    this.context,
    this.opener,
  });

  final String sessionKey;

  /// Hidden context sent with every turn as `avatar_state_block` (for a
  /// shopping host: the product on screen and its approved facts). At most
  /// 3,600 characters (player v137; 3,000 before). A longer context is cut
  /// before it is sent and reported as a local [TwaiPlayerError] with reason
  /// [TwaiErrorReason.contextTruncated], as the player itself would.
  final String? context;

  /// Hidden first turn, sent once per [sessionKey] so the avatar speaks
  /// first. Never shown in the transcript. At most 500 characters: the
  /// player refuses the whole handoff over that, so a longer opener is cut
  /// before it is sent.
  final String? opener;
}

/// The primary button on a [TwaiCard], e.g. Add to cart.
class TwaiCardAction {
  const TwaiCardAction({required this.id, required this.label});

  /// Echoed back in [TwaiCardActionPressed]. Letters, digits, `_` and `-`.
  final String id;

  /// At most 24 characters.
  final String label;
}

/// An item the player shows on its card, over the stage: a product for a
/// shopping host, or anything with a title and one action. Display strings
/// only: format money and words in the app; the player renders them as
/// text. Longer strings are cut to the player's limits before sending.
class TwaiCard {
  const TwaiCard({
    required this.id,
    required this.title,
    this.eyebrow,
    this.price,
    this.compareAt,
    this.note,
    this.imageUrl,
    this.details = const [],
    this.fine,
    this.action,
  });

  /// Echoed back in [TwaiCardActionPressed]; the same id keeps the card open
  /// across an update (e.g. a new action label).
  final String id;
  final String title;

  /// A small label above the title, e.g. "Item E-319761".
  final String? eyebrow;

  /// e.g. "$74.99", and the struck-through [compareAt] e.g. "$149.98".
  final String? price;
  final String? compareAt;

  /// A short line beside the price on the open card, e.g. "3 × $24.99".
  final String? note;

  /// https only (plain http only for localhost, in development).
  final String? imageUrl;

  /// Up to 5 lines on the open card.
  final List<String> details;

  /// Fine print at the bottom of the open card.
  final String? fine;
  final TwaiCardAction? action;

  Map<String, Object?> toJson() {
    String cut(String s, int max) {
      final t = s.trim();
      return t.length <= max ? t : '${t.substring(0, max - 1).trimRight()}…';
    }

    String? opt(String? s, int max) => s == null || s.trim().isEmpty ? null : cut(s, max);
    final a = action;
    return {
      // An id is echoed back, so it is cut plainly, never with an ellipsis.
      'id': id.length <= 80 ? id : id.substring(0, 80),
      'title': cut(title, 120),
      if (opt(eyebrow, 24) != null) 'eyebrow': opt(eyebrow, 24),
      if (opt(price, 24) != null) 'price': opt(price, 24),
      if (opt(compareAt, 24) != null) 'compareAt': opt(compareAt, 24),
      if (opt(note, 32) != null) 'note': opt(note, 32),
      if (imageUrl != null && twaiAllowedMediaUrl(imageUrl!)) 'imageUrl': imageUrl,
      if (details.isNotEmpty)
        'details': [for (final d in details.where((d) => d.trim().isNotEmpty).take(5)) cut(d, 140)],
      if (opt(fine, 120) != null) 'fine': opt(fine, 120),
      if (a != null) 'action': {'id': a.id, 'label': cut(a.label, 24)},
    };
  }
}

/// The app's colours and layout, applied inside the player. [accent]
/// (`#rrggbb`) paints the card's action button; the player picks dark or
/// light text for it. [topInset] is how many logical pixels at the top of
/// the player the app's own bar covers, status bar included (player cap
/// `chipInset`, v142; at most 240); the player keeps its AI-host chip below it.
/// A changed theme reaches a capable player in the same room.
class TwaiPlayerTheme {
  const TwaiPlayerTheme({this.accent, this.topInset = 0});
  final String? accent;
  final double topInset;

  bool get isEmpty => accent == null && topInset <= 0;

  Map<String, Object?> toJson() => {
        if (accent != null) 'accent': accent,
        if (topInset > 0) 'topInset': topInset.round(),
      };

  @override
  bool operator ==(Object other) =>
      other is TwaiPlayerTheme && other.accent == accent && other.topInset.round() == topInset.round();

  @override
  int get hashCode => Object.hash(accent, topInset.round());
}

/// What your mint callback returns: the Developer API's
/// `POST /v1/sessions` answer (`livekit_url`, `participant_token`,
/// `room_name`), fetched by YOUR server with your `sk_`.
class TwaiPlayerMint {
  const TwaiPlayerMint({
    required this.livekitUrl,
    required this.token,
    required this.room,
    this.sessionId,
  });

  final String livekitUrl;
  final String token;
  final String room;

  /// The Developer API's `session_id` for this room, when your server passes
  /// it on. Never sent to the player; it is what
  /// [TwaiPlayerView.onEndSession] gets to end the session with
  /// (`DELETE /v1/sessions/{sid}` on your server).
  final String? sessionId;
}

/// Ends one session your server minted, e.g. `DELETE /v1/sessions/{sid}`
/// through your server. [reason] is one of [TwaiEndReason].
typedef TwaiEndSessionFn = void Function(TwaiPlayerMint minted, String reason);

/// Why [TwaiPlayerView.onEndSession] was called.
abstract final class TwaiEndReason {
  /// The player asked for a new room, so it has left the older ones.
  static const remint = 'remint';

  /// The app went to the background (iOS and Android).
  static const background = 'background';

  /// The tab is closing or navigating away (web `pagehide`). Only a request
  /// that outlives the page gets through: `fetch` with `keepalive: true` or
  /// `navigator.sendBeacon`.
  static const pagehide = 'pagehide';

  /// The player view left the widget tree.
  static const dispose = 'dispose';

  /// The app asked, through [TwaiPlayerController.endSessions].
  static const app = 'app';

  /// The app closed the player, through [TwaiPlayerController.close].
  static const close = 'close';
}

/// Throw from your mint callback to refuse with a status the player can
/// explain (401, 403, 404, 429 get a sentence; 503 a wait, of [retryAfterS]
/// seconds when given, else 30).
class TwaiMintRefused implements Exception {
  const TwaiMintRefused(this.status, [this.message = '', this.retryAfterS]);

  /// From your server's HTTP answer: [retryAfter] is its `Retry-After`
  /// header (seconds or an HTTP date), read for a 429 or 503.
  factory TwaiMintRefused.fromHttp(int status, {String? retryAfter, String message = ''}) =>
      TwaiMintRefused(status, message, status == 429 || status == 503 ? twaiParseRetryAfter(retryAfter) : null);

  final int status;
  final String message;

  /// How long to wait before minting again, in seconds. Forwarded to the
  /// player as `retryAfterS`, capped at [kTwaiMaxRetryAfterS].
  final double? retryAfterS;

  @override
  String toString() => 'TwaiMintRefused($status${message.isEmpty ? '' : ': $message'})';
}

typedef TwaiPlayerMintFn = Future<TwaiPlayerMint> Function();

/// What the player reports back.
sealed class TwaiPlayerEvent {
  const TwaiPlayerEvent();
}

/// The player loaded and asked for its avatar. [capabilities] is what this
/// player can do beyond the base protocol (`card`, `theme`); an older
/// player reports none, so an app can keep its own UI as a fallback.
class TwaiPlayerLoaded extends TwaiPlayerEvent {
  const TwaiPlayerLoaded([this.capabilities = const {}]);
  final Set<String> capabilities;

  bool get supportsCard => capabilities.contains('card');
}

/// The player refused or could not act on something (`TWAI_ERROR`), or the
/// app refused it first ([local]). [reason] is one of [TwaiErrorReason].
/// [ref] names the message refused, e.g. `TWAI_CARD` for a card the player
/// could not show: keep your own product UI up when you see that.
class TwaiPlayerError extends TwaiPlayerEvent {
  const TwaiPlayerError(this.reason, [this.ref, this.detail]) : local = false;

  /// Caught in the app before it was sent, by the same checks the player
  /// makes (limits.dart). [detail] says what was wrong.
  const TwaiPlayerError.local(this.reason, this.ref, this.detail) : local = true;

  final String reason;
  final String? ref;
  final String? detail;

  /// True when this app refused the message before sending it; false when
  /// the player sent `TWAI_ERROR`.
  final bool local;

  bool get cardRefused => ref == 'TWAI_CARD';

  /// The tool list was refused whole: the avatar has no tools until a valid
  /// list is set.
  bool get toolsRefused => ref == 'TWAI_TOOLS';

  /// The avatar itself was refused (a bad look or session key): the player
  /// stays on its last avatar, or none.
  bool get avatarRefused => ref == 'TWAI_PARTNER_AVATAR' && reason == TwaiErrorReason.invalidMessage;
}

/// The visitor pressed the card's action. Do the work (e.g. add to cart),
/// then confirm by giving [TwaiPlayerView.card] a new action label.
class TwaiCardActionPressed extends TwaiPlayerEvent {
  const TwaiCardActionPressed(this.cardId, this.actionId);
  final String cardId;
  final String actionId;
}

/// The avatar took one of your [TwaiHostTool]s (player cap `tools`). Do the
/// work it names (add to cart, show a product, open the cart). She confirms
/// it in the same reply, so act on it. [args] holds only the parameters you
/// declared, as [String] or [int].
class TwaiToolCall extends TwaiPlayerEvent {
  const TwaiToolCall(this.name, this.args);
  final String name;
  final Map<String, Object> args;

  String? str(String key) => args[key] is String ? args[key] as String : null;
  int? integer(String key) => args[key] is int ? args[key] as int : null;
}

/// A room is live and warm (a session started).
class TwaiRoomReady extends TwaiPlayerEvent {
  const TwaiRoomReady(this.room);
  final String room;
}

/// The avatar finished a reply.
class TwaiTurnDone extends TwaiPlayerEvent {
  const TwaiTurnDone();
}

/// The room ended (idle timeout, network loss). The next message or tap
/// in the player starts a new one through your mint callback. [cause] is one
/// of [TwaiEndCause].
class TwaiSessionEnded extends TwaiPlayerEvent {
  const TwaiSessionEnded(this.cause);
  final String cause;
}

/// Your mint callback threw.
class TwaiMintFailed extends TwaiPlayerEvent {
  const TwaiMintFailed(this.status, this.error);
  final int status;
  final Object error;
}


/// One parameter of a [TwaiHostTool]: a string (optionally one of [enumValues],
/// e.g. your SKUs, so the avatar cannot invent one) or an integer.
class TwaiToolParam {
  const TwaiToolParam.string(this.name, {this.description, this.required = true, this.enumValues})
      : type = 'string',
        minimum = null,
        maximum = null;
  const TwaiToolParam.integer(this.name, {this.description, this.required = true, this.minimum, this.maximum})
      : type = 'integer',
        enumValues = null;

  final String name;
  final String type;
  final String? description;
  final bool required;
  final List<String>? enumValues;
  final int? minimum;
  final int? maximum;

  Map<String, Object?> toJson() => {
        'name': name,
        'type': type,
        if (description != null) 'description': description,
        'required': required,
        if (enumValues != null) 'enum': enumValues,
        if (minimum != null) 'minimum': minimum,
        if (maximum != null) 'maximum': maximum,
      };
}

/// An action your app offers the avatar (player cap `tools`), e.g. add to
/// cart. [name] is `host_` + snake case. Up to 8 tools, 4 parameters each
/// ([TwaiToolLimits]). A list the player would refuse is refused in the app
/// (a local [TwaiPlayerError] with [TwaiPlayerError.toolsRefused]) and the
/// avatar gets no tools until it is fixed.
/// When she takes one you get a [TwaiToolCall] through `onEvent`.
class TwaiHostTool {
  const TwaiHostTool({required this.name, required this.description, this.parameters = const []});
  final String name;
  final String description;
  final List<TwaiToolParam> parameters;

  Map<String, Object?> toJson() => {
        'name': name,
        'description': description,
        'parameters': [for (final p in parameters) p.toJson()],
      };
}
