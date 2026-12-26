// TwaiPlayerMic with the toolkit's real TwaiMicButton, a fake Transcriber,
// and a PartnerHost standing in for the WebView.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twai_avatar_sdk/twai_avatar_sdk.dart'
    show TwaiMicButton, Transcriber, TranscriptEvent, TranscriberError;
import 'package:twai_avatar_sdk_player_view/src/player_view.dart' show attachPlayerHost, syncPlayerReady;
import 'package:twai_avatar_sdk_player_view/twai_avatar_sdk_player_view.dart';

class FakeTranscriber implements Transcriber {
  final _transcripts = StreamController<TranscriptEvent>.broadcast();
  final _errors = StreamController<TranscriberError>.broadcast();
  final calls = <String>[];
  bool _available = false;

  void hear(String text, {bool isFinal = true}) => _transcripts.add(TranscriptEvent(text: text, isFinal: isFinal));

  @override
  Future<bool> initialize() async => _available = true;
  @override
  bool get isAvailable => _available;
  @override
  Future<void> start() async => calls.add('start');
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> cancel() async => calls.add('cancel');
  @override
  Stream<TranscriptEvent> get transcripts => _transcripts.stream;
  @override
  Stream<TranscriberError> get errors => _errors.stream;
  @override
  Future<void> dispose() async {
    await _transcripts.close();
    await _errors.close();
  }
}

class Rig {
  final sent = <Map<String, Object?>>[];
  final controller = TwaiPlayerController();
  late final PartnerHost host = PartnerHost(
    send: sent.add,
    mint: () async => throw UnimplementedError(),
    onEvent: (e) {
      if (e is TwaiPlayerLoaded) syncPlayerReady(controller);
    },
  );

  Rig() {
    host.configure(
      look: const TwaiPartnerLook(id: 'gen-abc', name: 'Kara', idleUrl: 'https://cdn.example.com/i.mp4'),
      session: const TwaiPlayerSession(sessionKey: 'k1'),
      autostart: false,
    );
    attachPlayerHost(controller, host);
  }

  Future<void> playerLoads() => host.onPlayerMessage({'type': 'TWAI_PARTNER_READY', 'v': 1, 'caps': <String>[]});

  List<String> get sentText => [for (final m in sent) if (m['type'] == 'TWAI_SEND') m['text'] as String];
}

void main() {
  late FakeTranscriber stt;
  late Rig rig;
  late List<String> undelivered;
  late bool appEnabled;

  setUp(() {
    stt = FakeTranscriber();
    rig = Rig();
    undelivered = [];
    appEnabled = true;
  });

  Widget app() => MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => TwaiPlayerMic(
              controller: rig.controller,
              enabled: appEnabled,
              onUndelivered: undelivered.add,
              builder: (context, mic) => TwaiMicButton(
                transcriber: stt,
                enabled: mic.enabled,
                onTranscript: mic.send,
              ),
            ),
          ),
        ),
      );

  bool enabled(WidgetTester t) => t.widget<TwaiMicButton>(find.byType(TwaiMicButton)).enabled;

  testWidgets('disabled until the player is ready, then sends the words as TWAI_SEND', (t) async {
    await t.pumpWidget(app());
    await t.pump();
    expect(enabled(t), isFalse);

    await t.tap(find.byType(TwaiMicButton));
    await t.pump();
    expect(stt.calls, isEmpty, reason: 'a disabled mic refuses the tap');

    await rig.playerLoads();
    await t.pump();
    expect(rig.controller.isReady, isTrue);
    expect(enabled(t), isTrue);

    await t.tap(find.byType(TwaiMicButton));
    await t.pump();
    expect(stt.calls, ['start']);
    stt.hear('is it', isFinal: false);
    stt.hear('  is it dishwasher safe  ');
    await t.pump();
    expect(rig.sentText, ['is it dishwasher safe']);
    expect(undelivered, isEmpty);
  });

  testWidgets('empty words are not sent', (t) async {
    await rig.playerLoads();
    await t.pumpWidget(app());
    await t.pump();
    await t.tap(find.byType(TwaiMicButton));
    await t.pump();
    stt.hear('   ');
    await t.pump();
    expect(rig.sentText, isEmpty);
    expect(undelivered, isEmpty);
  });

  testWidgets('words over 1,000 characters are cut to the player cap', (t) async {
    await rig.playerLoads();
    await t.pumpWidget(app());
    await t.pump();
    await t.tap(find.byType(TwaiMicButton));
    await t.pump();
    stt.hear('w' * 1500);
    await t.pump();
    expect(rig.sentText.single.length, kTwaiMaxSendChars);
  });

  testWidgets('the app can turn the mic off; a capture in flight is cancelled', (t) async {
    await rig.playerLoads();
    late StateSetter set;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          set = setState;
          return TwaiPlayerMic(
            controller: rig.controller,
            enabled: appEnabled,
            builder: (context, mic) => TwaiMicButton(transcriber: stt, enabled: mic.enabled, onTranscript: mic.send),
          );
        }),
      ),
    ));
    await t.pump();
    await t.tap(find.byType(TwaiMicButton));
    await t.pump();
    expect(stt.calls, ['start']);
    set(() => appEnabled = false);
    await t.pump();
    expect(enabled(t), isFalse);
    expect(stt.calls, ['start', 'cancel']);
  });

  testWidgets('detached from the player: disabled again, and late words are reported undelivered', (t) async {
    await rig.playerLoads();
    await t.pumpWidget(app());
    await t.pump();
    final send = t.widget<TwaiMicButton>(find.byType(TwaiMicButton)).onTranscript;

    attachPlayerHost(rig.controller, null); // the view was disposed
    expect(rig.controller.isReady, isFalse);
    // The readiness change lands in a microtask, then the rebuild.
    await t.pump();
    await t.pump();
    expect(enabled(t), isFalse);

    // A transcript that lands after the player went away.
    send('hello?');
    expect(rig.sentText, isEmpty);
    expect(undelivered, ['hello?']);
  });

  test('readiness changes after the frame, never synchronously', () async {
    final r = Rig();
    final seen = <bool>[];
    r.controller.readiness.addListener(() => seen.add(r.controller.readiness.value));
    final loading = r.playerLoads();
    expect(r.controller.isReady, isTrue);
    expect(seen, isEmpty);
    await loading;
    await Future<void>.delayed(Duration.zero);
    expect(seen, [true]);
  });
}
