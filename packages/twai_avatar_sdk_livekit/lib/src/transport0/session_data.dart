library;

import 'dart:convert';

import '../reply_stream.dart';
import 'engine_types.dart';

const String liveKitTopicSpeaking = 'livealman';
const String liveKitTopicReply = '2wai.reply';
const String liveKitTopicControl = '2wai.control';

/// `lk.transcription` stream attributes livekit-agents sets. `@twai/core`
/// 0.3.2 `TRANSCRIPTION_*_ATTRIBUTE` (callProtocol.js).
const String liveKitTranscribedTrackAttribute = 'lk.transcribed_track_id';
const String liveKitTranscriptionSegmentAttribute = 'lk.segment_id';
const String liveKitTranscriptionFinalAttribute = 'lk.transcription_final';

/// Whose words an `lk.transcription` stream carries.
enum LiveKitTranscriptionRoute { user, agent }

/// Is this `lk.transcription` stream the USER's speech or the AGENT's
/// reply? Port of `classifyTranscription` in `@twai/core` 0.3.2
/// (callProtocol.js).
///
/// livekit-agents publishes both from the agent's local participant. The
/// user stream carries `sender_identity` = the user and
/// `lk.transcribed_track_id` = the user's mic track sid; the agent stream
/// carries neither. Which identity the client then hands the text-stream
/// callback is not settled, so this classifies on EITHER signal: a track
/// sid we published, or our own identity.
///
/// Getting this wrong in the `agent` direction is the expensive mistake: a
/// user caption would render as an avatar reply on the fallback path.
LiveKitTranscriptionRoute classifyLiveKitTranscription({
  required String identity,
  Map<String, String>? attributes,
  required String? localIdentity,
  required Iterable<String> localTrackSids,
}) {
  if (localIdentity != null && identity == localIdentity) {
    return LiveKitTranscriptionRoute.user;
  }
  final trackId = attributes?[liveKitTranscribedTrackAttribute];
  if (trackId != null && trackId.isNotEmpty) {
    for (final sid in localTrackSids) {
      if (sid == trackId) return LiveKitTranscriptionRoute.user;
    }
  }
  return LiveKitTranscriptionRoute.agent;
}

/// Transport-independent handling for a live room's inbound protocol.
///
/// The real engine delegates every inbound data message and transcription
/// stream here, so headless conformance tests execute production behavior
/// without constructing a WebRTC room.
class LiveKitSessionDataDispatcher {
  LiveKitSessionDataDispatcher({
    required String agentIdentityPrefix,
    required bool Function() keepTags,
    required void Function(SpeakingActiveEvent event) onSpeaking,
    required void Function(ReplyStartEvent event) onReplyStart,
    required void Function(ReplyTextEvent event) onReplyText,
    required void Function(ReplyCompleteEvent event) onReplyComplete,
    required void Function(ControlEvent event) onControl,
    required void Function(TranscriptEvent event) onTranscript,
    void Function(UserTranscriptEvent event)? onUserTranscript,
  })  : _agentIdentityPrefix = agentIdentityPrefix,
        _keepTags = keepTags,
        _onSpeaking = onSpeaking,
        _onReplyStart = onReplyStart,
        _onReplyText = onReplyText,
        _onReplyComplete = onReplyComplete,
        _onControl = onControl,
        _onTranscript = onTranscript,
        _onUserTranscript = onUserTranscript ?? ((_) {}) {
    _replies = ReplyStreamReducer(
      keepTags: _keepTags,
      onStart: (id) => _onReplyStart(ReplyStartEvent(replyId: id)),
      onText: (text, id) =>
          _onReplyText(ReplyTextEvent(replyId: id, text: text)),
      onComplete: (text, kind, id) => _onReplyComplete(
        ReplyCompleteEvent(replyId: id, text: text, kind: kind),
      ),
    );
  }

  final String _agentIdentityPrefix;
  final bool Function() _keepTags;
  final void Function(SpeakingActiveEvent event) _onSpeaking;
  final void Function(ReplyStartEvent event) _onReplyStart;
  final void Function(ReplyTextEvent event) _onReplyText;
  final void Function(ReplyCompleteEvent event) _onReplyComplete;
  final void Function(ControlEvent event) _onControl;
  final void Function(TranscriptEvent event) _onTranscript;
  final void Function(UserTranscriptEvent event) _onUserTranscript;
  late final ReplyStreamReducer _replies;

  bool get sawReplyProtocol => _replies.sawProtocol;

  /// Starts a new outbound turn and deliberately reopens fallback delivery.
  void beginTurn() => _replies.reset();

  void reset() => _replies.reset();

  /// Consumes the exact UTF-8 payload delivered by LiveKit's data channel.
  void receiveData({
    required String? topic,
    required List<int> payload,
    String? participantIdentity,
  }) {
    if (participantIdentity != null &&
        !participantIdentity.startsWith(_agentIdentityPrefix)) {
      return;
    }

    Object? event;
    try {
      event = jsonDecode(utf8.decode(payload));
    } catch (_) {
      return;
    }

    if (topic == liveKitTopicSpeaking && event is Map) {
      if (event['type'] == 'speaking' && event['value'] == 'start') {
        _onSpeaking(const SpeakingActiveEvent(active: true));
      } else if (event['type'] == 'speaking' && event['value'] == 'stop') {
        _onSpeaking(const SpeakingActiveEvent(active: false));
      }
    } else if (topic == liveKitTopicReply) {
      final frame = ReplyFrame.tryParse(event);
      if (frame != null) _replies.apply(frame);
    } else if (topic == liveKitTopicControl && event is Map) {
      _onControl(ControlEvent(event: Map<String, Object?>.from(event)));
    }
  }

  /// Routes one `lk.transcription` stream: the user's own speech to
  /// [consumeUserTranscription], everything else to
  /// [consumeFallbackTranscription]. Port of the `lk.transcription` handler
  /// in `@twai/core` 0.3.2 engine.js.
  ///
  /// [attributes] is read lazily because a stream's trailer may add to
  /// them after the header: the route is decided on the header's, the
  /// user event's segment and final flag on what is there after the drain.
  ///
  /// NOTE the asymmetry with [receiveData], which filters on the agent
  /// prefix: the agent path filters only "not the user". Ported as-is from
  /// 0.3.2, which calls it out the same way: a 2wai room holds exactly two
  /// participants, so "not the user" IS the agent there.
  Future<void> consumeTranscription({
    required String id,
    required String participantIdentity,
    required Map<String, String> Function() attributes,
    required String? localParticipantIdentity,
    required Iterable<String> localTrackSids,
    required Stream<String> chunks,
    bool Function()? isClosed,
  }) {
    final route = classifyLiveKitTranscription(
      identity: participantIdentity,
      attributes: attributes(),
      localIdentity: localParticipantIdentity,
      localTrackSids: localTrackSids,
    );
    if (route == LiveKitTranscriptionRoute.user) {
      return consumeUserTranscription(
        id: id,
        attributes: attributes,
        chunks: chunks,
        isClosed: isClosed,
      );
    }
    return consumeFallbackTranscription(
      id: id,
      participantIdentity: participantIdentity,
      localParticipantIdentity: localParticipantIdentity,
      chunks: chunks,
      isClosed: isClosed,
    );
  }

  /// Drains one USER transcription stream into a [UserTranscriptEvent].
  /// Port of `consumeUserTranscription` in `@twai/core` 0.3.2 engine.js.
  ///
  /// Emits once per stream, at its end, with the whole text (the agent's
  /// user streams are non-delta). A stream that fails part-way emits
  /// nothing: an interim is superseded by the next stream of its segment,
  /// and a half-read final would put words in the user's mouth. Never
  /// touches the reply reducer, and so never the fallback reply path.
  Future<void> consumeUserTranscription({
    required String id,
    required Map<String, String> Function() attributes,
    required Stream<String> chunks,
    bool Function()? isClosed,
  }) async {
    var text = '';
    try {
      await for (final chunk in chunks) {
        if (isClosed?.call() ?? false) return;
        text += chunk;
      }
    } catch (_) {
      return;
    }
    if (isClosed?.call() ?? false) return;
    final attrs = attributes();
    final segment = attrs[liveKitTranscriptionSegmentAttribute];
    _onUserTranscript(UserTranscriptEvent(
      segmentId: segment != null && segment.isNotEmpty ? segment : id,
      text: text,
      isFinal: attrs[liveKitTranscriptionFinalAttribute] == 'true',
    ));
  }

  /// Drains one `lk.transcription` stream into the same reply event surface.
  Future<void> consumeFallbackTranscription({
    required String id,
    required String participantIdentity,
    required String? localParticipantIdentity,
    required Stream<String> chunks,
    bool Function()? isClosed,
  }) async {
    if (participantIdentity == localParticipantIdentity) return;

    var text = '';
    var started = false;
    try {
      await for (final chunk in chunks) {
        if ((isClosed?.call() ?? false) || _replies.sawProtocol) return;
        if (!started) {
          started = true;
          _onReplyStart(ReplyStartEvent(replyId: id));
        }
        text += chunk;
        final display = _clean(text);
        _onReplyText(ReplyTextEvent(replyId: id, text: display));
        _onTranscript(TranscriptEvent(
          participant: participantIdentity,
          text: display,
          finalChunk: false,
        ));
      }
      if (started && !_replies.sawProtocol) {
        _finishFallback(id, participantIdentity, text, ReplyTerminalKind.end);
      }
    } catch (_) {
      if (started && !_replies.sawProtocol) {
        _finishFallback(id, participantIdentity, text, ReplyTerminalKind.error);
      }
    }
  }

  String _clean(String text) => _keepTags() ? text : stripExpressionTags(text);

  void _finishFallback(
    String id,
    String participantIdentity,
    String text,
    ReplyTerminalKind kind,
  ) {
    final display = _clean(text);
    _onReplyComplete(ReplyCompleteEvent(
      replyId: id,
      text: display,
      kind: kind,
    ));
    _onTranscript(TranscriptEvent(
      participant: participantIdentity,
      text: display,
      finalChunk: true,
    ));
  }
}
