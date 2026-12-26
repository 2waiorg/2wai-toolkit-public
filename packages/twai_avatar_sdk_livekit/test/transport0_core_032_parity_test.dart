/// Transport 0 against `@twai/core` 0.3.2 (the engine avatar-player ships,
/// vendor/twai-core-0.3.2.tgz):
///
///   - the `lk.agent.state` ready gate (avatar-player bcd7ef3, v152; the
///     ready cases mirror avatar-player src/warm/readySignal.test.ts);
///   - `host_tools` / `avatar_state_block` in the chat turn, under the
///     `TwaiApiChatContract` send rule;
///   - the user/agent `lk.transcription` split (the classification and
///     session rows mirror twai-web-sdk PR #4
///     conformance/vectors/livekit/call-mode.json, whose logic 0.3.2
///     ships unchanged).
///
/// The engine-level groups drive the real [LiveKitEngine] through a fake
/// room (`roomFactory`), fake participants and tracks, and real
/// `TextStreamReader`s fed by a local chunk controller. Nothing here opens
/// a socket.
// ignore_for_file: implementation_imports
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:livekit_client/src/proto/livekit_models.pb.dart'
    show DataStream_Chunk;
import 'package:twai_avatar_sdk_core/twai_avatar_sdk_core.dart'
    show TwaiApiChatContract, TwaiApiChatFormat, TwaiApiLiveKitMint;
import 'package:twai_avatar_sdk_livekit/src/transport0/engine_lifecycle.dart';
import 'package:twai_avatar_sdk_livekit/src/transport0/envelope.dart';
import 'package:twai_avatar_sdk_livekit/src/transport0/session_data.dart';
import 'package:twai_avatar_sdk_livekit/transport0.dart' as t0;

const _agent = 'livealman-agent-abc';
const _local = 'viewer-1';
const _room = 'ppstg-test-0123456789ab';

void main() {
  group('ready gate (lifecycle, fake scheduler)', () {
    late _Scheduler scheduler;
    late List<String> ready;
    late List<String> agentStates;
    late List<String> order;
    late bool closed;
    late LiveKitEngineLifecycle lifecycle;

    setUp(() {
      scheduler = _Scheduler();
      ready = [];
      agentStates = [];
      order = [];
      closed = false;
      lifecycle = LiveKitEngineLifecycle(
        isClosed: () => closed,
        onState: (_) {},
        onNotice: (_) {},
        onWarming: (_) {},
        onReady: (e) {
          ready.add(e.room);
          order.add('ready');
        },
        onSpeaking: (_) {},
        onAgentState: (e) {
          agentStates.add(e.state);
          order.add('agent:${e.state}');
        },
        schedule: scheduler.schedule,
      );
      lifecycle.joined(agentAlreadyPresent: true, roomName: _room);
    });

    test('is ready at once when the agent has already started', () {
      lifecycle.noteAgent(_agent, {'lk.agent.state': 'listening'});
      lifecycle.rendererReady(_room);
      expect(ready, [_room]);
      expect(lifecycle.ready, isTrue);
    });

    test('waits for the agent to start, then is ready without the full grace',
        () {
      lifecycle.noteAgent(_agent, {'lk.agent.state': 'initializing'});
      lifecycle.rendererReady(_room);
      scheduler.elapse(const Duration(milliseconds: 100));
      expect(ready, isEmpty);
      expect(lifecycle.ready, isFalse);

      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': 'listening'});
      expect(ready, [_room]);
      // The agent's state is reported before the room it made ready.
      expect(order, ['agent:initializing', 'agent:listening', 'ready']);
      scheduler.elapse(liveKitSendGrace * 2);
      expect(ready, [_room]);
    });

    test('falls back to the 1.2 s grace for an agent that reports no state',
        () {
      lifecycle.noteAgent(_agent, const {});
      lifecycle.rendererReady(_room);
      scheduler.elapse(liveKitSendGrace - const Duration(milliseconds: 1));
      expect(ready, isEmpty);
      scheduler.elapse(const Duration(milliseconds: 1));
      expect(ready, [_room]);
      expect(lifecycle.agentState, isNull);
    });

    test('a started agent with no video yet is not ready', () {
      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': 'listening'});
      scheduler.elapse(liveKitSendGrace * 2);
      expect(ready, isEmpty);
      expect(lifecycle.agentState, 'listening');
    });

    test("does not carry one agent's state over to the next agent", () {
      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': 'listening'});
      // A different agent, whose attributes have not arrived yet.
      lifecycle.noteAgent('livealman-agent-other', const {});
      lifecycle.rendererReady(_room);
      expect(ready, isEmpty);
      expect(lifecycle.agentState, isNull);
      scheduler.elapse(liveKitSendGrace);
      expect(ready, [_room]);
    });

    test('a session closed during the wait never becomes ready', () {
      lifecycle.noteAgent(_agent, {'lk.agent.state': 'initializing'});
      lifecycle.rendererReady(_room);
      closed = true;
      lifecycle.close();
      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': 'listening'});
      scheduler.elapse(liveKitSendGrace * 2);
      expect(ready, isEmpty);
      expect(lifecycle.agentState, isNull);
    });

    test('thinking and speaking count as started; initializing does not', () {
      for (final state in ['thinking', 'speaking']) {
        final s = _Scheduler();
        final got = <String>[];
        final l = LiveKitEngineLifecycle(
          isClosed: () => false,
          onState: (_) {},
          onNotice: (_) {},
          onWarming: (_) {},
          onReady: (e) => got.add(e.room),
          onSpeaking: (_) {},
          schedule: s.schedule,
        );
        l.noteAgent(_agent, {'lk.agent.state': state});
        l.rendererReady(_room);
        expect(got, [_room], reason: state);
      }
      expect(liveKitAgentStartedStates.contains('initializing'), isFalse);
    });

    test('reconnecting drops a pending settle; the reconnect re-runs it', () {
      lifecycle.noteAgent(_agent, {'lk.agent.state': 'initializing'});
      lifecycle.rendererReady(_room);
      lifecycle.reconnecting(_room);
      // The old room's settle window must not fire into the reconnect.
      scheduler.elapse(liveKitSendGrace);
      expect(ready, isEmpty);
      // A state arriving while reconnecting has no video to make ready.
      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': 'listening'});
      expect(ready, isEmpty);
      lifecycle.reconnected(roomName: _room, hasVideo: true);
      expect(ready, [_room]);
    });

    test('agent state is emitted on change only, and empty is ignored', () {
      lifecycle.noteAgent(_agent, {'lk.agent.state': 'listening'});
      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': 'listening'});
      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': ''});
      lifecycle.agentAttributesChanged(_agent, {'lk.agent.state': 'thinking'});
      expect(agentStates, ['listening', 'thinking']);
    });
  });

  group('send rule (TwaiApiChatContract)', () {
    TwaiApiChatContract contract(String format, {String topic = 'lk.chat'}) =>
        TwaiApiChatContract.fromJson({
          'send_topic': topic,
          'format': format,
          'reply_topic': 'lk.transcription',
        });

    test('format text, nothing extra: the plain words', () {
      final p = buildLiveKitChatPublish('hi there', chat: contract('text'));
      expect(p.encoding, LiveKitChatEncoding.text);
      expect(p.payload, 'hi there');
      expect(p.topic, 'lk.chat');
    });

    test('format text with avatar_state_block: the v1 envelope', () {
      final p = buildLiveKitChatPublish('hi',
          chat: contract('text'), avatarStateBlock: 'wearing: red jacket');
      expect(p.encoding, LiveKitChatEncoding.envelope);
      final body = jsonDecode(p.payload) as Map<String, dynamic>;
      expect(body['v'], 1);
      expect(body['text'], 'hi');
      expect(body['avatar_state_block'], 'wearing: red jacket');
      expect(body['request_id'], isA<String>());
      expect(body.containsKey('host_tools'), isFalse);
    });

    test('format text with host_tools: the v1 envelope carrying them', () {
      final tools = [
        {
          'name': 'host_add_to_cart',
          'description': 'Add the product on screen to the cart',
          'parameters': [
            {'name': 'sku', 'type': 'string', 'required': true},
          ],
        },
      ];
      final p = buildLiveKitChatPublish('add it',
          chat: contract('text'), hostTools: tools);
      expect(p.encoding, LiveKitChatEncoding.envelope);
      final body = jsonDecode(p.payload) as Map<String, dynamic>;
      expect(body['host_tools'], tools);
      expect(body.containsKey('avatar_state_block'), isFalse);
    });

    test('format unknown, json-v1, a future format, or no contract: envelope',
        () {
      for (final chat in [
        contract('unknown'),
        contract('json-v1'),
        contract('json-v2'),
        TwaiApiChatContract.fallback,
        null,
      ]) {
        final p = buildLiveKitChatPublish('hi', chat: chat);
        expect(p.encoding, LiveKitChatEncoding.envelope,
            reason: chat?.formatRaw ?? 'no contract');
        expect((jsonDecode(p.payload) as Map)['text'], 'hi');
      }
      expect(contract('json-v2').format, TwaiApiChatFormat.unknown);
    });

    test('empty block and empty tool list are omitted, so text stays text', () {
      final p = buildLiveKitChatPublish('hi',
          chat: contract('text'), avatarStateBlock: '', hostTools: const []);
      expect(p.encoding, LiveKitChatEncoding.text);
      expect(p.payload, 'hi');
    });

    test('any other extra field also forces the envelope', () {
      final p = buildLiveKitChatPublish('hi',
          chat: contract('text'), extra: {'locale': 'en-US'});
      expect(p.encoding, LiveKitChatEncoding.envelope);
      expect((jsonDecode(p.payload) as Map)['locale'], 'en-US');
    });

    test("the engine's v, request_id and text win over extra", () {
      final p = buildLiveKitChatPublish('real',
          extra: {'v': 0, 'request_id': 'forged', 'text': 'forged'});
      final body = jsonDecode(p.payload) as Map<String, dynamic>;
      expect(body['v'], 1);
      expect(body['text'], 'real');
      expect(body['request_id'], isNot('forged'));
    });

    test('the typed fields win over the same keys in extra', () {
      final p = buildLiveKitChatPublish('hi',
          extra: {'avatar_state_block': 'stale'}, avatarStateBlock: 'fresh');
      expect((jsonDecode(p.payload) as Map)['avatar_state_block'], 'fresh');
    });

    test('the send topic comes from the contract', () {
      final p = buildLiveKitChatPublish('hi',
          chat: contract('text', topic: 'lk.chat.v2'));
      expect(p.topic, 'lk.chat.v2');
    });

    test('host_tools over the caps throws ArgumentError', () {
      final nine = List.generate(
          9, (i) => <String, Object?>{'name': 'host_t$i', 'description': ''});
      expect(() => buildLiveKitChatPublish('hi', hostTools: nine),
          throwsArgumentError);
      final huge = [
        <String, Object?>{'name': 'host_big', 'description': 'x' * 8001},
      ];
      expect(() => buildLiveKitChatPublish('hi', hostTools: huge),
          throwsArgumentError);
      final eight = List.generate(
          8, (i) => <String, Object?>{'name': 'host_t$i', 'description': ''});
      expect(() => buildLiveKitChatPublish('hi', hostTools: eight),
          returnsNormally);
    });

    test('MintResultEnabled.fromTwaiApiMint carries the chat contract', () {
      final mint = TwaiApiLiveKitMint.fromJson({
        'session_id': 'ses_1',
        'livekit_url': 'wss://lk.example.test',
        'room_name': 'livealman-abc',
        'participant_token': 'tok',
        'chat': {
          'send_topic': 'lk.chat',
          'format': 'text',
          'reply_topic': 'lk.transcription',
        },
      });
      final result = t0.MintResultEnabled.fromTwaiApiMint(mint);
      expect(result.url, 'wss://lk.example.test');
      expect(result.token, 'tok');
      expect(result.room, 'livealman-abc');
      expect(result.chat!.format, TwaiApiChatFormat.text);
    });
  });

  group('transcription classification (call-mode.json rows)', () {
    final rows = <(
      String,
      String,
      Map<String, String>?,
      List<String>,
      LiveKitTranscriptionRoute
    )>[
      (
        'our_identity_is_the_user',
        'viewer-conformance',
        null,
        [],
        LiveKitTranscriptionRoute.user
      ),
      (
        'the_agent_identity_tagged_with_our_mic_is_the_user',
        'livealman-agent-1',
        {
          'lk.transcribed_track_id': 'TR_mic_live',
          'lk.segment_id': 'SG_1',
          'lk.transcription_final': 'false',
        },
        ['TR_mic_live'],
        LiveKitTranscriptionRoute.user
      ),
      (
        'a_mic_published_earlier_still_counts',
        'livealman-agent-1',
        {
          'lk.transcribed_track_id': 'TR_mic_earlier',
          'lk.transcription_final': 'true',
        },
        ['TR_mic_live', 'TR_mic_earlier'],
        LiveKitTranscriptionRoute.user
      ),
      (
        'a_foreign_track_id_is_the_agent',
        'livealman-agent-1',
        {'lk.transcribed_track_id': 'TR_agent_audio'},
        ['TR_mic_live'],
        LiveKitTranscriptionRoute.agent
      ),
      (
        'an_agent_stream_without_attributes_is_the_agent',
        'livealman-agent-1',
        null,
        ['TR_mic_live'],
        LiveKitTranscriptionRoute.agent
      ),
      (
        'an_empty_track_id_matches_nothing',
        'livealman-agent-1',
        {'lk.transcribed_track_id': ''},
        [''],
        LiveKitTranscriptionRoute.agent
      ),
    ];
    for (final (name, identity, attributes, sids, route) in rows) {
      test(name, () {
        expect(
          classifyLiveKitTranscription(
            identity: identity,
            attributes: attributes,
            localIdentity: 'viewer-conformance',
            localTrackSids: sids,
          ),
          route,
        );
      });
    }
  });

  group('transcription split (dispatcher, fake text streams)', () {
    late List<Map<String, Object?>> events;
    late LiveKitSessionDataDispatcher dispatcher;

    setUp(() {
      events = [];
      dispatcher = LiveKitSessionDataDispatcher(
        agentIdentityPrefix: 'livealman-agent-',
        keepTags: () => false,
        onSpeaking: (_) {},
        onReplyStart: (e) =>
            events.add({'event': 'reply:start', 'replyId': e.replyId}),
        onReplyText: (e) => events
            .add({'event': 'reply:text', 'replyId': e.replyId, 'text': e.text}),
        onReplyComplete: (e) => events.add({
          'event': 'reply:complete',
          'replyId': e.replyId,
          'text': e.text,
          'kind': e.kind.name,
        }),
        onControl: (_) {},
        onTranscript: (e) => events.add({
          'event': 'transcript',
          'participant': e.participant,
          'text': e.text,
          'final': e.finalChunk,
        }),
        onUserTranscript: (e) => events.add({
          'event': 'user:transcript',
          'segmentId': e.segmentId,
          'text': e.text,
          'final': e.isFinal,
        }),
      );
    });

    Future<void> stream(
      String id,
      String identity,
      List<String> chunks, {
      Map<String, String> attributes = const {},
      List<String> localTrackSids = const ['TR_mic_live'],
      Object? failsWith,
    }) =>
        dispatcher.consumeTranscription(
          id: id,
          participantIdentity: identity,
          attributes: () => attributes,
          localParticipantIdentity: 'viewer-conformance',
          localTrackSids: localTrackSids,
          chunks: () async* {
            yield* Stream.fromIterable(chunks);
            if (failsWith != null) throw failsWith;
          }(),
        );

    test('user_speech_tagged_with_our_mic_never_renders_as_a_reply', () async {
      await stream('S1', 'livealman-agent-1', [
        'what is'
      ], attributes: {
        'lk.transcribed_track_id': 'TR_mic_live',
        'lk.segment_id': 'SG_1',
        'lk.transcription_final': 'false',
      });
      await stream('S2', 'livealman-agent-1', [
        'what is ',
        'your name'
      ], attributes: {
        'lk.transcribed_track_id': 'TR_mic_live',
        'lk.segment_id': 'SG_1',
        'lk.transcription_final': 'true',
      });
      expect(events, [
        {
          'event': 'user:transcript',
          'segmentId': 'SG_1',
          'text': 'what is',
          'final': false,
        },
        {
          'event': 'user:transcript',
          'segmentId': 'SG_1',
          'text': 'what is your name',
          'final': true,
        },
      ]);
    });

    test('a_local_identity_stream_is_now_a_caption_not_dropped', () async {
      await stream('S3', 'viewer-conformance', ['hello'],
          localTrackSids: const []);
      expect(events, [
        {
          'event': 'user:transcript',
          'segmentId': 'S3',
          'text': 'hello',
          'final': false,
        },
      ]);
    });

    test('an_agent_stream_keeps_the_fallback_reply_path', () async {
      await stream('A1', 'livealman-agent-1', ['[flirty]Hi ', 'there'],
          attributes: {'lk.segment_id': 'SG_9'});
      expect(events, [
        {'event': 'reply:start', 'replyId': 'A1'},
        {'event': 'reply:text', 'replyId': 'A1', 'text': 'Hi '},
        {
          'event': 'transcript',
          'participant': 'livealman-agent-1',
          'text': 'Hi ',
          'final': false,
        },
        {'event': 'reply:text', 'replyId': 'A1', 'text': 'Hi there'},
        {
          'event': 'transcript',
          'participant': 'livealman-agent-1',
          'text': 'Hi there',
          'final': false,
        },
        {
          'event': 'reply:complete',
          'replyId': 'A1',
          'text': 'Hi there',
          'kind': 'end',
        },
        {
          'event': 'transcript',
          'participant': 'livealman-agent-1',
          'text': 'Hi there',
          'final': true,
        },
      ]);
    });

    test('a user stream that fails part-way emits nothing', () async {
      await stream('S4', 'viewer-conformance', ['half a'],
          failsWith: StateError('reset'));
      expect(events, isEmpty);
    });

    test('a user stream does not latch or reset the reply protocol', () async {
      dispatcher.receiveData(
        topic: '2wai.reply',
        participantIdentity: 'livealman-agent-1',
        payload: utf8.encode('{"v":1,"reply_id":"r-1","seq":0,"kind":"start"}'),
      );
      expect(dispatcher.sawReplyProtocol, isTrue);
      await stream('S5', 'viewer-conformance', ['hi']);
      expect(dispatcher.sawReplyProtocol, isTrue);
      expect(events.last['event'], 'user:transcript');
    });
  });

  group('engine (fake room)', () {
    late _FakeRoom room;
    late ValueNotifier<lk.RemoteVideoTrack?> videoSlot;
    late t0.LiveKitEngine engine;
    late List<String> ready;
    late List<String> agentStates;
    late List<t0.UserTranscriptEvent> user;
    late List<t0.TranscriptEvent> agentTranscript;
    late List<String> replyText;

    Future<void> connect({
      TwaiApiChatContract? chat,
      List<_FakeRemoteParticipant> present = const [],
    }) async {
      room = _FakeRoom(present: present);
      videoSlot = ValueNotifier(null);
      engine = t0.LiveKitEngine(t0.LiveKitEngineOptions(
        mint: () async => t0.MintResultEnabled(
            url: 'wss://x', token: 't', room: _room, chat: chat),
        media: t0.LiveKitEngineMedia(videoSlot: videoSlot),
        roomBinding: _FakeBinding(room),
      ));
      ready = [];
      agentStates = [];
      user = [];
      agentTranscript = [];
      replyText = [];
      engine.onReady.listen((e) => ready.add(e.room));
      engine.onAgentState.listen((e) => agentStates.add(e.state));
      engine.onUserTranscript.listen(user.add);
      engine.onTranscript.listen(agentTranscript.add);
      engine.onReplyText.listen((e) => replyText.add(e.text));
      expect(await engine.connect(), t0.ConnectResult.connected);
    }

    tearDown(() async {
      await engine.disconnect();
      await engine.dispose();
    });

    test('ready the moment the video lands when the agent already started',
        () async {
      final agent =
          _FakeRemoteParticipant(_agent, {'lk.agent.state': 'listening'});
      await connect(present: [agent]);
      // Read off the participant at join, before any attribute event.
      expect(engine.agentState, 'listening');
      room.subscribeVideo(agent);
      await pumpEventQueue();
      expect(ready, [_room]);
      expect(engine.isReady, isTrue);
      expect(engine.state.value, t0.EngineState.ready);
    });

    test('video first, then ParticipantAttributesChanged makes it ready',
        () async {
      await connect();
      final agent =
          _FakeRemoteParticipant(_agent, {'lk.agent.state': 'initializing'});
      room.emit(lk.ParticipantConnectedEvent(participant: agent));
      room.subscribeVideo(agent);
      await pumpEventQueue();
      expect(ready, isEmpty);
      expect(engine.isReady, isFalse);
      await expectLater(
          engine.send('too early'), throwsA(isA<t0.SessionNotReady>()));

      agent.attributes = {'lk.agent.state': 'listening'};
      room.emit(lk.ParticipantAttributesChanged(
          participant: agent, attributes: {'lk.agent.state': 'listening'}));
      await pumpEventQueue();
      expect(ready, [_room]);
      expect(agentStates, ['initializing', 'listening']);
    });

    test('an agent that never reports a state is ready after 1.2 s', () async {
      await connect();
      final agent = _FakeRemoteParticipant(_agent, const {});
      room.subscribeVideo(agent);
      await pumpEventQueue();
      expect(ready, isEmpty);
      await Future<void>.delayed(
          liveKitSendGrace + const Duration(milliseconds: 50));
      expect(ready, [_room]);
    });

    test('send follows the contract: text room, plain words on its topic',
        () async {
      final agent =
          _FakeRemoteParticipant(_agent, {'lk.agent.state': 'listening'});
      await connect(
        present: [agent],
        chat: TwaiApiChatContract.fromJson({
          'send_topic': 'lk.chat',
          'format': 'text',
          'reply_topic': 'lk.transcription',
        }),
      );
      room.subscribeVideo(agent);
      await pumpEventQueue();

      await engine.send('hello');
      await engine.send('add it',
          hostTools: [
            {
              'name': 'host_add_to_cart',
              'description': 'Add it',
              'parameters': []
            },
          ],
          avatarStateBlock: 'on screen: sku 42');

      expect(room.local.sent.map((s) => s.$1), ['lk.chat', 'lk.chat']);
      expect(room.local.sent[0].$2, 'hello');
      final envelope = jsonDecode(room.local.sent[1].$2) as Map;
      expect(envelope['v'], 1);
      expect(envelope['text'], 'add it');
      expect(envelope['avatar_state_block'], 'on screen: sku 42');
      expect(
          (envelope['host_tools'] as List).single['name'], 'host_add_to_cart');
    });

    test('send with no contract keeps the envelope', () async {
      final agent =
          _FakeRemoteParticipant(_agent, {'lk.agent.state': 'listening'});
      await connect(present: [agent]);
      room.subscribeVideo(agent);
      await pumpEventQueue();
      await engine.send('hello');
      expect((jsonDecode(room.local.sent.single.$2) as Map)['text'], 'hello');
    });

    test('a bad host_tools list throws before anything is published', () async {
      final agent =
          _FakeRemoteParticipant(_agent, {'lk.agent.state': 'listening'});
      await connect(present: [agent]);
      room.subscribeVideo(agent);
      await pumpEventQueue();
      final nine =
          List.generate(9, (i) => <String, Object?>{'name': 'host_$i'});
      await expectLater(
          engine.send('hi', hostTools: nine), throwsArgumentError);
      expect(room.local.sent, isEmpty);
    });

    test('user speech tagged with our track sid is a caption, not a reply',
        () async {
      await connect();
      room.local.trackPublications['TR_mic_live'] = _FakeLocalPublication();
      final attrs = <String, String>{
        'lk.transcribed_track_id': 'TR_mic_live',
        'lk.segment_id': 'SG_1',
      };
      final s = room.openTranscription('S1', _agent, attrs);
      s.write('what is ');
      s.write('your name');
      // The trailer adds the final flag after the header.
      s.info.attributes = {...attrs, 'lk.transcription_final': 'true'};
      await s.close();
      await pumpEventQueue();

      expect(user, hasLength(1));
      expect(user.single.segmentId, 'SG_1');
      expect(user.single.text, 'what is your name');
      expect(user.single.isFinal, isTrue);
      expect(agentTranscript, isEmpty);
      expect(replyText, isEmpty);
    });

    test('a local-identity stream is a caption (it used to be dropped)',
        () async {
      await connect();
      final s = room.openTranscription('S3', _local, const {});
      s.write('hello');
      await s.close();
      await pumpEventQueue();
      expect(user.single.segmentId, 'S3');
      expect(user.single.isFinal, isFalse);
      expect(replyText, isEmpty);
    });

    test("the agent's own stream stays on the fallback reply path", () async {
      await connect();
      final s = room.openTranscription('A1', _agent, const {});
      s.write('[flirty]Hi ');
      s.write('there');
      await s.close();
      await pumpEventQueue();
      expect(replyText, ['Hi ', 'Hi there']);
      expect(agentTranscript.last.text, 'Hi there');
      expect(agentTranscript.last.finalChunk, isTrue);
      expect(user, isEmpty);
    });

    test('teardown forgets the agent state', () async {
      final agent =
          _FakeRemoteParticipant(_agent, {'lk.agent.state': 'listening'});
      await connect(present: [agent]);
      expect(engine.agentState, 'listening');
      await engine.disconnect();
      expect(engine.agentState, isNull);
    });
  });
}

// ── fakes ──────────────────────────────────────────────────────────

class _Scheduler {
  final _timers = <_Timer>[];
  Duration _now = Duration.zero;

  LiveKitLifecycleTimer schedule(Duration delay, void Function() callback) {
    final timer = _Timer(_now + delay, callback);
    _timers.add(timer);
    return timer;
  }

  void elapse(Duration by) {
    _now += by;
    for (final timer in _timers.toList()) {
      if (timer.active && timer.due <= _now) timer.fire();
    }
  }
}

class _Timer implements LiveKitLifecycleTimer {
  _Timer(this.due, this._callback);
  final Duration due;
  final void Function() _callback;
  bool active = true;

  void fire() {
    active = false;
    _callback();
  }

  @override
  void cancel() => active = false;
}

class _FakeRoom implements lk.Room {
  _FakeRoom({List<_FakeRemoteParticipant> present = const []})
      : _remote = {for (final p in present) p.identity: p};

  @override
  final lk.EventsEmitter<lk.RoomEvent> events =
      lk.EventsEmitter<lk.RoomEvent>();

  final Map<String, _FakeRemoteParticipant> _remote;
  final local = _FakeLocalParticipant(_local);
  final _textHandlers = <String, lk.TextStreamHandler>{};

  @override
  lk.EventsListener<lk.RoomEvent> createListener({bool synchronized = false}) =>
      lk.EventsListener<lk.RoomEvent>(events, synchronized: synchronized);

  @override
  String? get name => _room;

  @override
  UnmodifiableMapView<String, lk.RemoteParticipant> get remoteParticipants =>
      UnmodifiableMapView<String, lk.RemoteParticipant>(_remote);

  @override
  lk.LocalParticipant? get localParticipant => local;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async {}

  @override
  Future<void> disconnect() async {}

  // `emit` is livekit-internal; the fake room is the transport here.
  // ignore: invalid_use_of_internal_member
  void emit(lk.RoomEvent event) => events.emit(event);

  void subscribeVideo(_FakeRemoteParticipant participant) {
    emit(lk.TrackSubscribedEvent(
      participant: participant,
      publication: _FakeRemotePublication(),
      track: _FakeVideoTrack(),
    ));
  }

  /// Opens one `lk.transcription` stream through the real
  /// `TextStreamReader`, as the client does on a stream header.
  _FakeTextStream openTranscription(
    String id,
    String sender,
    Map<String, String> attributes,
  ) {
    final info = lk.TextStreamInfo(
      id: id,
      mimeType: 'text/plain',
      topic: 'lk.transcription',
      timestamp: 0,
      size: 0,
      attributes: attributes,
      sendingParticipantIdentity: sender,
    );
    final controller = StreamController<DataStream_Chunk>();
    final reader = lk.TextStreamReader(
      info,
      lk.DataStreamController<DataStream_Chunk>(
        info: info,
        streamController: controller,
        startTime: 0,
      ),
      null,
    );
    _textHandlers['lk.transcription']!(reader, sender);
    return _FakeTextStream(info, controller);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Routes the engine's extension-method room calls to the fake room.
class _FakeBinding extends t0.LiveKitEngineRoomBinding {
  _FakeBinding(this.room);
  final _FakeRoom room;

  @override
  lk.Room createRoom() => room;

  @override
  void registerTextStreamHandler(
    lk.Room room,
    String topic,
    lk.TextStreamHandler handler,
  ) =>
      this.room._textHandlers[topic] = handler;

  @override
  Future<void> sendText(lk.Room room, String text,
      {required String topic}) async {
    this.room.local.sent.add((topic, text));
  }

  @override
  Future<void> startAudio(lk.Room room) async {}
}

class _FakeTextStream {
  _FakeTextStream(this.info, this._controller);
  final lk.TextStreamInfo info;
  final StreamController<DataStream_Chunk> _controller;

  void write(String text) =>
      _controller.add(DataStream_Chunk(content: utf8.encode(text)));

  Future<void> close() => _controller.close();
}

class _FakeRemoteParticipant implements lk.RemoteParticipant {
  _FakeRemoteParticipant(this.identity, Map<String, String> attributes)
      : _attributes = Map.of(attributes);

  @override
  final String identity;

  Map<String, String> _attributes;
  set attributes(Map<String, String> value) => _attributes = Map.of(value);

  @override
  UnmodifiableMapView<String, String> get attributes =>
      UnmodifiableMapView(_attributes);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLocalParticipant implements lk.LocalParticipant {
  _FakeLocalParticipant(this.identity);

  @override
  final String identity;

  @override
  final Map<String, lk.LocalTrackPublication> trackPublications = {};

  /// (topic, payload) per published turn.
  final sent = <(String, String)>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLocalPublication implements lk.LocalTrackPublication {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRemotePublication implements lk.RemoteTrackPublication {
  @override
  Future<void> setVideoQuality(lk.VideoQuality newValue) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVideoTrack implements lk.RemoteVideoTrack {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
