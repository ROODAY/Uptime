import 'alert_schedule.dart';
import 'timer_session.dart';

enum WidgetState { running, over, paused }

const Map<Phase, String> _doing = {
  Phase.sit: 'Sitting',
  Phase.stand: 'Standing',
  Phase.walk: 'Walking',
};

const _pause = (action: AlertAction.pause, label: 'Pause');

/// What the Android home screen widget shows from [at] until the next frame.
/// Pure data: Android draws it.
class WidgetFrame {
  const WidgetFrame({
    required this.at,
    required this.state,
    required this.icon,
    required this.title,
    required this.shortTitle,
    required this.control,
    required this.actions,
    this.endsAt,
    this.left,
  });

  final DateTime at;
  final WidgetState state;

  /// Over: the upcoming phase. Everything else: the current phase.
  final Phase icon;
  final String title;

  /// [title] where there is little room.
  final String shortTitle;

  /// [TimerSession.control] the frame was planned for.
  final String control;
  final List<({AlertAction action, String label})> actions;

  /// The phase end to count down to, or up from once over. Null when paused.
  final DateTime? endsAt;

  /// Only when paused: the time left. Negative: the time over.
  final Duration? left;

  Map<String, Object?> toJson() => {
        'atMs': at.millisecondsSinceEpoch,
        'state': state.name,
        'icon': icon.name,
        'title': title,
        'shortTitle': shortTitle,
        'control': control,
        'endsAtMs': endsAt?.millisecondsSinceEpoch,
        'leftMs': left?.inMilliseconds,
        'actions': [
          for (final a in actions) {'id': a.action.id, 'label': a.label},
        ],
      };
}

/// The frames to come: some once, then some that go round for ever.
class WidgetPlan {
  const WidgetPlan({
    required this.once,
    this.repeating = const [],
    this.period = Duration.zero,
  });

  final List<WidgetFrame> once;

  /// Repetition `k >= 0` of a frame has `at` and `endsAt` moved by
  /// `k * period`.
  final List<WidgetFrame> repeating;
  final Duration period;

  Map<String, Object?> toJson() => {
        'once': [for (final f in once) f.toJson()],
        'repeat': [for (final f in repeating) f.toJson()],
        'periodMs': period.inMilliseconds,
      };
}

/// What the widget shows for [session] from [now] on.
WidgetPlan planWidget(TimerSession session, DateTime now) {
  final s = session.at(now);
  final phase = _doing[s.phase]!;

  if (s.isPaused) {
    return WidgetPlan(once: [
      WidgetFrame(
        at: now,
        state: WidgetState.paused,
        icon: s.phase,
        title: '$phase, paused',
        shortTitle: 'Paused',
        control: s.control,
        left: s.pausedRemaining,
        actions: const [
          (action: AlertAction.resume, label: 'Resume'),
          (action: AlertAction.stop, label: 'Stop'),
        ],
      ),
    ]);
  }

  WidgetFrame running(TimerSession s, DateTime at) => WidgetFrame(
        at: at,
        state: WidgetState.running,
        icon: s.phase,
        title: _doing[s.phase]!,
        shortTitle: _doing[s.phase]!,
        control: s.control,
        endsAt: s.phaseEndsAt,
        actions: const [_pause],
      );

  final end = s.phaseEndsAt!;
  if (s.settings.confirmSwitches) {
    final next = s.upcomingPhase;
    return WidgetPlan(once: [
      // Also when over, in case the clock is set back.
      running(s,
          s.isOver(now) ? end.subtract(const Duration(milliseconds: 1)) : now),
      WidgetFrame(
        at: end,
        state: WidgetState.over,
        icon: next,
        title: 'Time to ${next.name}',
        shortTitle: 'Time to ${next.name}',
        control: s.control,
        endsAt: end,
        actions: const [
          (action: AlertAction.switchPhase, label: 'Switch'),
          (action: AlertAction.skip, label: 'Skip'),
          _pause,
        ],
      ),
    ]);
  }

  final repeating = <WidgetFrame>[];
  var period = Duration.zero;
  var startsAt = end;
  for (final p in automaticRound(s) ?? const <TimerSession>[]) {
    repeating.add(running(p, startsAt));
    startsAt = p.phaseEndsAt!;
    period = startsAt.difference(end);
  }
  return WidgetPlan(
      once: [running(s, now)], repeating: repeating, period: period);
}
