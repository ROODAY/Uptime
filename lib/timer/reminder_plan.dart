import 'package:flutter/foundation.dart';

import 'timer_session.dart';

enum ReminderKind { warning, phaseSwitch, stopped }

/// One alert to schedule. Pure data: the scheduler decides how to deliver it.
@immutable
class Reminder {
  const Reminder({
    required this.id,
    required this.kind,
    required this.at,
    required this.phase,
    required this.clearAfter,
    required this.useSeconds,
    this.phaseEndMs,
  });

  /// 1, 2, 3... in time order.
  final int id;
  final ReminderKind kind;
  final DateTime at;

  /// Warning: the ending phase. Switch: the new phase.
  final Phase phase;

  /// Null for [ReminderKind.stopped].
  final Duration? clearAfter;

  /// Warnings only: the phase end in epoch ms, which identifies a snooze.
  final int? phaseEndMs;

  /// Copied from the settings so snooze buttons can say sec or min.
  final bool useSeconds;

  String get title {
    switch (kind) {
      case ReminderKind.warning:
        return 'Phase ending soon';
      case ReminderKind.phaseSwitch:
        return 'Phase switched';
      case ReminderKind.stopped:
        return 'Uptime has stopped';
    }
  }

  String get body {
    switch (kind) {
      case ReminderKind.warning:
        return 'Current phase (${phase.label}) will end soon. Delay?';
      case ReminderKind.phaseSwitch:
        return "It's time to ${phase.label}!";
      case ReminderKind.stopped:
        return 'No activity for 8 hours. Open the app to start again.';
    }
  }
}

Duration _min(Duration a, Duration b) => a < b ? a : b;

/// Every alert still to come for [session], in time order, ending with
/// `stopped` at expiry. Empty if paused or already expired. When more than
/// [limit] would be needed, keeps the earliest `limit - 1` plus `stopped`.
List<Reminder> planReminders(
  TimerSession session,
  DateTime now, {
  int limit = 400,
}) {
  final expiry = session.expiresAt;
  if (session.isPaused || expiry == null) return const [];
  final n = DateTime.fromMillisecondsSinceEpoch(
      now.millisecondsSinceEpoch,
      isUtc: true);
  if (!n.isBefore(expiry)) return const [];

  final settings = session.settings;
  final out = <Reminder>[];
  void add(ReminderKind kind, DateTime at, Phase phase, Duration? clearAfter,
      {int? phaseEndMs}) {
    out.add(Reminder(
      id: out.length + 1,
      kind: kind,
      at: at,
      phase: phase,
      clearAfter: clearAfter,
      phaseEndMs: phaseEndMs,
      useSeconds: settings.useSeconds,
    ));
  }

  var s = session;
  // Only the current phase can have had time added or resumed part-way, so
  // its warning only has to be in the future. Later phases must also be long
  // enough for the warning to fall after they start.
  var warnAfter = n;
  while (out.length < limit - 1) {
    final end = s.phaseEndsAt!;
    if (!end.isBefore(expiry)) break;
    final next = s.onPhaseEnd();
    if (settings.warningEnabled) {
      final warnAt = end.subtract(settings.units(settings.warningTime));
      if (warnAt.isAfter(warnAfter)) {
        add(ReminderKind.warning, warnAt, s.phase, end.difference(warnAt),
            phaseEndMs: end.millisecondsSinceEpoch);
      }
    }
    if (end.isAfter(n)) {
      add(
        ReminderKind.phaseSwitch,
        end,
        next.phase,
        _min(next.phaseEndsAt!.difference(end), expiry.difference(end)),
      );
    }
    warnAfter = end.isAfter(n) ? end : n;
    s = next;
  }

  if (out.length > limit - 1) out.removeRange(limit - 1, out.length);
  add(ReminderKind.stopped, expiry, s.phase, null);
  return out;
}
