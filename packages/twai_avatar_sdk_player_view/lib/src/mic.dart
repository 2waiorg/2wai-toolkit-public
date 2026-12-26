/// Your own mic, wired to the hosted player.
///
/// The app listens with its own speech-to-text and hands the words to the
/// player as the visitor's turn (`TWAI_SEND`), exactly as if typed. That is
/// how twai_home_shopping does voice (its `VoiceAskButton`): the player's own
/// Call mode is signed only for rooms the player mints itself, and Developer
/// API rooms are minted by your server.
///
/// This package does not ship a recognizer: one would put a speech plugin
/// and its permission strings into every app that only wants the player.
/// [TwaiPlayerMic] connects any mic control to the player instead, e.g. the
/// toolkit's `TwaiMicButton` (package `twai_avatar_sdk`) with any
/// `Transcriber`.
library;

import 'package:flutter/widgets.dart';

import 'player_view.dart';

/// What [TwaiPlayerMic.builder] gets: whether the mic may be used now, and
/// where its words go.
class TwaiPlayerMicLink {
  const TwaiPlayerMicLink({required this.enabled, required this.send});

  /// True once the player is ready to take a turn
  /// ([TwaiPlayerController.isReady]) and the app has not turned the mic
  /// off ([TwaiPlayerMic.enabled]). Pass it to your mic's `enabled`: a
  /// mic disabled mid-capture should discard what it heard (TwaiMicButton
  /// cancels).
  final bool enabled;

  /// Sends the final words as the visitor's turn. Takes a `String`, so it
  /// fits a `ValueChanged<String>` such as `TwaiMicButton.onTranscript`.
  /// Empty text is ignored; text over 1,000 characters is cut.
  final ValueChanged<String> send;
}

/// Connects a mic control to [TwaiPlayerView] through its [controller].
///
/// ```dart
/// TwaiPlayerMic(
///   controller: _player,
///   onUndelivered: (_) => _say("That didn't reach your host. Try again."),
///   builder: (context, mic) => TwaiMicButton(
///     transcriber: _transcriber,      // e.g. DefaultTranscriber()
///     enabled: mic.enabled,
///     onTranscript: mic.send,
///   ),
/// )
/// ```
///
/// The mic stays disabled until the player has loaded and taken its avatar,
/// and goes disabled again if the view is disposed or swaps controllers.
/// It does not hold the mic while the avatar speaks (twai_home_shopping
/// doesn't either: the visitor taps to talk, and the player answers the
/// newest turn). To hold it, track [TwaiTurnDone] in `onEvent` and pass
/// [enabled].
class TwaiPlayerMic extends StatelessWidget {
  const TwaiPlayerMic({
    super.key,
    required this.controller,
    required this.builder,
    this.enabled = true,
    this.onUndelivered,
  });

  /// The controller given to the [TwaiPlayerView].
  final TwaiPlayerController controller;

  /// Builds the mic control. Rebuilt when [TwaiPlayerMicLink.enabled]
  /// changes.
  final Widget Function(BuildContext context, TwaiPlayerMicLink mic) builder;

  /// The app's own switch, ANDed with the player's readiness.
  final bool enabled;

  /// Called with the words when the player could not take them (it stopped
  /// being ready between the tap and the transcript). twai_home_shopping
  /// says "That didn't reach your host. Try again."
  final ValueChanged<String>? onUndelivered;

  void _send(String text) {
    if (text.trim().isEmpty) return;
    if (!controller.sendText(text)) onUndelivered?.call(text);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: controller.readiness,
        builder: (context, ready, _) => builder(
          context,
          TwaiPlayerMicLink(enabled: ready && enabled, send: _send),
        ),
      );
}
