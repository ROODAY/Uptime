import 'timer_session.dart';

/// What a button on an alert, or on Android's home screen widget, asks for.
enum AlertAction {
  switchPhase('switch'),
  skip('skip'),
  pause('pause'),
  delay5('delay5'),
  delay10('delay10'),

  // Only on the widget.
  start('start'),
  resume('resume'),
  stop('stop');

  const AlertAction(this.id);
  final String id;
}

/// A tap on an alert or widget button, with the state it was made for.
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

  /// The phase end, in ms since epoch, when the alert was planned. 0 for
  /// [AlertAction.start], [AlertAction.resume] and [AlertAction.stop].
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

/// The session after [tap], or null when the tap is stale: the session has had
/// a control or another phase end since, or is paused (for Resume: is not).
/// Start and Stop don't lead from one session to another: see [applyWidgetTap].
TimerSession? applyTap(TimerSession session, AlertTap tap) {
  final s = session.at(tap.at);
  if (s.isPaused) {
    return tap.action == AlertAction.resume && s.control == tap.control
        ? s.resume(tap.at)
        : null;
  }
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
    case AlertAction.start:
    case AlertAction.resume:
    case AlertAction.stop:
      return null;
  }
}

/// [applyTap] with Start and Stop: null when the tap is stale, otherwise what
/// becomes of the session. Start needs [settings] and no session, Stop a paused
/// one.
({TimerSession? session})? applyWidgetTap(
    TimerSession? session, AlertTap tap, TimerSettings settings) {
  if (session == null) {
    return tap.action == AlertAction.start
        ? (session: TimerSession.start(settings, tap.at))
        : null;
  }
  if (tap.action == AlertAction.stop) {
    return session.isPaused && session.control == tap.control
        ? (session: null)
        : null;
  }
  final next = applyTap(session, tap);
  return next == null ? null : (session: next);
}
