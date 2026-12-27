// Web: the player in an iframe, talking over postMessage.
//
// Only messages from the player's exact origin AND from this iframe's own
// window are accepted, and every message to it names that origin, never '*'.
// The player in turn only accepts origins on its PARTNER_ORIGINS allowlist,
// so this app's origin must be added there before it can host the player.
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import '../partner_host.dart';
import '../player_page.dart';

class PlatformPlayerView extends StatefulWidget {
  const PlatformPlayerView({
    super.key,
    required this.playerUrl,
    required this.onSendReady,
    required this.onMessage,
    required this.onPageControl,
  });

  final String playerUrl;
  final void Function(PartnerSend send) onSendReady;
  final void Function(Object? raw) onMessage;
  final void Function(PlayerPageControl page) onPageControl;

  @override
  State<PlatformPlayerView> createState() => _PlatformPlayerViewState();
}

class _PlatformPlayerViewState extends State<PlatformPlayerView> {
  static int _seq = 0;
  late final String _viewType = 'twai-player-view-${_seq++}';
  late final String _origin;
  late final web.HTMLIFrameElement _iframe;
  JSFunction? _listener;

  @override
  void initState() {
    super.initState();
    _origin = Uri.parse(widget.playerUrl).origin;
    _iframe = web.HTMLIFrameElement()
      ..src = widget.playerUrl
      ..allow = 'microphone; autoplay'
      ..title = 'Avatar';
    _iframe.style
      ..border = '0'
      ..width = '100%'
      ..height = '100%';
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (int _) => _iframe);
    _listener = ((web.MessageEvent e) {
      if (e.origin != _origin) return;
      final src = e.source;
      final win = _iframe.contentWindow;
      if (src == null || win == null || !src.strictEquals(win).toDart) return;
      widget.onMessage(e.data.dartify());
    }).toJS;
    web.window.addEventListener('message', _listener);
    widget.onSendReady((message) {
      _iframe.contentWindow?.postMessage(message.jsify(), _origin.toJS);
    });
    widget.onPageControl(PlayerPageControl(
      // A blank frame is not the player's origin, so nothing it could post
      // gets through, and nothing sent to the player's origin reaches it.
      unload: () => _iframe.src = 'about:blank',
      reload: () => _iframe.src = widget.playerUrl,
    ));
  }

  @override
  void dispose() {
    final l = _listener;
    if (l != null) web.window.removeEventListener('message', l);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: _viewType);
}
