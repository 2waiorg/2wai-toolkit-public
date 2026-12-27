// iOS and Android: the player in the system WebView.
//
// The page talks to the app through a JavaScript channel named `TwaiHost`,
// which only this app can inject into the player's window, and the app talks
// back by calling `window.__twaiPartnerDeliver(json)`. Navigation is pinned to
// the player's origin, so the microphone grant below only ever reaches the
// player. Media may play without a tap (the host tells the player so with
// `autostart`), which is what lets the avatar greet first.
//
// App setup: iOS needs NSMicrophoneUsageDescription in Info.plist and iOS
// 14.3 or later (WebRTC in WKWebView); Android needs RECORD_AUDIO and
// INTERNET in AndroidManifest.xml.
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../navigation.dart';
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
  late final WebViewController _controller;
  late final String _origin;

  @override
  void initState() {
    super.initState();
    _origin = Uri.parse(widget.playerUrl).origin;

    PlatformWebViewControllerCreationParams params = const PlatformWebViewControllerCreationParams();
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    }
    _controller = WebViewController.fromPlatformCreationParams(
      params,
      onPermissionRequest: (request) {
        // Microphone only (Call mode). Navigation is pinned to the player,
        // so this grant cannot reach any other page.
        if (request.types.length == 1 && request.types.contains(WebViewPermissionResourceType.microphone)) {
          request.grant();
        } else {
          request.deny();
        }
      },
    );
    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      platform.setMediaPlaybackRequiresUserGesture(false);
    }
    _controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        // Never `uri.origin` directly here: it throws on about: and blob:
        // URLs, which the player's own frames use.
        onNavigationRequest: (request) => playerNavigationAllowed(request.url, _origin)
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
      ))
      ..addJavaScriptChannel('TwaiHost', onMessageReceived: (m) => widget.onMessage(m.message))
      ..loadRequest(Uri.parse(widget.playerUrl));

    widget.onSendReady((message) {
      // A JSON string literal inside the call, so nothing in the message is
      // ever evaluated as code.
      final literal = jsonEncode(jsonEncode(message));
      _controller.runJavaScript(
        'window.__twaiPartnerDeliver && window.__twaiPartnerDeliver($literal)',
      );
    });
    widget.onPageControl(PlayerPageControl(
      // about:blank is allowed by the navigation pin (playerNavigationAllowed).
      unload: () => _controller.loadRequest(Uri.parse('about:blank')),
      reload: () => _controller.loadRequest(Uri.parse(widget.playerUrl)),
    ));
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _controller);
}
