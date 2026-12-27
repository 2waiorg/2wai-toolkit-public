/// The host side of the player's `?embed=partner` protocol (v1), independent
/// of how messages travel (iframe postMessage or a native WebView channel).
library;

import 'dart:async';
import 'dart:convert';

import 'limits.dart';
import 'types.dart';

/// Sends one protocol message to the player.
typedef PartnerSend = void Function(Map<String, Object?> message);

class PartnerHost {
  PartnerHost({
    required PartnerSend send,
    required TwaiPlayerMintFn mint,
    void Function(TwaiPlayerEvent event)? onEvent,
    TwaiEndSessionFn? onEndSession,
  })  : _send = send,
        _mint = mint,
        _onEvent = onEvent,
        _onEndSession = onEndSession;

  final PartnerSend _send;
  TwaiPlayerMintFn _mint;
  void Function(TwaiPlayerEvent event)? _onEvent;
  TwaiEndSessionFn? _onEndSession;

  /// The session ledger: every room minted for the player and not yet ended.
  /// The player can ask more than once per page (a retry, a reconnect, a new
  /// session key), and each answer holds one of the key's session slots
  /// until it is ended or the gateway reaps it.
  final List<TwaiPlayerMint> _open = [];

  /// The last avatar handoff refused in the app, so a rebuild does not
  /// report it again.
  String? _refusedAvatar;

  TwaiPartnerLook? _look;
  TwaiPlayerSession? _session;
  bool _autostart = false;
  bool _playerReady = false;
  TwaiPlayerTheme? _theme;
  TwaiCard? _card;
  String? _sentCard;
  List<TwaiHostTool>? _tools;
  String? _sentTools;
  Set<String> _caps = const {};

  bool get playerReady => _playerReady;

  /// What the loaded player can do (`card`, `theme`); empty until it loads.
  Set<String> get capabilities => _caps;

  /// Rooms minted and not yet ended, oldest first.
  List<TwaiPlayerMint> get openSessions => List.unmodifiable(_open);

  void setCallbacks({
    required TwaiPlayerMintFn mint,
    void Function(TwaiPlayerEvent event)? onEvent,
    TwaiEndSessionFn? onEndSession,
  }) {
    _mint = mint;
    _onEvent = onEvent;
    _onEndSession = onEndSession;
  }

  /// Forget the loaded player: its page is gone (closed, or about to load
  /// again). [playerReady] turns false and [capabilities] empty, so
  /// [sendText] and [prompt] return false until a player says READY again.
  /// What the app configured (avatar, session, card, tools) and the session
  /// ledger are kept: the next READY gets all of it.
  void reset() {
    _playerReady = false;
    _caps = const {};
    _sentCard = null;
    _sentTools = null;
  }

  /// Ends every open session through `onEndSession` and forgets them.
  /// Without an `onEndSession` the ledger is only cleared. [reason] is one
  /// of [TwaiEndReason].
  void endSessions(String reason) {
    final gone = List.of(_open);
    _open.clear();
    for (final m in gone) {
      _end(m, reason);
    }
  }

  void _end(TwaiPlayerMint m, String reason) {
    try {
      _onEndSession?.call(m, reason);
    } catch (_) {/* the gateway reaps it anyway */}
  }

  /// Reports what the app refused. Deferred, because [configure] runs
  /// while Flutter builds and the app's handler may call setState.
  void _refuse(String reason, String ref, String detail) {
    scheduleMicrotask(() => _onEvent?.call(TwaiPlayerError.local(reason, ref, detail)));
  }

  /// Set or change what the player shows. A new session key (or a new
  /// avatar) is handed over as a new session; the same key with a new
  /// context only updates the context, keeping the room.
  void configure({
    required TwaiPartnerLook look,
    required TwaiPlayerSession session,
    required bool autostart,
    TwaiPlayerTheme? theme,
    TwaiCard? card,
    List<TwaiHostTool>? tools,
  }) {
    final prev = _session;
    final prevLook = _look;
    final prevTheme = _theme;
    _look = look;
    _session = session;
    _autostart = autostart;
    _theme = theme;
    _card = card;
    _tools = tools;
    if (!_playerReady) return;
    final sameRoom = prev != null &&
        prev.sessionKey == session.sessionKey &&
        prevLook != null &&
        prevLook.id == look.id;
    if (sameRoom) {
      if (prev.opener != session.opener) {
        // The same key and avatar again is a refresh for the player: it keeps
        // the room and takes the new context and opener. Without it, a
        // shopper who switches products before starting hears the opener for
        // the first product while the context describes another.
        _sendAvatar();
      } else if (prev.context != session.context) {
        _send({'type': 'TWAI_CONTEXT', 'v': 1, 'context': _contextToSend(session.context, 'TWAI_CONTEXT')});
      }
      // A new theme in the same room, e.g. the app hid its top bar for the
      // keyboard. Only a player with cap chipInset takes TWAI_THEME.
      if (prevTheme != theme && _caps.contains('chipInset')) {
        _send({'type': 'TWAI_THEME', 'v': 1, 'theme': (theme ?? const TwaiPlayerTheme()).toJson()});
      }
    } else {
      _sendAvatar();
    }
    _syncCard();
    _syncTools();
  }

  /// Sends the tools when they changed, and only to a player with cap
  /// `tools` (an older player would refuse the message).
  void _syncTools({bool force = false}) {
    if (!_playerReady || !_caps.contains('tools')) return;
    final list = _tools;
    final problem = list == null ? null : twaiToolsProblem(list);
    // A refused list clears the player's tools rather than leaving the last
    // good list on: the avatar must never offer what the app took back.
    final json = problem != null || list == null || list.isEmpty ? null : [for (final t in list) t.toJson()];
    final key = problem == null ? jsonEncode(json) : 'refused:${jsonEncode([for (final t in list!) t.toJson()])}';
    if (!force && key == _sentTools) return;
    _sentTools = key;
    if (problem != null) _refuse(TwaiErrorReason.invalidMessage, 'TWAI_TOOLS', problem);
    _send({'type': 'TWAI_TOOLS', 'v': 1, 'tools': json});
  }

  /// Sends the card when it changed, and only to a player that can show one
  /// (an older player would refuse the message).
  void _syncCard({bool force = false}) {
    if (!_playerReady || !_caps.contains('card')) return;
    final card = _card;
    final problem = card == null ? null : twaiCardProblem(card);
    // A refused card takes the old one off screen: it describes something
    // the app has moved on from.
    final json = problem == null ? card?.toJson() : null;
    final key = problem == null ? jsonEncode(json) : 'refused:${jsonEncode(card!.toJson())}';
    if (!force && key == _sentCard) return;
    _sentCard = key;
    if (problem != null) _refuse(TwaiErrorReason.invalidMessage, 'TWAI_CARD', problem);
    _send({'type': 'TWAI_CARD', 'v': 1, 'card': json});
  }

  /// Send the visitor's words as their own turn, exactly as if typed in the
  /// player (`TWAI_SEND`). For apps that do their own speech-to-text.
  /// Returns false while the player is not ready or the text is empty.
  bool sendText(String text) {
    final t = text.trim();
    if (!_playerReady || t.isEmpty) return false;
    _send({'type': 'TWAI_SEND', 'v': 1, 'text': twaiSafeSlice(t, kTwaiMaxSendChars)});
    return true;
  }

  /// A hidden host turn (`TWAI_PROMPT`, player cap `prompt`), capped at 500
  /// characters like the opener. An older player would refuse the message,
  /// so it is only sent when the cap is advertised.
  bool prompt(String text) {
    final t = text.trim();
    if (!_playerReady || !_caps.contains('prompt') || t.isEmpty) return false;
    _send({'type': 'TWAI_PROMPT', 'v': 1, 'text': twaiSafeSlice(t, kTwaiMaxOpenerChars)});
    return true;
  }

  void _sendAvatar() {
    final look = _look;
    final session = _session;
    if (look == null || session == null) return;
    final problem = twaiLookProblem(look, session.sessionKey);
    if (problem != null) {
      final key = '${jsonEncode(look.toJson())}|${session.sessionKey}';
      if (key != _refusedAvatar) _refuse(TwaiErrorReason.invalidMessage, 'TWAI_PARTNER_AVATAR', problem);
      _refusedAvatar = key;
      return;
    }
    _refusedAvatar = null;
    final context = _contextToSend(session.context, 'TWAI_PARTNER_AVATAR');
    final opener = session.opener;
    _send({
      'type': 'TWAI_PARTNER_AVATAR',
      'v': 1,
      'avatar': look.toJson(),
      'sessionKey': session.sessionKey,
      'context': context,
      // Over 500 characters the player refuses the whole handoff.
      'opener': opener == null || opener.isEmpty ? null : twaiSafeSlice(opener, kTwaiMaxOpenerChars),
      'autostart': _autostart,
      if (_theme != null && !_theme!.isEmpty) 'theme': _theme!.toJson(),
    });
  }

  /// The context as the player takes it: an over-long one is cut, never
  /// dropped, and reported as `context_truncated` (the player's own rule).
  String? _contextToSend(String? context, String ref) {
    if (context == null || context.isEmpty) return null;
    if (context.length <= kTwaiMaxContextChars) return context;
    _refuse(TwaiErrorReason.contextTruncated, ref, 'context cut to $kTwaiMaxContextChars characters');
    return twaiSafeSlice(context, kTwaiMaxContextChars);
  }

  /// Feed every message from the player here: a Map (web) or the JSON
  /// string a native channel delivers. Anything unrecognised is ignored.
  Future<void> onPlayerMessage(Object? raw) async {
    final msg = _decode(raw);
    if (msg == null) return;
    switch (msg['type']) {
      case 'TWAI_PARTNER_READY':
        final caps = msg['caps'];
        _caps = caps is List ? {for (final c in caps) if (c is String && c.length <= 32) c} : const {};
        _playerReady = true;
        _onEvent?.call(TwaiPlayerLoaded(_caps));
        _sendAvatar();
        // A (re)loaded player starts with no card or tools: always resend.
        _syncCard(force: true);
        _syncTools(force: true);
      case 'TWAI_ERROR':
        final reason = msg['reason'];
        final ref = msg['ref'];
        final detail = msg['detail'];
        if (reason is! String || reason.isEmpty || reason.length > 40) return;
        _onEvent?.call(TwaiPlayerError(
          reason,
          ref is String && ref.length <= 40 ? ref : null,
          detail is String ? (detail.length > 200 ? detail.substring(0, 200) : detail) : null,
        ));
      case 'TWAI_ACTION':
        final cardId = msg['cardId'];
        final actionId = msg['actionId'];
        if (cardId is! String || actionId is! String) return;
        if (cardId.isEmpty || cardId.length > 80 || actionId.isEmpty || actionId.length > 40) return;
        _onEvent?.call(TwaiCardActionPressed(cardId, actionId));
      case 'TWAI_TOOL_CALL':
        final name = msg['name'];
        final rawArgs = msg['args'];
        // Only a list the app actually sent declares anything.
        final list = _tools;
        final declared = list != null && twaiToolsProblem(list) == null && list.any((t) => t.name == name);
        if (name is! String || !declared) return;
        final args = <String, Object>{};
        if (rawArgs is Map) {
          rawArgs.forEach((k, v) {
            if (k is String && (v is String || v is int)) args[k] = v as Object;
          });
        }
        _onEvent?.call(TwaiToolCall(name, args));
      case 'TWAI_MINT_REQUEST':
        final requestId = msg['requestId'];
        if (requestId is! String || requestId.isEmpty || requestId.length > 100) return;
        await _answerMint(requestId);
      case 'TWAI_ROOM_READY':
        final room = msg['room'];
        _onEvent?.call(TwaiRoomReady(room is String ? room : ''));
      case 'TWAI_TURN_DONE':
        _onEvent?.call(const TwaiTurnDone());
      case 'TWAI_ENDED':
        final cause = msg['cause'];
        _onEvent?.call(TwaiSessionEnded(cause is String ? cause : 'ended'));
      default:
        return;
    }
  }

  Future<void> _answerMint(String requestId) async {
    try {
      final m = await _mint();
      // The player asked for a new room, so it has left the older ones:
      // free their slots now (twai_home_shopping's HostClient.mint).
      final older = List.of(_open);
      _open
        ..clear()
        ..add(m);
      for (final o in older) {
        _end(o, TwaiEndReason.remint);
      }
      _send({
        'type': 'TWAI_MINT_RESULT',
        'v': 1,
        'requestId': requestId,
        'livekitUrl': m.livekitUrl,
        'token': m.token,
        'room': m.room,
      });
    } on TwaiMintRefused catch (e) {
      _onEvent?.call(TwaiMintFailed(e.status, e));
      final wait = e.retryAfterS;
      _send({
        'type': 'TWAI_MINT_RESULT',
        'v': 1,
        'requestId': requestId,
        'status': e.status,
        'error': e.message,
        // The player honours (0, 3600] seconds and drops anything else.
        if (wait != null && wait > 0 && wait.isFinite)
          'retryAfterS': wait > kTwaiMaxRetryAfterS ? kTwaiMaxRetryAfterS : wait,
      });
    } catch (e) {
      _onEvent?.call(TwaiMintFailed(502, e));
      _send({'type': 'TWAI_MINT_RESULT', 'v': 1, 'requestId': requestId, 'status': 502, 'error': 'mint failed'});
    }
  }

  static Map<String, Object?>? _decode(Object? raw) {
    Object? v = raw;
    if (v is String) {
      if (v.length > 64 * 1024) return null;
      try {
        v = jsonDecode(v);
      } catch (_) {
        return null;
      }
    }
    if (v is Map) {
      return v.map((k, val) => MapEntry(k.toString(), val));
    }
    return null;
  }
}
