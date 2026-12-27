// The smallest possible 2wai Avatar app on Transport 0 (LiveKit).
//
// This file is the whole app. It's the minimum-viable-integration
// reference — one screen, one TwaiTransport0Player, one send button.
// Every line is load-bearing. Read this end-to-end first.
//
// Migrated from Adapter 1 (penthouse-staging MSE-over-WS) 2026-09-04
// after ADR-049 retired MSE. Same shape as enlighten, stripped to the bone.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:twai_avatar_sdk/twai_avatar_sdk.dart';
import 'package:twai_avatar_sdk_livekit/transport0.dart' as t0;

// The consumer-owned inputs, all from --dart-define.
const _kMintProxyUrl = String.fromEnvironment(
  'MINT_PROXY_URL',
  defaultValue: 'http://localhost:8787',
);
// Required, no default: the `gen-...` id of an avatar your key can mint
// (the `avatar_id` from GET /v1/avatars/{owner}/{name}, the catalog). It must
// also be in the mint proxy's ALLOWED_AVATAR_IDS.
const _kAvatarId = String.fromEnvironment('AVATAR_ID');
// Optional: the looping idle video shown before and between replies (the
// catalog's `idle_url` for the same avatar). Unset → a black frame until
// the avatar is live.
const _kIdleUrl = String.fromEnvironment('IDLE_URL');
// Optional server-side STT endpoint. When set, TwaiMicButton uses
// HttpSttTranscriber; when unset, falls back to DefaultTranscriber
// (browser SpeechRecognition on web / speech_to_text on native).
const _kSttUrl = String.fromEnvironment('STT_URL', defaultValue: '');

void main() => runApp(const HelloAvatarApp());

const _kCatalogDocs = 'https://developers.2wai.ai/guides/catalog-hydrate/';

class HelloAvatarApp extends StatelessWidget {
  const HelloAvatarApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Hello Avatar',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
        home: _kAvatarId.isEmpty ? const _MissingAvatarId() : const _Home(),
      );
}

/// Shown instead of the avatar when AVATAR_ID wasn't passed at build time.
class _MissingAvatarId extends StatelessWidget {
  const _MissingAvatarId();
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Hello Avatar')),
        body: const Padding(
          padding: EdgeInsets.all(24),
          child: SelectableText(
            'AVATAR_ID is not set.\n\n'
            'Run with the gen- id of an avatar your key can mint, for example:\n\n'
            '  flutter run -d chrome --dart-define=AVATAR_ID=gen-...\n\n'
            'Get it from the catalog, GET /v1/avatars/{owner}/{name} (its '
            'avatar_id; for example 2wai/cleopatra): $_kCatalogDocs\n\n'
            'Put the same id in the mint proxy\'s ALLOWED_AVATAR_IDS.',
          ),
        ),
      );
}

class _Home extends StatefulWidget {
  const _Home();
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> with WidgetsBindingObserver {
  late final TwaiApiRestClient _rest;
  late final Transcriber _transcriber;
  final _input = TextEditingController();
  t0.LiveKitEngine? _engine;
  t0.EngineState _state = t0.EngineState.idle;
  bool _speaking = false;
  // The session the current room belongs to (from the mint), so it can be
  // ended with the proxy's DELETE /v1/sessions/{id} instead of being left
  // open until the gateway reaps it.
  String? _sessionId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _rest = TwaiApiRestClient(
      baseUrl: Uri.parse(_kMintProxyUrl),
      credentials: const AnonymousCredentials(),
    );
    _transcriber = _kSttUrl.isNotEmpty
        ? HttpSttTranscriber(endpoint: Uri.parse(_kSttUrl))
        : DefaultTranscriber();
  }

  // The mint closure — the ONLY place the avatar id crosses into the SDK.
  // Called by the widget on mount / reconnect.
  Future<t0.MintResult> _mint() async {
    try {
      final m = await _rest.createLiveKitSession(
          const TwaiApiLiveKitSessionRequest(avatarId: _kAvatarId));
      // A reconnect mints a new room; end the one it replaces.
      final previous = _sessionId;
      _sessionId = m.sessionId;
      if (previous != null) unawaited(_endSession(previous));
      return t0.MintResultEnabled(
        url: m.livekitUrl.toString(),
        token: m.participantToken,
        room: m.roomName,
        chat: m.chat,
      );
    } on TwaiApiRateLimitedException catch (e) {
      throw t0.MintRateLimited(e.retryAfterSeconds ?? 60);
    } catch (e) {
      throw t0.MintUnavailable('gateway mint failed: $e', cause: e);
    }
  }

  /// DELETE /v1/sessions/{id} through the mint proxy. Best effort: if it
  /// doesn't arrive (tab closed, offline) the gateway reaps the room later.
  Future<void> _endSession(String id) async {
    try {
      await _rest.deleteSession(id);
    } catch (_) {}
  }

  // Ends the room when the app is being torn down, where dispose() may not
  // run. Not on `paused`: TwaiTransport0Player mints only on mount and on a
  // manual reconnect, so a room ended on pause would come back dead.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      final id = _sessionId;
      _sessionId = null;
      if (id != null) unawaited(_endSession(id));
    }
  }

  Future<void> _send() async {
    final e = _engine;
    if (e == null || _state != t0.EngineState.ready) return;
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    try {
      await e.send(text);
    } catch (_) {
      // fire-and-forget in the minimal demo; enlighten shows how to
      // surface errors in-UI.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // TwaiTransport0Player owns and disposes the engine it hands to
    // us via onEngine. The session, REST client + text controller are ours.
    // End the session first, then close the client it is sent on.
    final id = _sessionId;
    _sessionId = null;
    unawaited((id == null ? Future<void>.value() : _endSession(id))
        .whenComplete(_rest.close));
    _input.dispose();
    unawaited(_transcriber.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _state == t0.EngineState.ready;
    return Scaffold(
      appBar: AppBar(title: const Text('Hello Avatar')),
      // Top-level Listener lifts browser autoplay for the LiveKit audio
      // track on the first tap. Required on web; harmless on native.
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
          final e = _engine;
          if (e != null) unawaited(e.resumePlayback());
        },
        child: Column(
          children: [
            Expanded(
              child: AspectRatio(
                aspectRatio: 9 / 16,
                // The whole avatar experience — idle video, LiveKit
                // tracks, fade transitions — is this one widget.
                child: t0.TwaiTransport0Player(
                  mint: _mint,
                  idleBuilder: _kIdleUrl.isEmpty
                      ? null
                      : (ctx) =>
                          NetworkVideoIdle(Uri.parse(_kIdleUrl)).build(ctx),
                  onEngine: (e) => setState(() => _engine = e),
                  onState: (s) => setState(() => _state = s),
                  // Mic-feedback mitigation: disable the mic while the
                  // avatar is talking (hot-mic loop guard).
                  onSpeaking: (e) {
                    if (mounted) setState(() => _speaking = e.active);
                  },
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        decoration: InputDecoration(
                          hintText: ready ? 'Say something…' : 'Connecting…',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Hold to speak. Final transcript populates the
                    // field + fires send() immediately.
                    TwaiMicButton(
                      transcriber: _transcriber,
                      enabled: ready && !_speaking,
                      onTranscript: (text) {
                        _input.text = text;
                        _send();
                      },
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      onPressed: ready ? _send : null,
                      icon: const Icon(Icons.send),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
