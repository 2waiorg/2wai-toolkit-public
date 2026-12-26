/// The LiveKit engine — spec §6. Dart port of
/// `packages/core/src/engine.ts` on twai-web-sdk `feat/livekit-engine`,
/// itself a port of PP's production
/// `PenthouseLiveKitTransport` (`clg_pp_payment
/// frontend/src/lean/livekit_transport.ts`).
///
/// **This is a port, not a rewrite.** The lifecycle here carries fixes
/// paid for by a real incident, in which an auto-reconnecting client
/// opened 864 sessions in 48 hours. Six things were changed in Mason's
/// port and nothing else, and this Dart translation carries the same
/// six seams (adapted to Flutter idioms where forced):
///
///   1. `LiveKitEngine(options)` replaces the four-positional-argument
///      constructor.
///   2. Minting is injected. The engine never fetches; hosts pass a
///      zero-arg closure (see `mint_helpers.dart`).
///   3. Callbacks became broadcast streams (`onSpeaking`, `onReady`,
///      `onReplyText`, etc). Plus one additive `onTranscript` stream
///      on the fallback path, and (0.3.2) `onAgentState` and
///      `onUserTranscript`.
///   4. `send(text, {extra})` builds the envelope engine-side, and
///      (0.3.2 parity) picks plain text or the envelope from the room's
///      `TwaiApiChatContract` (see `envelope.dart`).
///   5. The audio pathway is delegated to `livekit_client`'s own
///      remote-audio auto-attach; the Flutter engine has no HTMLAudio
///      element, so there is no two-sink mode. Speaking events remain
///      the sole visibility signal.
///   6. An observable `state`: [state] is a `ValueListenable<EngineState>`.
///
/// **Behaviours that are load-bearing and must not be "cleaned up":**
///
///   - `_closeRoom` sets `_closed = true` BEFORE `room.disconnect()`,
///     so the room's own `Disconnected` handler finds the session
///     already closed and does not re-enter. Every teardown that HAS a
///     room funnels through it, exactly once.
///   - **The engine NEVER reconnects on its own.** It classifies the
///     ending (`agentEnded` vs `transportEnded`), emits `ended`, and
///     stops. What happens next is host policy — that is the incident
///     fix. Host reconnect logic lives in [LiveKitRoomLifecycle].
///   - `adaptiveStream: false, dynacast: false`. A surface that fades
///     the video element to opacity 0 between replies would otherwise
///     have its subscription paused by adaptiveStream, stalling
///     exactly when the next reply arrives.
///   - The reply protocol supersedes fallback transcription
///     (`sawProtocol`), and expression tags are stripped on BOTH paths
///     — the fallback does not go through the reducer, so it cannot
///     inherit the strip.
///
/// **`@twai/core` 0.3.2 parity** (avatar-player bcd7ef3, v152):
///
///   - A room is `ready` when its video is up AND its agent's
///     `lk.agent.state` is `listening` / `thinking` / `speaking`, or
///     [liveKitSendGrace] (1.2 s) after the video for an agent that never
///     reports a state, whichever comes first. A state belongs to the
///     agent that reported it. See [LiveKitEngineLifecycle].
///   - `lk.transcription` streams are split: the user's own speech
///     (our identity, or our track sid in `lk.transcribed_track_id`)
///     goes to [LiveKitEngine.onUserTranscript] and never reaches the
///     reply path; everything else stays on the fallback reply path.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, visibleForTesting;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:twai_avatar_sdk_core/twai_avatar_sdk_core.dart'
    show TwaiApiChatContract;

import 'envelope.dart';
import 'engine_lifecycle.dart';
import 'engine_types.dart';
import 'session_data.dart';

const String _topicTranscription = 'lk.transcription';
const String _defaultAgentPrefix = 'livealman-agent-';

/// `connect()` reached a joined room, or the host's mint said chat is
/// off.
///
/// `connected` is also what a connect() that RACED a disconnect()
/// returns: the session is torn down rather than joined, but the call
/// did its job and the host already knows, because it is the one that
/// called disconnect(). Read [state], not this, to find out whether a
/// session is live.
enum ConnectResult { connected, disabled }

/// The consumer's render surface(s), passed in at engine construction
/// time. The engine writes into these slots — matching Mason's
/// `element.srcObject = new MediaStream([track])` discipline on the JS
/// side. Widget code (`TwaiTransport0Player`) wraps these listenables
/// with `ValueListenableBuilder` around a `VideoTrackRenderer`.
///
/// Two slots because the Flutter renderer needs the [lk.RemoteVideoTrack]
/// as its widget prop, and the widget rebuilds when the value
/// changes. Audio auto-plays via livekit_client's own remote-track
/// pipeline — nothing to bind here.
class LiveKitEngineMedia {
  final ValueNotifier<lk.RemoteVideoTrack?> videoSlot;
  const LiveKitEngineMedia({required this.videoSlot});
}

class LiveKitEngineOptions {
  /// Resolve a room to join. Zero-arg: the host already knows which
  /// avatar it is opening.
  ///
  /// Every rejection propagates out of [LiveKitEngine.connect] by
  /// identity — [MintRateLimited], [MintUnavailable], or anything else
  /// the host throws. The engine does not classify, wrap, or retry,
  /// and a 429 must not be retried behind the user's back (spec §6.2).
  final Future<MintResult> Function() mint;

  /// Where the engine puts the media.
  final LiveKitEngineMedia media;

  /// Identity prefix that marks a participant as our renderer agent.
  /// Defaults to `livealman-agent-`.
  final String agentIdentityPrefix;

  /// Admin review: keep direction tags in the DISPLAYED text.
  final bool Function()? keepTags;

  /// Where a throwing host event handler goes. Defaults to writing
  /// the error and event name to stderr via a `print`. Must not
  /// throw; if it does, it is ignored.
  final void Function(Object err, String event)? onHandlerError;

  /// Test seam: how the engine builds its room and makes the room calls
  /// `livekit_client` implements as extension methods. Production code
  /// leaves the default.
  @visibleForTesting
  final LiveKitEngineRoomBinding roomBinding;

  const LiveKitEngineOptions({
    required this.mint,
    required this.media,
    this.agentIdentityPrefix = _defaultAgentPrefix,
    this.keepTags,
    this.onHandlerError,
    this.roomBinding = const LiveKitEngineRoomBinding(),
  });
}

/// The room calls [LiveKitEngine] makes, behind one seam so unit tests can
/// drive the engine with a fake room. `registerTextStreamHandler`,
/// `sendText` and `startAudio` are extension methods in `livekit_client`
/// (dispatched statically), which a fake `lk.Room` cannot override; the
/// rest of the room surface the engine uses is ordinary members.
@visibleForTesting
class LiveKitEngineRoomBinding {
  const LiveKitEngineRoomBinding();

  lk.Room createRoom() => lk.Room(
        // adaptiveStream / dynacast: false — see library doc for why.
        roomOptions: const lk.RoomOptions(
          adaptiveStream: false,
          dynacast: false,
        ),
      );

  void registerTextStreamHandler(
    lk.Room room,
    String topic,
    lk.TextStreamHandler handler,
  ) =>
      room.registerTextStreamHandler(topic, handler);

  Future<void> sendText(lk.Room room, String text,
      {required String topic}) async {
    final opts = lk.SendTextOptions()..topic = topic;
    await room.localParticipant?.sendText(text, options: opts);
  }

  Future<void> startAudio(lk.Room room) => room.startAudio();
}

/// One avatar chat session over a LiveKit room.
///
/// See the library doc for the six seams and the load-bearing
/// behaviours. The public surface is `connect() → send() → disconnect()`
/// plus the observable [state] and the event streams.
class LiveKitEngine {
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _listener;
  Future<void>? _disconnectFuture;
  bool _closed = false;
  final ValueNotifier<EngineState> _state =
      ValueNotifier<EngineState>(EngineState.idle);
  String? _mintedRoom;
  TwaiApiChatContract? _chat;
  final _tracks = <String, lk.RemoteTrack>{};
  late final LiveKitSessionDataDispatcher _sessionData;
  late final LiveKitEngineLifecycle _lifecycle;

  final _warming = StreamController<WarmingEvent>.broadcast();
  final _ready$ = StreamController<ReadyEvent>.broadcast();
  final _speaking = StreamController<SpeakingActiveEvent>.broadcast();
  final _replyStart = StreamController<ReplyStartEvent>.broadcast();
  final _replyText = StreamController<ReplyTextEvent>.broadcast();
  final _replyComplete = StreamController<ReplyCompleteEvent>.broadcast();
  final _control = StreamController<ControlEvent>.broadcast();
  final _transcript = StreamController<TranscriptEvent>.broadcast();
  final _userTranscript = StreamController<UserTranscriptEvent>.broadcast();
  final _agentState = StreamController<AgentStateEvent>.broadcast();
  final _ended = StreamController<EndedEvent>.broadcast();
  final _notice = StreamController<NoticeEvent>.broadcast();

  final LiveKitEngineMedia _media;
  final String _agentPrefix;
  final bool Function() _keepTags;
  final Future<MintResult> Function() _mint;
  final void Function(Object err, String event) _onHandlerError;
  final LiveKitEngineRoomBinding _rooms;
  LiveKitEngine(LiveKitEngineOptions options)
      : _media = options.media,
        _rooms = options.roomBinding,
        _agentPrefix = options.agentIdentityPrefix,
        _keepTags = (() => options.keepTags?.call() ?? false),
        _mint = options.mint,
        _onHandlerError = options.onHandlerError ??
            ((err, event) {
              // Fallback sink: last line, must not throw.
              // ignore: avoid_print
              print("[twai] engine '$event' handler threw: $err");
            }) {
    _sessionData = LiveKitSessionDataDispatcher(
      agentIdentityPrefix: _agentPrefix,
      keepTags: _keepTags,
      onSpeaking: (event) => _safeEmit(_speaking, event, 'speaking'),
      onReplyStart: (event) => _safeEmit(_replyStart, event, 'reply:start'),
      onReplyText: (event) => _safeEmit(_replyText, event, 'reply:text'),
      onReplyComplete: (event) =>
          _safeEmit(_replyComplete, event, 'reply:complete'),
      onControl: (event) => _safeEmit(_control, event, 'control'),
      onTranscript: (event) => _safeEmit(_transcript, event, 'transcript'),
      onUserTranscript: (event) =>
          _safeEmit(_userTranscript, event, 'user:transcript'),
    );
    _lifecycle = LiveKitEngineLifecycle(
      isClosed: () => _closed,
      onState: (state) => _state.value = state,
      onNotice: (event) => _safeEmit(_notice, event, 'notice'),
      onWarming: (event) => _safeEmit(_warming, event, 'warming'),
      onReady: (event) => _safeEmit(_ready$, event, 'ready'),
      onSpeaking: (event) => _safeEmit(_speaking, event, 'speaking'),
      onAgentState: (event) => _safeEmit(_agentState, event, 'agent:state'),
    );
  }

  /// Where the session is. Note that the `warming` STATE and the
  /// `onWarming` STREAM answer different questions: the stream fires
  /// as soon as a room has been minted (so a host can paint
  /// "connecting…" immediately), while the state means specifically
  /// "the agent is here, the renderer has not painted yet".
  ValueListenable<EngineState> get state => _state;

  /// Convenience getter. `true` once the room is ready (video up, and
  /// the agent reported a started `lk.agent.state` or the settle window
  /// elapsed) and the room hasn't torn down. Deliberately does NOT gate on
  /// `room.connectionState == connected` — that has flaked briefly
  /// under Flutter's client (single tick of `.reconnecting` between
  /// stable frames), causing `send()` to throw [SessionNotReady] even
  /// with a fully-alive session. If the room genuinely can't publish,
  /// `sendText` itself throws downstream.
  bool get isReady => _lifecycle.ready && !_closed && _room != null;

  /// The room this session is joined to, or `null` before [connect]
  /// and after teardown. Hosts correlate their own logs and spend
  /// against it, so it is the minted name — what the token was issued
  /// for — rather than anything read back off the transport.
  ///
  /// Empty string is possible and is not an error: some token
  /// endpoints omit `room` and let the server name it, in which case
  /// the authoritative name only exists on the Room object.
  String? get roomName => _mintedRoom;

  /// The agent's `lk.agent.state` (`initializing`, `listening`,
  /// `thinking`, `speaking`, ...), or null before the agent is seen and
  /// after teardown. Changes also fire [onAgentState].
  String? get agentState => _lifecycle.agentState;

  /// The chat contract this room was minted with
  /// ([MintResultEnabled.chat]), or null.
  TwaiApiChatContract? get chatContract => _chat;

  // ─── Streams ──────────────────────────────────────────────
  Stream<WarmingEvent> get onWarming => _warming.stream;
  Stream<ReadyEvent> get onReady => _ready$.stream;
  Stream<SpeakingActiveEvent> get onSpeaking => _speaking.stream;
  Stream<ReplyStartEvent> get onReplyStart => _replyStart.stream;
  Stream<ReplyTextEvent> get onReplyText => _replyText.stream;
  Stream<ReplyCompleteEvent> get onReplyComplete => _replyComplete.stream;
  Stream<ControlEvent> get onControl => _control.stream;

  /// The agent's reply on the `lk.transcription` fallback path only.
  Stream<TranscriptEvent> get onTranscript => _transcript.stream;

  /// The user's own speech as the agent transcribed it. Never on
  /// [onTranscript] or the reply streams.
  Stream<UserTranscriptEvent> get onUserTranscript => _userTranscript.stream;

  /// `lk.agent.state` changes, on change only.
  Stream<AgentStateEvent> get onAgentState => _agentState.stream;
  Stream<EndedEvent> get onEnded => _ended.stream;
  Stream<NoticeEvent> get onNotice => _notice.stream;

  // ─── Public API ───────────────────────────────────────────

  Future<ConnectResult> connect() async {
    // Not re-entrant. A second connect() on a live session would
    // orphan the first room — still joined, still billing, with
    // nothing holding its reference — which is the shape of the
    // 864-session incident. Retry IS still legal from 'idle', which
    // is where a failed mint and a disabled mint both leave the
    // session; after 'ended' this throws.
    if (_state.value != EngineState.idle) {
      throw StateError(
        "connect() is not re-entrant (state: ${_state.value.name}); "
        "create a new engine, or retry only from 'idle'",
      );
    }
    // state -> minting: the host's closure is in flight.
    _state.value = EngineState.minting;
    MintResult minted;
    try {
      minted = await _mint();
    } catch (err) {
      // state -> idle: nothing was constructed, so the session is
      // exactly where it started. A disconnect() that landed mid-mint
      // already ended this session, and that verdict wins.
      if (!_closed) _state.value = EngineState.idle;
      rethrow;
    }
    // disconnect() while the mint was in flight — the host has
    // already given up on this session.
    if (_closed) return ConnectResult.connected;
    if (minted is MintResultDisabled) {
      // state -> idle: a real outcome, not a failure — chat is off.
      _state.value = EngineState.idle;
      return ConnectResult.disabled;
    }
    final enabled = minted as MintResultEnabled;
    _mintedRoom = enabled.room;
    _chat = enabled.chat;
    _safeEmit(_warming, WarmingEvent(room: enabled.room), 'warming');
    // state -> joining: from here until the agent is seen.
    _state.value = EngineState.joining;

    final room = _rooms.createRoom();
    _room = room;
    final listener = room.createListener();
    _listener = listener;

    _wireEvents(listener, room);

    try {
      await room.connect(enabled.url, enabled.token);
    } catch (err) {
      // Connect failure IS a mint-side or transport-side outcome;
      // classify as transport-ended so host retry policy decides.
      // Do the same closed-race check as the mint path.
      if (_closed) return ConnectResult.connected;
      await _closeRoom(room);
      _safeEmit(
          _ended, const EndedEvent(cause: EndedCause.transportEnded), 'ended');
      rethrow;
    }
    if (_closed) {
      await room.disconnect();
      return ConnectResult.connected;
    }
    var alreadyPresent = false;
    for (final participant in room.remoteParticipants.values) {
      if (_isAgent(participant)) {
        alreadyPresent = true;
        _noteAgent(participant);
      }
    }
    if (alreadyPresent) {
      _lifecycle.joined(
        agentAlreadyPresent: true,
        roomName: room.name ?? _mintedRoom ?? '',
      );
    } else {
      _lifecycle.joined(
        agentAlreadyPresent: false,
        roomName: room.name ?? _mintedRoom ?? '',
      );
    }
    return ConnectResult.connected;
  }

  /// Publish a chat turn.
  ///
  /// The envelope is built here, not by the host: `extra` is spread
  /// FIRST so the engine's own fields always win. A host cannot forge
  /// `request_id`, downgrade `v`, or substitute the text that the user
  /// actually typed.
  ///
  /// [avatarStateBlock] and [hostTools] ride the turn as
  /// `avatar_state_block` / `host_tools`, the two per-turn fields
  /// avatar-player sends (`stateBlockExtra()`). [hostTools] is the
  /// partner app's actions; when the avatar takes one, the agent says so
  /// on `2wai.control` ([onControl]).
  ///
  /// The wire shape follows the room's [chatContract]: plain text only
  /// when the turn carries nothing but text and the room says
  /// `format: text`; the v1 envelope otherwise (any extra field,
  /// `json-v1`, `unknown`, or no contract). See `buildLiveKitChatPublish`.
  ///
  /// Throws [SessionNotReady] before the room is ready, and
  /// [ArgumentError] for a [hostTools] list over the host's caps
  /// (8 tools, 8000 chars of JSON).
  Future<void> send(
    String text, {
    Map<String, Object?>? extra,
    String? avatarStateBlock,
    List<Map<String, Object?>>? hostTools,
  }) async {
    if (_room == null || !isReady) throw const SessionNotReady();
    // Built before any side effect, so a bad host_tools list throws with
    // the turn state untouched.
    final publish = buildLiveKitChatPublish(
      text,
      chat: _chat,
      extra: extra,
      avatarStateBlock: avatarStateBlock,
      hostTools: hostTools,
    );
    // A chat turn normally originates directly from a button click or Enter
    // keypress, so this is a reliable browser user-activation boundary. Start
    // audio before the first await; deferring it until after sendText would
    // lose the browser gesture and leave an otherwise healthy remote audio
    // track muted. This is harmless for programmatic sends and native clients.
    unawaited(resumePlayback());
    _sessionData.beginTurn();
    await _rooms.sendText(_room!, publish.payload, topic: publish.topic);
  }

  /// Unblock browser autoplay for the remote audio pipeline. Port of
  /// Mason's `livekit_transport.ts:116-125` `resumePlayback()`,
  /// trimmed to what the Dart client actually exposes: only
  /// `Room.startAudio()` (no `startVideo` — video autoplay is handled
  /// by `VideoTrackRenderer` internally through its own
  /// HTMLVideoElement).
  ///
  /// livekit_client's Room has a Web autoplay gate: on cold page load
  /// without a prior user gesture, remote audio tracks are subscribed
  /// but muted by the browser. `Room.startAudio()` lifts that gate,
  /// but ONLY when called from a synchronous gesture handler (click /
  /// touch). Widgets should call this from a `GestureDetector.onTap`
  /// or equivalent. Safe to call at any time — no-op if audio already
  /// playing or if the room isn't connected yet.
  Future<void> resumePlayback() async {
    final room = _room;
    if (_closed || room == null) return;
    try {
      await _rooms.startAudio(room);
    } catch (_) {
      // First call before a gesture returns rejected; the caller
      // should retry on the next gesture.
    }
  }

  Future<void> disconnect() async {
    if (_closed) {
      if (_disconnectFuture != null) await _disconnectFuture;
      return;
    }
    final room = _room;
    if (room != null) {
      await _closeRoom(room);
      return;
    }
    _closed = true;
    _lifecycle.close();
    // state -> ended: the same teardown as _closeRoom, for a session
    // that never got as far as building a room.
    _state.value = EngineState.ended;
    _mintedRoom = null;
    _chat = null;
    _sessionData.reset();
    _tracks.clear();
  }

  /// Release stream controllers. Call after [disconnect] when the
  /// engine will not be used again.
  Future<void> dispose() async {
    await _warming.close();
    await _ready$.close();
    await _speaking.close();
    await _replyStart.close();
    await _replyText.close();
    await _replyComplete.close();
    await _control.close();
    await _transcript.close();
    await _userTranscript.close();
    await _agentState.close();
    await _ended.close();
    await _notice.close();
    _state.dispose();
  }

  // ─── Internals ───────────────────────────────────────────

  bool _isAgent(lk.Participant p) => p.identity.startsWith(_agentPrefix);

  /// 0.3.2 `noteAgent`: read an agent's attributes the first time it is
  /// seen, so a state it set before we joined counts.
  void _noteAgent(lk.Participant participant) {
    _lifecycle.noteAgent(
      participant.identity,
      Map<String, String>.of(participant.attributes),
    );
  }

  /// Sids of every local track now. 0.3.2 also keeps every mic sid a call
  /// published, so a final transcript that lands after the call's mic is
  /// unpublished still reads as the user's; this engine has no call mode
  /// yet, so the live publications are the whole set. Add the call's sids
  /// here when call mode lands.
  Iterable<String> _localTrackSids(lk.Room room) =>
      room.localParticipant?.trackPublications.keys.toList() ??
      const <String>[];

  void _wireEvents(lk.EventsListener<lk.RoomEvent> l, lk.Room room) {
    _rooms.registerTextStreamHandler(
      room,
      _topicTranscription,
      (lk.TextStreamReader reader, String participantIdentity) {
        final id = reader.info?.id;
        if (id == null) return;
        final chunks = reader.map((chunk) => utf8.decode(chunk.content));
        // User or agent? livekit-agents publishes BOTH, the user's with
        // our identity as sender or our mic track sid in
        // `lk.transcribed_track_id`. Before 0.3.2 parity this handler
        // dropped local-identity streams and read everything else as a
        // reply. See LiveKitSessionDataDispatcher.consumeTranscription.
        unawaited(_sessionData.consumeTranscription(
          id: id,
          participantIdentity: participantIdentity,
          // Read live: a stream's trailer merges into info.attributes.
          attributes: () => reader.info?.attributes ?? const {},
          localParticipantIdentity: room.localParticipant?.identity,
          localTrackSids: _localTrackSids(room),
          chunks: chunks,
          isClosed: () => _closed,
        ));
      },
    );

    l.on<lk.TrackSubscribedEvent>((e) {
      if (_closed || !_isAgent(e.participant)) return;
      _noteAgent(e.participant);
      final track = e.track;
      // Only two track kinds matter: audio and video. Everything
      // else is ignored (as on Mason's engine).
      if (track is lk.RemoteVideoTrack) {
        try {
          e.publication.setVideoQuality(lk.VideoQuality.HIGH);
        } catch (_) {
          // best-effort; some SFU/room combos reject this
        }
        _attachVideo(track);
        _lifecycle.rendererReady(room.name ?? _mintedRoom ?? '');
      } else if (track is lk.RemoteAudioTrack) {
        _tracks['audio'] = track;
        // livekit_client auto-attaches remote audio via its own
        // participant pipeline; nothing else to do.
      }
    });

    l.on<lk.TrackUnsubscribedEvent>((e) {
      final track = e.track;
      if (track is lk.RemoteVideoTrack) {
        if (_tracks['video'] != track) return;
        _tracks.remove('video');
        _media.videoSlot.value = null;
      } else if (track is lk.RemoteAudioTrack) {
        if (_tracks['audio'] != track) return;
        _tracks.remove('audio');
      }
    });

    l.on<lk.DataReceivedEvent>((e) {
      if (_closed) return;
      _sessionData.receiveData(
        topic: e.topic,
        payload: e.data,
        participantIdentity: e.participant?.identity,
      );
    });

    l.on<lk.ParticipantConnectedEvent>((e) {
      if (_isAgent(e.participant)) {
        _noteAgent(e.participant);
        _lifecycle.agentPresent(room.name ?? _mintedRoom ?? '');
      }
    });
    l.on<lk.ParticipantAttributesChanged>((e) {
      if (_closed || _room != room || !_isAgent(e.participant)) return;
      // The FULL attribute set off the participant, not just the delta:
      // a removed key arrives in the delta as an empty string (0.3.2).
      _lifecycle.agentAttributesChanged(
        e.participant.identity,
        Map<String, String>.of(e.participant.attributes),
      );
    });
    l.on<lk.ParticipantDisconnectedEvent>((e) {
      if (!_isAgent(e.participant) || _closed || _room != room) return;
      unawaited(_closeRoom(room));
      _safeEmit(
          _ended, const EndedEvent(cause: EndedCause.agentEnded), 'ended');
    });
    l.on<lk.RoomReconnectingEvent>((_) {
      _lifecycle.reconnecting(room.name ?? _mintedRoom ?? '');
    });
    l.on<lk.RoomReconnectedEvent>((_) {
      _lifecycle.reconnected(
        roomName: room.name ?? _mintedRoom ?? '',
        hasVideo: _tracks.containsKey('video'),
      );
    });
    l.on<lk.RoomDisconnectedEvent>((_) {
      if (_closed || _room != room) return;
      unawaited(_closeRoom(room));
      _safeEmit(
          _ended, const EndedEvent(cause: EndedCause.transportEnded), 'ended');
    });
  }

  void _attachVideo(lk.RemoteVideoTrack track) {
    _tracks['video'] = track;
    // Consumer's ValueNotifier — Flutter analogue of
    // `element.srcObject = new MediaStream([track])`.
    _media.videoSlot.value = track;
  }

  Future<void> _closeRoom(lk.Room room) async {
    if (_closed || _room != room) return;
    // `_closed` FIRST, before `room.disconnect()` below: disconnecting
    // fires this room's own Disconnected handler, which must find the
    // session already closed and stop. Do not reorder this method.
    _closed = true;
    _lifecycle.close();
    // state -> ended: teardown has begun; the session is not reusable.
    _state.value = EngineState.ended;
    _mintedRoom = null;
    _chat = null;
    _sessionData.reset();
    _tracks.clear();
    _media.videoSlot.value = null;
    _listener?.dispose();
    _listener = null;
    _room = null;
    _safeEmit(_speaking, const SpeakingActiveEvent(active: false), 'speaking');
    final future = room.disconnect();
    _disconnectFuture = future;
    await future;
  }

  void _safeEmit<T>(StreamController<T> ctrl, T event, String eventName) {
    if (ctrl.isClosed) return;
    try {
      ctrl.add(event);
    } catch (err) {
      try {
        _onHandlerError(err, eventName);
      } catch (_) {
        // Last line — nowhere left to report to.
      }
    }
  }
}
