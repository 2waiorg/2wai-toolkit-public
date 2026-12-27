import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier, kIsWeb, visibleForTesting;
import 'package:flutter/widgets.dart';

import 'partner_host.dart';
import 'platform/page_exit_stub.dart' if (dart.library.js_interop) 'platform/page_exit_web.dart';
import 'platform/view_stub.dart'
    if (dart.library.js_interop) 'platform/view_web.dart'
    if (dart.library.io) 'platform/view_io.dart';
import 'player_page.dart';
import 'types.dart';

/// Lets the app act on the player, e.g. send what its own speech-to-text
/// heard. Pass one to [TwaiPlayerView.controller].
class TwaiPlayerController {
  PartnerHost? _host;
  _TwaiPlayerViewState? _view;
  final ValueNotifier<bool> _ready = ValueNotifier(false);

  /// [isReady] as a listenable, for a control that should only be enabled
  /// once the player can take a turn (e.g. `TwaiPlayerMic`). It changes
  /// after the frame that changed it, never during a build.
  ValueListenable<bool> get readiness => _ready;

  void _attach(PartnerHost? host, [_TwaiPlayerViewState? view]) {
    _host = host;
    _view = view;
    _syncReady();
  }

  /// Deferred: the view attaches and detaches while Flutter builds or
  /// unmounts, when a listener may not rebuild.
  void _syncReady() => scheduleMicrotask(() => _ready.value = isReady);

  /// Sends [text] as the visitor's turn. False until the player is ready.
  bool sendText(String text) => _host?.sendText(text) ?? false;

  /// A hidden host turn (`TWAI_PROMPT`): the avatar answers it and the text
  /// never shows as the visitor's words, e.g. "introduce the product the
  /// shopper just switched to". Returns false when the player can't take it
  /// (not ready, no `prompt` capability, empty text).
  bool prompt(String text) => _host?.prompt(text) ?? false;

  /// Whether the player has loaded and taken its avatar. False again after
  /// [close], until [reload] brings a player back.
  bool get isReady => _host?.playerReady ?? false;

  /// What the loaded player can do (`card`, `theme`). Empty until it loads,
  /// and for a player older than these features.
  Set<String> get capabilities => _host?.capabilities ?? const {};

  /// Whether the loaded player shows [TwaiPlayerView.card]. Keep your own
  /// product UI while this is false.
  bool get supportsCard => capabilities.contains('card');

  /// Rooms minted for this player and not yet ended, oldest first.
  List<TwaiPlayerMint> get openSessions => _host?.openSessions ?? const [];

  /// Ends every open session now through [TwaiPlayerView.onEndSession]
  /// (reason [TwaiEndReason.app]).
  ///
  /// This does NOT stop the player: the page keeps rendering a room that no
  /// longer exists, and the next tap or message in it mints a new one. To
  /// take the player down while the view stays mounted, call [close].
  void endSessions() => _host?.endSessions(TwaiEndReason.app);

  /// Leave the room and unload the player (web blanks the iframe; iOS and
  /// Android load `about:blank` in the WebView). Open sessions are ended
  /// through [TwaiPlayerView.onEndSession] (reason [TwaiEndReason.close]).
  /// Afterwards [isReady] is false and [sendText] / [prompt] return false,
  /// until [reload].
  void close() => _view?._close();

  /// Load the player again, e.g. after [close]. It says READY and gets the
  /// avatar, card and tools again; give [TwaiPlayerView.session] a new
  /// `sessionKey` to make it a new conversation. Rebuilding the view with a
  /// new `key` does the same.
  void reload() => _view?._reload();
}

/// Attaches [controller] to [host] (or detaches it, for null) as
/// [TwaiPlayerView] does, so a test can drive a controller without a
/// WebView. Call [syncPlayerReady] after the host reports
/// `TWAI_PARTNER_READY`, as the view does on [TwaiPlayerLoaded]. Not
/// exported from the package library.
@visibleForTesting
void attachPlayerHost(TwaiPlayerController controller, PartnerHost? host) => controller._attach(host);

@visibleForTesting
void syncPlayerReady(TwaiPlayerController controller) => controller._syncReady();

/// Builds the platform view [TwaiPlayerView] renders. A test sets this to
/// stand in for the iframe or WebView; null (the default) is the real one.
/// Not exported from the package library.
@visibleForTesting
Widget Function({
  required String playerUrl,
  required void Function(PartnerSend send) onSendReady,
  required void Function(Object? raw) onMessage,
  required void Function(PlayerPageControl page) onPageControl,
})? debugPlayerPlatformView;

/// The live 2wai avatar player, hosted inside a Flutter app.
///
/// Web renders it in an iframe; iOS and Android in the system WebView. Every
/// app gets the same player, so its updates reach all of them at once.
///
/// [mint] is called whenever the player needs a LiveKit room (first connect,
/// reconnect, resume after a quiet timeout). Mint on YOUR server with your
/// Developer API key, never in the app. A new [TwaiPlayerSession.sessionKey]
/// starts a new room; a new [TwaiPlayerSession.context] alone keeps it.
///
/// Give it [onEndSession] to free the gateway's session slots: the view
/// keeps a ledger of the rooms it minted and ends the older ones when the
/// player asks for a new room, every one when the app goes to the background
/// (iOS and Android) or the tab closes (web `pagehide`), and when the view is
/// disposed.
///
/// Ending a session on your server (or [TwaiPlayerController.endSessions])
/// does not stop the player. To take it down while the view stays mounted,
/// call [TwaiPlayerController.close]; [TwaiPlayerController.reload] opens it
/// again.
///
/// On web, this app's origin must be on the player's PARTNER_ORIGINS list.
/// A Flutter control drawn over the player there needs `TwaiTapThrough`.
class TwaiPlayerView extends StatefulWidget {
  const TwaiPlayerView({
    super.key,
    required this.look,
    required this.session,
    required this.mint,
    this.onEvent,
    this.playerUrl = kTwaiPlayerUrl,
    this.autostart,
    this.controller,
    this.theme,
    this.card,
    this.tools,
    this.onEndSession,
    this.endSessionsInBackground = true,
  });

  /// Ends one session your server minted (return [TwaiPlayerMint.sessionId]
  /// from [mint] to have it here), e.g. `DELETE /v1/sessions/{sid}` through
  /// your server. Called without waiting; a failure is ignored (the gateway
  /// reaps a session anyway). For [TwaiEndReason.pagehide] only a request
  /// that outlives the page arrives: `fetch` with `keepalive: true` or
  /// `navigator.sendBeacon`.
  final TwaiEndSessionFn? onEndSession;

  /// Whether to end the open sessions when the app goes to the background
  /// (iOS and Android; `paused`). The player asks for a new room when the
  /// visitor next talks. A new [TwaiPlayerSession.sessionKey] on return
  /// starts a fresh conversation with its opener, as twai_home_shopping does.
  final bool endSessionsInBackground;

  /// Actions the avatar can take in your app (player cap `tools`): add to
  /// cart, show a product, and so on. She calls one when the visitor asks,
  /// by voice or chat; you get [TwaiToolCall] through [onEvent] and do it.
  final List<TwaiHostTool>? tools;

  /// Your colours inside the player (the card's action button).
  final TwaiPlayerTheme? theme;

  /// The item on the player's card, or null for none. Give it a new value
  /// (e.g. a new action label after Add to cart) to update it in place; the
  /// press arrives as [TwaiCardActionPressed] through [onEvent]. Shown only
  /// by a player whose [TwaiPlayerLoaded.supportsCard] is true.
  final TwaiCard? card;

  /// Optional handle for sending the visitor's words from the app.
  final TwaiPlayerController? controller;

  final TwaiPartnerLook look;
  final TwaiPlayerSession session;
  final TwaiPlayerMintFn mint;
  final void Function(TwaiPlayerEvent event)? onEvent;

  /// Read once; give the widget a new key to load a different player.
  final String playerUrl;

  /// Whether audio may start without a tap inside the player. Defaults to
  /// true in the native WebView (configured for gestureless playback) and
  /// false on web, where the player shows "Tap to start" first.
  final bool? autostart;

  @override
  State<TwaiPlayerView> createState() => _TwaiPlayerViewState();
}

class _TwaiPlayerViewState extends State<TwaiPlayerView> with WidgetsBindingObserver {
  late final PartnerHost _host;
  PartnerSend? _send;
  PlayerPageControl? _page;
  void Function()? _stopPageExit;

  /// Set by [TwaiPlayerController.close]: messages from the page are
  /// dropped until [TwaiPlayerController.reload].
  bool _closed = false;

  bool get _autostart => widget.autostart ?? !kIsWeb;

  @override
  void initState() {
    super.initState();
    _host = PartnerHost(
      send: (m) => _send?.call(m),
      mint: () => widget.mint(),
      onEvent: (e) {
        if (e is TwaiPlayerLoaded) widget.controller?._syncReady();
        widget.onEvent?.call(e);
      },
      onEndSession: (m, why) => widget.onEndSession?.call(m, why),
    );
    WidgetsBinding.instance.addObserver(this);
    // Web: a closed tab never runs dispose.
    _stopPageExit = onPageExit(() => _host.endSessions(TwaiEndReason.pagehide));
    _host.configure(look: widget.look, session: widget.session, autostart: _autostart, theme: widget.theme, card: widget.card, tools: widget.tools);
    widget.controller?._attach(_host, this);
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    _host.endSessions(TwaiEndReason.close);
    _host.reset();
    _page?.unload();
    widget.controller?._syncReady();
  }

  void _reload() {
    _closed = false;
    _host.reset();
    _page?.reload();
    widget.controller?._syncReady();
  }

  void _onMessage(Object? raw) {
    // A message still in flight from the page close() unloaded.
    if (_closed) return;
    _host.onPlayerMessage(raw);
  }

  @override
  void didUpdateWidget(TwaiPlayerView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?._attach(null);
      widget.controller?._attach(_host, this);
    }
    _host.configure(look: widget.look, session: widget.session, autostart: _autostart, theme: widget.theme, card: widget.card, tools: widget.tools);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The web has its own exit (pagehide); a hidden tab keeps its room.
    if (kIsWeb || !widget.endSessionsInBackground) return;
    if (state == AppLifecycleState.paused) _host.endSessions(TwaiEndReason.background);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopPageExit?.call();
    _host.endSessions(TwaiEndReason.dispose);
    widget.controller?._attach(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final build = debugPlayerPlatformView;
    if (build != null) {
      return build(
        playerUrl: widget.playerUrl,
        onSendReady: (send) => _send = send,
        onMessage: _onMessage,
        onPageControl: (page) => _page = page,
      );
    }
    return PlatformPlayerView(
      playerUrl: widget.playerUrl,
      onSendReady: (send) => _send = send,
      onMessage: _onMessage,
      onPageControl: (page) => _page = page,
    );
  }
}
