import 'package:Uptime/timer/alert_tap.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/widget_plan.dart';
import 'package:flutter_test/flutter_test.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int n) => t0.add(Duration(minutes: n));

const confirm = TimerSettings(sitMinutes: 30, standMinutes: 20);
const autoWalk = TimerSettings(
    sitMinutes: 30,
    standMinutes: 20,
    confirmSwitches: false,
    walkEnabled: true,
    walkMinutes: 10,
    walkFrequency: 2);

List<String> ids(WidgetFrame f) => [for (final a in f.actions) a.action.id];

/// What Android picks, as WidgetPlan.kt does it: phase and phase end at [now].
(Phase, DateTime?) shown(WidgetPlan p, DateTime now) {
  WidgetFrame best = p.once.first;
  var at = best.at;
  var moved = Duration.zero;
  for (final f in p.once) {
    if (!f.at.isAfter(now) && !f.at.isBefore(at)) (best, at) = (f, f.at);
  }
  for (final f in p.repeating) {
    if (f.at.isAfter(now)) continue;
    final by = p.period *
        (now.difference(f.at).inMicroseconds ~/ p.period.inMicroseconds);
    if (!f.at.add(by).isBefore(at)) {
      (best, at, moved) = (f, f.at.add(by), by);
    }
  }
  return (best.icon, best.endsAt?.add(moved));
}

void main() {
  test('confirming: running, then over at the phase end', () {
    final s = TimerSession.start(confirm, t0);
    final p = planWidget(s, t0);
    expect(p.repeating, isEmpty);
    expect(p.once, hasLength(2));
    final (running, over) = (p.once[0], p.once[1]);
    expect((running.at, running.state, running.icon, running.title),
        (t0, WidgetState.running, Phase.sit, 'Sitting'));
    expect((running.endsAt, running.left, running.control),
        (m(30), null, s.control));
    expect(ids(running), ['pause']);
    expect((over.at, over.state, over.icon, over.title),
        (m(30), WidgetState.over, Phase.stand, 'Time to stand'));
    expect((over.endsAt, over.control), (m(30), s.control));
    expect(ids(over), ['switch', 'skip', 'pause']);
  });

  test('confirming: over once the phase has ended', () {
    final p = planWidget(TimerSession.start(confirm, t0), m(45));
    expect(shown(p, m(45)), (Phase.stand, m(30)));
    // The clock is set back.
    expect(shown(p, m(20)), (Phase.sit, m(30)));
  });

  test('over asks for the phase Skip asked for', () {
    final s = TimerSession.start(
        const TimerSettings(walkEnabled: true, walkFrequency: 1), t0);
    final p = planWidget(s.skipUpcoming(m(31)), m(31));
    expect((p.once.last.icon, p.once.last.title),
        (Phase.walk, 'Time to walk'));
  });

  test('paused: one frame that does not tick', () {
    final s = TimerSession.start(confirm, t0).pause(m(10));
    final f = planWidget(s, m(10)).once.single;
    expect((f.state, f.icon, f.title, f.shortTitle),
        (WidgetState.paused, Phase.sit, 'Sitting, paused', 'Paused'));
    expect((f.endsAt, f.left), (null, const Duration(minutes: 20)));
    expect(ids(f), ['resume', 'stop']);
  });

  test('paused while over: the time over, as less than nothing left', () {
    final s = TimerSession.start(confirm, t0).pause(m(33));
    expect(planWidget(s, m(33)).once.single.left, const Duration(minutes: -3));
  });

  test('automatic: matches the session for days', () {
    final s = TimerSession.start(autoWalk, t0);
    final p = planWidget(s, t0);
    expect(p.period, const Duration(minutes: 110)); // Two cycles and a walk.
    for (var i = 0; i < 3 * 24 * 60; i++) {
      final now = m(i).add(const Duration(seconds: 1));
      final truth = s.at(now);
      expect(shown(p, now), (truth.phase, truth.phaseEndsAt), reason: '$i min');
    }
  });

  test('automatic: planned late it starts from the present phase', () {
    final p = planWidget(TimerSession.start(autoWalk, t0), m(35));
    expect((p.once.single.icon, p.once.single.endsAt), (Phase.stand, m(50)));
    expect(p.once.single.state, WidgetState.running);
  });

  test('every frame of an automatic round has a button that still applies', () {
    final s = TimerSession.start(autoWalk, t0);
    final p = planWidget(s, t0);
    for (final f in [...p.once, ...p.repeating]) {
      expect(ids(f), ['pause']);
      final at = f.at.add(const Duration(minutes: 1));
      final tap = AlertTap(
          action: AlertAction.pause,
          control: f.control,
          phaseEndMs: f.endsAt!.millisecondsSinceEpoch,
          at: at);
      expect(applyTap(s, tap)?.isPaused, isTrue);
    }
  });

  test('JSON for Android', () {
    final s = TimerSession.start(confirm, t0).pause(m(10));
    expect(planWidget(s, m(10)).toJson(), {
      'once': [
        {
          'atMs': m(10).millisecondsSinceEpoch,
          'state': 'paused',
          'icon': 'sit',
          'title': 'Sitting, paused',
          'shortTitle': 'Paused',
          'control': s.control,
          'endsAtMs': null,
          'leftMs': 20 * 60 * 1000,
          'actions': [
            {'id': 'resume', 'label': 'Resume'},
            {'id': 'stop', 'label': 'Stop'},
          ],
        },
      ],
      'repeat': <Object?>[],
      'periodMs': 0,
    });
  });
}
