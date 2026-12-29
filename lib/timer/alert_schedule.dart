import 'alert_tap.dart';
import 'timer_session.dart';

export 'alert_tap.dart' show AlertAction;

enum AlertKind { warning, phaseOver, nudge, phaseSwitch }

DateTime _utc(DateTime t) =>
    DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch, isUtc: true);

String _gerund(Phase p) => const {
      Phase.sit: 'sitting',
      Phase.stand: 'standing',
      Phase.walk: 'walking',
    }[p]!;

String _verb(Phase p) => p.name;

String _capital(String s) => s[0].toUpperCase() + s.substring(1);

/// One alert to show. Pure data: the scheduler decides how to deliver it.
class Alert {
  const Alert({
    required this.kind,
    required this.at,
    required this.icon,
    required this.title,
    required this.bodyTemplate,
    required this.clearAfter,
    required this.phaseEnd,
    required this.control,
    required this.unit,
    required this.actions,
  });

  final AlertKind kind;
  final DateTime at;

  /// Warning: the current phase. Everything else: the upcoming phase.
  final Phase icon;
  final String title;

  /// May contain `{over}`.
  final String bodyTemplate;

  /// Null: stays until answered or replaced.
  final Duration? clearAfter;

  /// The end of the phase the alert is about.
  final DateTime phaseEnd;

  /// [TimerSession.control] the alert was planned for.
  final String control;

  /// One minute, or one second in seconds mode.
  final Duration unit;
  final List<({AlertAction action, String label})> actions;

  /// [bodyTemplate] with `{over}` as the whole units since [phaseEnd], at
  /// least 1.
  String body(DateTime now) {
    final over = _utc(now).difference(phaseEnd).inMicroseconds ~/
        unit.inMicroseconds;
    return bodyTemplate.replaceAll('{over}', '${over < 1 ? 1 : over}');
  }

  Alert _shifted(Duration by, bool movePhaseEnd) => Alert(
        kind: kind,
        at: at.add(by),
        icon: icon,
        title: title,
        bodyTemplate: bodyTemplate,
        clearAfter: clearAfter,
        phaseEnd: movePhaseEnd ? phaseEnd.add(by) : phaseEnd,
        control: control,
        unit: unit,
        actions: actions,
      );

  bool _staleAt(DateTime now) =>
      clearAfter != null && !at.add(clearAfter!).isAfter(now);

  Map<String, Object?> toJson() => {
        'atMs': at.millisecondsSinceEpoch,
        'title': title,
        'body': bodyTemplate,
        'icon': icon.name,
        'channel':
            kind == AlertKind.warning ? 'phase_warning' : 'phase_switch',
        'clearAfterMs': clearAfter?.inMilliseconds,
        'phaseEndMs': phaseEnd.millisecondsSinceEpoch,
        'control': control,
        'unitMs': unit.inMilliseconds,
        'actions': [
          for (final a in actions) {'id': a.action.id, 'label': a.label},
        ],
      };
}

/// The alerts to come: some once, then some that go round for ever.
class AlertSchedule {
  const AlertSchedule({
    this.once = const [],
    this.repeating = const [],
    this.period = Duration.zero,
    this.phaseEndMoves = false,
  });

  static const empty = AlertSchedule();

  final List<Alert> once;

  /// Repetition `k >= 0` of an alert is at `at + k * period`, and has the
  /// phase end `phaseEnd + k * period` if [phaseEndMoves].
  final List<Alert> repeating;
  final Duration period;
  final bool phaseEndMoves;

  /// Latest alert due after [handled] and by [now] that has not gone stale. A
  /// [handled] after [now] (the clock moved back) is ignored.
  Alert? due(DateTime now, {required DateTime handled}) {
    final n = _utc(now);
    final h = _utc(handled);
    final from = h.isAfter(n) ? null : h;
    final found = <Alert>[];
    for (final a in once) {
      if (!a.at.isAfter(n) && (from == null || a.at.isAfter(from))) {
        found.add(a);
      }
    }
    if (period > Duration.zero) {
      for (final a in repeating) {
        if (a.at.isAfter(n)) continue;
        final k = n.difference(a.at).inMicroseconds ~/ period.inMicroseconds;
        final latest = a._shifted(period * k, phaseEndMoves);
        if (from == null || latest.at.isAfter(from)) found.add(latest);
      }
    }
    found.sort((a, b) => b.at.compareTo(a.at));
    for (final a in found) {
      if (!a._staleAt(n)) return a;
    }
    return null;
  }

  /// The alerts after [now] in order, without end if any repeat.
  Iterable<Alert> after(DateTime now) sync* {
    var handled = now;
    while (true) {
      final next = nextAfter(handled);
      if (next == null) return;
      final alert = due(next, handled: handled);
      if (alert != null) yield alert;
      handled = next;
    }
  }

  /// The first alert time after [now], or null if there is none.
  DateTime? nextAfter(DateTime now) {
    final n = _utc(now);
    DateTime? best;
    void consider(DateTime t) {
      if (best == null || t.isBefore(best!)) best = t;
    }

    for (final a in once) {
      if (a.at.isAfter(n)) consider(a.at);
    }
    if (period > Duration.zero) {
      for (final a in repeating) {
        final k = a.at.isAfter(n)
            ? 0
            : n.difference(a.at).inMicroseconds ~/ period.inMicroseconds + 1;
        consider(a.at.add(period * k));
      }
    }
    return best;
  }

  Map<String, Object?> toJson() => {
        'once': [for (final a in once) a.toJson()],
        'repeat': [for (final a in repeating) a.toJson()],
        'periodMs': period.inMilliseconds,
        'phaseEndMoves': phaseEndMoves,
      };
}

const List<({AlertAction action, String label})> _answerActions = [
  (action: AlertAction.switchPhase, label: 'Switch'),
  (action: AlertAction.skip, label: 'Skip'),
  (action: AlertAction.pause, label: 'Pause'),
];

class _Maker {
  _Maker(this.session) : s = session.settings;

  final TimerSession session;
  final TimerSettings s;

  Duration get unit => s.units(1);
  String get unitName => s.useSeconds ? 'sec' : 'min';

  int count(Duration d) {
    final n = (d.inMicroseconds / unit.inMicroseconds).round();
    return n < 1 ? 1 : n;
  }

  Alert warning(Phase current, Phase next, DateTime end) => Alert(
        kind: AlertKind.warning,
        at: end.subtract(s.units(s.warningTime)),
        icon: current,
        title: '${_capital(_gerund(next))} soon',
        bodyTemplate:
            '${s.warningTime} $unitName of ${_gerund(current)} left.',
        clearAfter: s.units(s.warningTime),
        phaseEnd: end,
        control: session.control,
        unit: unit,
        actions: [
          (action: AlertAction.delay5, label: 'Delay 5 $unitName'),
          (action: AlertAction.delay10, label: 'Delay 10 $unitName'),
        ],
      );

  Alert phaseOver(Phase current, Phase next, DateTime end, Duration spent,
          {DateTime? at}) =>
      Alert(
        kind: AlertKind.phaseOver,
        at: at ?? end,
        icon: next,
        title: 'Time to ${_verb(next)}',
        bodyTemplate:
            "You've been ${_gerund(current)} for ${count(spent)} $unitName.",
        clearAfter: null,
        phaseEnd: end,
        control: session.control,
        unit: unit,
        actions: _answerActions,
      );

  Alert nudge(Phase next, DateTime end) => Alert(
        kind: AlertKind.nudge,
        at: end.add(s.units(s.nudgeMinutes)),
        icon: next,
        title: 'Time to ${_verb(next)}',
        bodyTemplate: "You're {over} $unitName over.",
        clearAfter: null,
        phaseEnd: end,
        control: session.control,
        unit: unit,
        actions: _answerActions,
      );

  Alert phaseSwitch(Phase next, DateTime end) => Alert(
        kind: AlertKind.phaseSwitch,
        at: end,
        icon: next,
        title: 'Time to ${_verb(next)}',
        bodyTemplate: '${_capital(_gerund(next))} for the next '
            '${count(s.lengthOf(next))} $unitName.',
        clearAfter: s.lengthOf(next),
        phaseEnd: end,
        control: session.control,
        unit: unit,
        actions: const [],
      );
}

/// The phases that follow by themselves, up to and including the one that is
/// [session]'s phase again. Null for a corrupt session that never comes round.
List<TimerSession>? automaticRound(TimerSession session) {
  final round = <TimerSession>[];
  final cap = 4 * session.settings.walkFrequency + 8;
  var cur = session;
  while (round.length < cap) {
    cur = cur.onPhaseEnd();
    round.add(cur);
    if (cur.phase == session.phase && cur.walkCycles == session.walkCycles) {
      return round;
    }
  }
  return null;
}

/// Every alert still to come for [session]. Empty when paused.
AlertSchedule planAlerts(TimerSession session, DateTime now) {
  if (session.isPaused) return AlertSchedule.empty;
  final n = _utc(now);
  final s = session.settings;
  final make = _Maker(session);
  final end = session.phaseEndsAt!;

  if (s.confirmSwitches) {
    final next = session.upcomingPhase;
    final once = <Alert>[];
    final warnAt = end.subtract(s.units(s.warningTime));
    if (s.warningEnabled && warnAt.isAfter(n)) {
      once.add(make.warning(session.phase, next, end));
    }
    if (end.isAfter(n)) {
      once.add(make.phaseOver(session.phase, next, end, session.spent(end)));
    }
    return AlertSchedule(
      once: once,
      repeating: [make.nudge(next, end)],
      period: s.units(s.nudgeMinutes),
      phaseEndMoves: false,
    );
  }

  final once = <Alert>[];
  final first = session.onPhaseEnd();
  final warnAt = end.subtract(s.units(s.warningTime));
  if (s.warningEnabled && warnAt.isAfter(n)) {
    once.add(make.warning(session.phase, first.phase, end));
  }
  if (end.isAfter(n)) once.add(make.phaseSwitch(first.phase, end));

  final round = automaticRound(session);
  if (round == null) return AlertSchedule(once: once);
  final repeating = <Alert>[];
  var period = Duration.zero;
  for (final cur in round) {
    final curEnd = cur.phaseEndsAt!;
    final next = cur.onPhaseEnd();
    if (s.warningEnabled && s.lengthOf(cur.phase) > s.units(s.warningTime)) {
      repeating.add(make.warning(cur.phase, next.phase, curEnd));
    }
    repeating.add(make.phaseSwitch(next.phase, curEnd));
    period += s.lengthOf(cur.phase);
  }
  return AlertSchedule(
    once: once,
    repeating: repeating,
    period: period,
    phaseEndMoves: true,
  );
}

/// What to show at once after [tap] led to [next]: Skip may leave the phase
/// over and ask for another one.
Alert? alertAfter(AlertTap tap, TimerSession next, DateTime now) =>
    tap.action == AlertAction.skip && next.askedPhase != null
        ? askAlert(next, now)
        : null;

/// The "Time to ..." alert for a session that is over, to show at once.
Alert askAlert(TimerSession session, DateTime now) {
  final n = _utc(now);
  return _Maker(session).phaseOver(
    session.phase,
    session.upcomingPhase,
    session.phaseEndsAt ?? n.subtract(session.over(n)),
    session.spent(n),
    at: n,
  );
}
