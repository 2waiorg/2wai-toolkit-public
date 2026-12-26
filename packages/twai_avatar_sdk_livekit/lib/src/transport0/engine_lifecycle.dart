library;

import 'dart:async';

import 'engine_types.dart';

const Duration liveKitAgentJoinTimeout = Duration(seconds: 10);
const Duration liveKitRendererTimeout = Duration(seconds: 45);

/// The settle window after the agent's first video frame.
///
/// Since `@twai/core` 0.3.2 this is only the FALLBACK for an agent that
/// never reports `lk.agent.state`: a room whose agent has reported one of
/// [liveKitAgentStartedStates] is ready the moment its video is up (or the
/// moment the agent reports it, if the video came first). Kept at the
/// value 0.3.2 keeps (`SEND_GRACE_MS = 1_200`), so an agent without the
/// attribute behaves exactly as before.
const Duration liveKitSendGrace = Duration(milliseconds: 1200);

/// The participant attribute livekit-agents sets to the agent session's
/// state. `@twai/core` 0.3.2 `AGENT_STATE_ATTRIBUTE` (callProtocol.js).
const String liveKitAgentStateAttribute = 'lk.agent.state';

/// The states an agent reports once its session has started and its chat
/// handler is registered. `@twai/core` 0.3.2 `AGENT_STARTED_STATES`
/// (engine.js). `initializing` is deliberately absent: an agent in it has
/// not registered its `lk.chat` handler yet.
const Set<String> liveKitAgentStartedStates = {
  'listening',
  'thinking',
  'speaking',
};

abstract interface class LiveKitLifecycleTimer {
  void cancel();
}

typedef LiveKitLifecycleScheduler = LiveKitLifecycleTimer Function(
  Duration delay,
  void Function() callback,
);

class _DartLifecycleTimer implements LiveKitLifecycleTimer {
  _DartLifecycleTimer(Duration delay, void Function() callback)
      : _timer = Timer(delay, callback);

  final Timer _timer;

  @override
  void cancel() => _timer.cancel();
}

/// Renderer-presence and readiness transitions shared by the live engine and
/// the headless lifecycle conformance runner.
///
/// Also owns the agent's `lk.agent.state`, because since `@twai/core` 0.3.2
/// that attribute is half of the ready rule: a room is `ready` when its
/// video is up AND either its agent has reported a started state or the
/// [liveKitSendGrace] window has elapsed, whichever comes first.
class LiveKitEngineLifecycle {
  LiveKitEngineLifecycle({
    required bool Function() isClosed,
    required void Function(EngineState state) onState,
    required void Function(NoticeEvent event) onNotice,
    required void Function(WarmingEvent event) onWarming,
    required void Function(ReadyEvent event) onReady,
    required void Function(SpeakingActiveEvent event) onSpeaking,
    void Function(AgentStateEvent event)? onAgentState,
    LiveKitLifecycleScheduler? schedule,
  })  : _isClosed = isClosed,
        _onState = onState,
        _onNotice = onNotice,
        _onWarming = onWarming,
        _onReady = onReady,
        _onSpeaking = onSpeaking,
        _onAgentState = onAgentState ?? ((_) {}),
        _schedule = schedule ??
            ((delay, callback) => _DartLifecycleTimer(delay, callback));

  final bool Function() _isClosed;
  final void Function(EngineState state) _onState;
  final void Function(NoticeEvent event) _onNotice;
  final void Function(WarmingEvent event) _onWarming;
  final void Function(ReadyEvent event) _onReady;
  final void Function(SpeakingActiveEvent event) _onSpeaking;
  final void Function(AgentStateEvent event) _onAgentState;
  final LiveKitLifecycleScheduler _schedule;

  LiveKitLifecycleTimer? _joinTimer;
  LiveKitLifecycleTimer? _rendererTimer;
  bool _ready = false;

  // 0.3.2: the pending settle timer, and the room whose video has arrived
  // but which is not `ready` yet (null otherwise).
  LiveKitLifecycleTimer? _graceTimer;
  String? _settlingRoom;

  String? _agentIdentity;
  String? _agentState;

  bool get ready => _ready;

  /// The agent's `lk.agent.state`, or null before the agent is seen (and
  /// after teardown, and after a different agent replaced it).
  String? get agentState => _agentState;

  /// The identity of the agent last seen, or null.
  String? get agentIdentity => _agentIdentity;

  void joined({required bool agentAlreadyPresent, required String roomName}) {
    if (agentAlreadyPresent) {
      agentPresent(roomName);
      return;
    }
    _joinTimer = _schedule(liveKitAgentJoinTimeout, () {
      _joinTimer = null;
      if (!_ready && !_isClosed()) {
        _onNotice(const NoticeEvent(kind: NoticeKind.sessionsBusy));
      }
    });
  }

  void agentPresent(String roomName) {
    _clearJoinTimer();
    if (_ready || _rendererTimer != null) return;
    _onState(EngineState.warming);
    _rendererTimer = _schedule(liveKitRendererTimeout, () {
      _rendererTimer = null;
      if (!_ready && !_isClosed()) {
        _onNotice(const NoticeEvent(kind: NoticeKind.rendererTimeout));
      }
    });
  }

  /// Every place an agent participant becomes visible (track subscribed,
  /// participant connected, already present at join) funnels through here,
  /// so its attributes are read the first time it is seen, not only when an
  /// attribute later changes. Port of `noteAgent` in `@twai/core` 0.3.2
  /// engine.js.
  void noteAgent(String identity, Map<String, String> attributes) {
    if (_isClosed()) return;
    // 0.3.2: a state belongs to the agent that reported it. A different
    // agent starts unknown, so an old 'listening' cannot make a new room
    // ready before its own agent has started.
    if (_agentIdentity != identity) _agentState = null;
    _agentIdentity = identity;
    _applyAgentAttributes(attributes);
  }

  /// `ParticipantAttributesChanged` for an agent participant. Pass the FULL
  /// attribute set off the participant, not just the delta: a removed key
  /// arrives in the delta as an empty string (0.3.2 engine.js reads
  /// `participant.attributes ?? changed`). Unlike [noteAgent] this does not
  /// reset the state on an identity change, matching 0.3.2.
  void agentAttributesChanged(String identity, Map<String, String> attributes) {
    if (_isClosed()) return;
    _agentIdentity = identity;
    _applyAgentAttributes(attributes);
  }

  void rendererReady(String roomName) {
    _rendererTimer?.cancel();
    _rendererTimer = null;
    _settlingRoom = roomName;
    if (_agentStarted()) {
      _markReady();
      return;
    }
    _graceTimer?.cancel();
    _graceTimer = _schedule(liveKitSendGrace, () {
      _graceTimer = null;
      _markReady();
    });
  }

  void reconnecting(String roomName) {
    _ready = false;
    _settlingRoom = null;
    _graceTimer?.cancel();
    _graceTimer = null;
    _rendererTimer?.cancel();
    _rendererTimer = null;
    _onState(EngineState.joining);
    _onSpeaking(const SpeakingActiveEvent(active: false));
    _onWarming(WarmingEvent(room: roomName));
  }

  void reconnected({required String roomName, required bool hasVideo}) {
    if (_isClosed()) return;
    if (hasVideo) {
      rendererReady(roomName);
    } else {
      agentPresent(roomName);
    }
  }

  void close() {
    _ready = false;
    _clearJoinTimer();
    _settlingRoom = null;
    _graceTimer?.cancel();
    _graceTimer = null;
    _rendererTimer?.cancel();
    _rendererTimer = null;
    // 0.3.2 `teardownCall()`: the agent is forgotten with the room.
    _agentIdentity = null;
    _agentState = null;
  }

  /// 0.3.2: has the agent reported a state that only a started session has?
  bool _agentStarted() {
    final state = _agentState;
    return state != null && liveKitAgentStartedStates.contains(state);
  }

  /// 0.3.2: the one place a room becomes `ready`: video up, and either the
  /// agent said it has started or the settle window elapsed.
  void _markReady() {
    final roomName = _settlingRoom;
    _settlingRoom = null;
    _graceTimer?.cancel();
    _graceTimer = null;
    if (roomName == null || _isClosed() || _ready) return;
    _ready = true;
    // state -> ready: the agent has started, or the settle window elapsed
    // with the room still live.
    _onState(EngineState.ready);
    _onReady(ReadyEvent(room: roomName));
  }

  void _applyAgentAttributes(Map<String, String> attributes) {
    final state = attributes[liveKitAgentStateAttribute];
    if (state != null && state.isNotEmpty && state != _agentState) {
      _agentState = state;
      _onAgentState(AgentStateEvent(state: state));
      // 0.3.2: the video was already up and waiting on the settle window.
      if (_settlingRoom != null && _agentStarted()) _markReady();
    }
  }

  void _clearJoinTimer() {
    _joinTimer?.cancel();
    _joinTimer = null;
  }
}
