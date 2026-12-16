import 'timer_session.dart';

/// What a button on an alert asks for.
enum AlertAction {
  switchPhase('switch'),
  skip('skip'),
  pause('pause'),
  delay5('delay5'),
  delay10('delay10');

  const AlertAction(this.id);
  final String id;
}

/// A tap on an alert button, with the state the alert was made for.
class AlertTap {
  const AlertTap({
    required this.action,
    required this.control,
    required this.phaseEndMs,
    required this.at,
  });

  final AlertAction action;

  /// [TimerSession.control] when the alert was planned.
  final String control;

  /// The phase end, in ms since epoch, when the alert was planned.
  final int phaseEndMs;

  /// When the button was tapped.
  final DateTime at;

  String encode() => '${action.id}|$control|$phaseEndMs';

  /// Null for anything that [encode] could not have made.
  static AlertTap? decode(String? raw, DateTime at) {
    if (raw == null) return null;
    final parts = raw.split('|');
    if (parts.length != 3) return null;
    final action = AlertAction.values.where((a) => a.id == parts[0]);
    final end = int.tryParse(parts[2]);
    if (action.isEmpty || parts[1].isEmpty || end == null) return null;
    return AlertTap(
        action: action.first, control: parts[1], phaseEndMs: end, at: at);
  }
}

/// The session after [tap], or null when the tap is stale: the session is
/// paused, or has had a control or another phase end since the alert.
TimerSession? applyTap(TimerSession session, AlertTap tap) {
  final s = session.at(tap.at);
  if (s == null || s.isPaused) return null;
  if (s.control != tap.control ||
      s.phaseEndsAt!.millisecondsSinceEpoch != tap.phaseEndMs) {
    return null;
  }
  switch (tap.action) {
    case AlertAction.switchPhase:
      return s.switchPhase(tap.at);
    case AlertAction.skip:
      return s.skipUpcoming(tap.at);
    case AlertAction.pause:
      return s.pause(tap.at);
    case AlertAction.delay5:
      return s.addTime(s.settings.units(5), tap.at);
    case AlertAction.delay10:
      return s.addTime(s.settings.units(10), tap.at);
  }
}
