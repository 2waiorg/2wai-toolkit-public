/// The player's limits and checks for what a host sends, copied from the
/// player's contract (avatar-player `src/partner/protocol.ts`, v165). The
/// player drops a message that fails these and answers `TWAI_ERROR`; checking
/// them here means a bad list or card is caught in the app, before it leaves,
/// and reported through `onEvent` even before the player loads.
///
/// Keep this file in step with protocol.ts. Where the protocol doc
/// (docs/partner-protocol.md) and protocol.ts differ, protocol.ts wins.
library;

import 'types.dart';

/// `TWAI_ERROR` reasons the player sends (protocol.ts `PartnerErrorReason`).
abstract final class TwaiErrorReason {
  /// The player could not use a message; `ref` names its type.
  static const invalidMessage = 'invalid_message';

  /// The context was over [kTwaiMaxContextChars] and was cut, never dropped.
  static const contextTruncated = 'context_truncated';

  /// The room did not come up; `detail` says why.
  static const connectFailed = 'connect_failed';

  /// Declared by the protocol. Player v165 never sends it (a refused mint
  /// shows its own sentence in the player); handle it anyway.
  static const mintFailed = 'mint_failed';

  static const all = {invalidMessage, contextTruncated, connectFailed, mintFailed};
}

/// `TWAI_ENDED` causes. The player forwards the session's own cause
/// (@twai/core's `ended` event) and falls back to [ended].
abstract final class TwaiEndCause {
  /// The avatar's agent left the room (idle timeout, the gateway ended it).
  static const agentEnded = 'agent-ended';

  /// The connection to the room was lost.
  static const transportEnded = 'transport-ended';

  /// No cause was given.
  static const ended = 'ended';

  static const all = {agentEnded, transportEnded, ended};
}

/// The player's caps on the host's text (protocol.ts).
const int kTwaiMaxContextChars = 3600;
const int kTwaiMaxOpenerChars = 500;
const int kTwaiMaxSendChars = 1000;
const int kTwaiMaxSessionKeyChars = 200;
const int kTwaiMaxNameChars = 80;

/// The longest wait the player honours in a refused mint's `retryAfterS`.
const double kTwaiMaxRetryAfterS = 3600;

/// protocol.ts `TOOL_LIMITS`.
abstract final class TwaiToolLimits {
  static const tools = 8;
  static const params = 4;
  static const enumValues = 40;
  static const description = 300;
  static const paramDescription = 200;
}

/// protocol.ts `CARD_LIMITS`.
abstract final class TwaiCardLimits {
  static const id = 80;
  static const eyebrow = 24;
  static const title = 120;
  static const price = 24;
  static const compareAt = 24;
  static const note = 32;
  static const detail = 140;
  static const details = 5;
  static const fine = 120;
  static const actionLabel = 24;
}

final _lookId = RegExp(r'^[A-Za-z0-9_-]{2,128}$');
final _actionId = RegExp(r'^[A-Za-z0-9_-]{1,40}$');
final _hostToolName = RegExp(r'^host_[a-z][a-z0-9_]{1,34}$');
final _toolParam = RegExp(r'^[a-z][a-z0-9_]{0,31}$');
final _enumValue = RegExp(r'^[A-Za-z0-9 ._:/-]{1,64}$');

/// Cut to at most [max] UTF-16 units without splitting a surrogate pair
/// (protocol.ts `safeSlice`).
String twaiSafeSlice(String s, int max) {
  if (s.length <= max) return s;
  var end = max;
  final c = s.codeUnitAt(end - 1);
  if (c >= 0xd800 && c <= 0xdbff) end -= 1;
  return s.substring(0, end);
}

/// https only, except plain http on this machine for development
/// (protocol.ts `isAllowedMediaUrl`).
bool twaiAllowedMediaUrl(String url) {
  if (url.length > 2048) return false;
  final u = Uri.tryParse(url);
  if (u == null || u.host.isEmpty) return false;
  if (u.scheme == 'https') return true;
  return u.scheme == 'http' && (u.host == 'localhost' || u.host == '127.0.0.1');
}

/// Why the player would refuse this avatar handoff, or null when it takes it.
String? twaiLookProblem(TwaiPartnerLook look, String sessionKey) {
  if (!_lookId.hasMatch(look.id)) return 'look id must match [A-Za-z0-9_-]{2,128}';
  if (look.name.isEmpty || look.name.length > kTwaiMaxNameChars) return 'look name must be 1 to $kTwaiMaxNameChars characters';
  if (!twaiAllowedMediaUrl(look.idleUrl)) return 'idleUrl must be https';
  final poster = look.posterUrl;
  if (poster != null && poster.isNotEmpty && !twaiAllowedMediaUrl(poster)) return 'posterUrl must be https';
  if (sessionKey.isEmpty || sessionKey.length > kTwaiMaxSessionKeyChars) {
    return 'sessionKey must be 1 to $kTwaiMaxSessionKeyChars characters';
  }
  return null;
}

/// Why the player would refuse this card as [TwaiCard.toJson] sends it, or
/// null. Over-long text is already cut by `toJson`; what is left is what
/// cutting cannot fix.
String? twaiCardProblem(TwaiCard card) {
  if (card.id.isEmpty) return 'card id is empty';
  if (card.title.trim().isEmpty) return 'card title is empty';
  final a = card.action;
  if (a != null) {
    if (!_actionId.hasMatch(a.id)) return 'action id must match [A-Za-z0-9_-]{1,40}';
    if (a.label.trim().isEmpty) return 'action label is empty';
  }
  return null;
}

/// Why the player would refuse this tool list, or null. One bad tool refuses
/// the whole list, as in the player: a partial list would let the avatar
/// promise an action the app never declared.
String? twaiToolsProblem(List<TwaiHostTool> tools) {
  if (tools.length > TwaiToolLimits.tools) return 'at most ${TwaiToolLimits.tools} tools';
  final names = <String>{};
  for (final t in tools) {
    if (!_hostToolName.hasMatch(t.name)) return '${t.name}: a tool name must match host_[a-z][a-z0-9_]{1,34}';
    if (!names.add(t.name)) return '${t.name}: declared twice';
    if (t.description.trim().isEmpty || t.description.length > TwaiToolLimits.description) {
      return '${t.name}: description must be 1 to ${TwaiToolLimits.description} characters';
    }
    if (t.parameters.length > TwaiToolLimits.params) return '${t.name}: at most ${TwaiToolLimits.params} parameters';
    final params = <String>{};
    for (final p in t.parameters) {
      final where = '${t.name}.${p.name}';
      if (!_toolParam.hasMatch(p.name)) return '$where: a parameter name must match [a-z][a-z0-9_]{0,31}';
      if (!params.add(p.name)) return '$where: declared twice';
      if (p.type != 'string' && p.type != 'integer') return '$where: type must be string or integer';
      final d = p.description;
      if (d != null && d.length > TwaiToolLimits.paramDescription) {
        return '$where: description over ${TwaiToolLimits.paramDescription} characters';
      }
      final e = p.enumValues;
      if (e != null) {
        if (p.type != 'string') return '$where: enum is for string parameters';
        if (e.isEmpty || e.length > TwaiToolLimits.enumValues) return '$where: enum must have 1 to ${TwaiToolLimits.enumValues} values';
        for (final v in e) {
          if (!_enumValue.hasMatch(v)) return '$where: enum value "$v" must match [A-Za-z0-9 ._:/-]{1,64}';
        }
      }
      if ((p.minimum != null || p.maximum != null) && p.type != 'integer') {
        return '$where: minimum and maximum are for integer parameters';
      }
    }
  }
  return null;
}

/// Seconds from an HTTP `Retry-After` header: delta-seconds, or an HTTP date
/// (`Wed, 21 Oct 2026 07:28:00 GMT`) measured from [now]. Null when absent,
/// unreadable or not in the future.
double? twaiParseRetryAfter(String? header, {DateTime? now}) {
  final h = header?.trim();
  if (h == null || h.isEmpty) return null;
  final n = double.tryParse(h);
  if (n != null) return n > 0 && n.isFinite ? n : null;
  final at = _parseHttpDate(h);
  if (at == null) return null;
  final s = at.difference(now ?? DateTime.now()).inMilliseconds / 1000;
  return s > 0 ? s : null;
}

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
final _httpDate = RegExp(r'^[A-Za-z]{3}, (\d{1,2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$');

/// The IMF-fixdate form, the only one RFC 9110 lets a server send.
DateTime? _parseHttpDate(String s) {
  final m = _httpDate.firstMatch(s);
  if (m == null) return null;
  final month = _months.indexOf(m.group(2)!.toLowerCase());
  if (month < 0) return null;
  return DateTime.utc(int.parse(m.group(3)!), month + 1, int.parse(m.group(1)!), int.parse(m.group(4)!),
      int.parse(m.group(5)!), int.parse(m.group(6)!));
}
