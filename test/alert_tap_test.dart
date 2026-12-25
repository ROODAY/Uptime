import 'package:flutter_test/flutter_test.dart';
import 'package:Uptime/timer/alert_tap.dart';
import 'package:Uptime/timer/timer_session.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int n) => t0.add(Duration(minutes: n));

const c = TimerSettings(confirmSwitches: true);
const w =
    TimerSettings(confirmSwitches: true, walkEnabled: true, walkFrequency: 1);

AlertTap tapFor(TimerSession s, AlertAction a, DateTime at) => AlertTap(
      action: a,
      control: s.control,
      phaseEndMs: s.phaseEndsAt!.millisecondsSinceEpoch,
      at: at,
    );

void main() {
  final s = TimerSession.start(c, t0);

  test('switch', () {
    final r = applyTap(s, tapFor(s, AlertAction.switchPhase, m(40)))!;
    expect((r.phase, r.phaseEndsAt), (Phase.stand, m(70)));
  });

  test('skip', () {
    final r = applyTap(s, tapFor(s, AlertAction.skip, m(40)))!;
    expect((r.phase, r.phaseEndsAt), (Phase.sit, m(70)));
  });

  test('pause', () {
    final r = applyTap(s, tapFor(s, AlertAction.pause, m(40)))!;
    expect(r.isPaused, isTrue);
    expect(r.over(m(45)), const Duration(minutes: 10));
  });

  test('delay 5 and 10', () {
    final a = applyTap(s, tapFor(s, AlertAction.delay5, m(40)))!;
    expect(a.phaseEndsAt, m(45));
    final b = applyTap(s, tapFor(s, AlertAction.delay10, m(40)))!;
    expect(b.phaseEndsAt, m(50));
  });

  test('delay uses the unit of the settings', () {
    final sec = TimerSession.start(c.copyWith(useSeconds: true), t0);
    final end = sec.phaseEndsAt!;
    final r = applyTap(sec, tapFor(sec, AlertAction.delay5, end))!;
    expect(r.phaseEndsAt, end.add(const Duration(seconds: 5)));
  });

  test('a second identical tap changes nothing', () {
    for (final a in AlertAction.values.take(5)) {
      final tap = tapFor(s, a, m(40));
      final first = applyTap(s, tap)!;
      expect(applyTap(first, tap), isNull, reason: a.id);
    }
  });

  test('a tap from before a skip that only asked for another phase is stale',
      () {
    final before = TimerSession.start(w, t0);
    final tap = tapFor(before, AlertAction.skip, m(40));
    final after = before.skipUpcoming(m(35));
    expect(after.phaseEndsAt, before.phaseEndsAt);
    expect(applyTap(after, tap), isNull);
  });

  test('a paused session is stale', () {
    final p = s.pause(m(10));
    final tap = AlertTap(
      action: AlertAction.delay5,
      control: p.control,
      phaseEndMs: s.phaseEndsAt!.millisecondsSinceEpoch,
      at: m(12),
    );
    expect(applyTap(p, tap), isNull);
  });

  group('from the widget', () {
    const mine = TimerSettings(sitMinutes: 45);
    AlertTap tap(AlertAction a, String control, DateTime at) =>
        AlertTap(action: a, control: control, phaseEndMs: 0, at: at);

    test('start uses the settings, as of the tap', () {
      final r = applyWidgetTap(null, tap(AlertAction.start, 'none', m(3)), mine)!;
      expect((r.session!.phase, r.session!.phaseEndsAt), (Phase.sit, m(48)));
    });

    test('start does nothing to a timer that is there', () {
      for (final there in [s, s.pause(m(1))]) {
        final start = tap(AlertAction.start, there.control, m(3));
        expect(applyWidgetTap(there, start, mine), isNull);
      }
    });

    test('resume, also when over', () {
      final p = s.pause(m(10));
      final r = applyWidgetTap(p, tap(AlertAction.resume, p.control, m(60)), mine)!;
      expect(r.session!.phaseEndsAt, m(80));
      final late = s.pause(m(33));
      final o =
          applyWidgetTap(late, tap(AlertAction.resume, late.control, m(60)), mine)!;
      expect(o.session!.over(m(60)), const Duration(minutes: 3));
    });

    test('stop only a paused timer', () {
      final p = s.pause(m(10));
      expect(applyWidgetTap(p, tap(AlertAction.stop, p.control, m(11)), mine),
          (session: null));
      expect(applyWidgetTap(s, tap(AlertAction.stop, s.control, m(11)), mine),
          isNull);
    });

    test('resume and stop drawn for an older state are stale', () {
      final old = s.pause(m(10));
      final now = old.resume(m(11)).pause(m(12));
      for (final a in [AlertAction.resume, AlertAction.stop]) {
        expect(applyWidgetTap(now, tap(a, old.control, m(13)), mine), isNull);
        expect(applyWidgetTap(null, tap(a, old.control, m(13)), mine), isNull);
      }
      expect(applyTap(s, tap(AlertAction.resume, s.control, m(1))), isNull);
    });

    test('an alert button works as before', () {
      final r = applyWidgetTap(s, tapFor(s, AlertAction.pause, m(4)), mine)!;
      expect(r.session!.isPaused, isTrue);
    });
  });

  test('encode and decode', () {
    final tap = tapFor(s, AlertAction.delay10, m(40));
    expect(tap.encode(),
        'delay10|${s.control}|${s.phaseEndsAt!.millisecondsSinceEpoch}');
    final back = AlertTap.decode(tap.encode(), m(41))!;
    expect(back.action, AlertAction.delay10);
    expect(back.control, s.control);
    expect(back.phaseEndMs, tap.phaseEndMs);
    expect(back.at, m(41));
    for (final bad in [null, '', 'delay5:123', 'x|y|z', 'skip|a|b', 'skip|a|1|2']) {
      expect(AlertTap.decode(bad, m(1)), isNull, reason: '$bad');
    }
  });
}
