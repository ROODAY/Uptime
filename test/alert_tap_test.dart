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
    for (final a in AlertAction.values) {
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
