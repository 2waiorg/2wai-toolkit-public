import 'package:flutter/widgets.dart';

import '../partner_host.dart';
import '../player_page.dart';

/// Platforms with neither a browser nor a system WebView.
class PlatformPlayerView extends StatelessWidget {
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
  Widget build(BuildContext context) =>
      const Center(child: Text('The 2wai avatar player is not available on this platform.'));
}
