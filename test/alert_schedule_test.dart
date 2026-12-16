import 'package:flutter_test/flutter_test.dart';
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/timer_session.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
DateTime m(int n) => t0.add(Duration(minutes: n));

const c = TimerSettings(confirmSwitches: true);
const auto = TimerSettings(confirmSwitches: false);
const autoWalk =
    TimerSettings(confirmSwitches: false, walkEnabled: true, walkFrequency: 2);
const walk1 =
    TimerSettings(confirmSwitches: true, walkEnabled: true, walkFrequency: 1);

/// The alert shown at [at], planned at [planned].
Alert shown(TimerSession s, DateTime at, {DateTime? planned}) {
  final p = planAlerts(s, planned ?? s.lastControlAt);
  return p.due(at, handled: at.subtract(const Duration(seconds: 1)))!;
}

Alert hand({
  required DateTime at,
  Duration? clearAfter,
  AlertKind kind = AlertKind.warning,
}) =>
    Alert(
      kind: kind,
      at: at,
      icon: Phase.sit,
      title: 't',
      bodyTemplate: 'b',
      clearAfter: clearAfter,
      phaseEnd: at,
      control: 'x',
      unit: const Duration(minutes: 1),
      actions: const [],
    );

void main() {
  test('confirming: warning, phase over, then nudges for ever', () {
    final p = planAlerts(TimerSession.start(c, t0), t0);
    expect([for (final a in p.once) (a.at, a.title, a.body(a.at))], [
      (m(25), 'Standing soon', '5 min of sitting left.'),
      (m(30), 'Time to stand', "You've been sitting for 30 min."),
    ]);
    expect(p.nextAfter(m(30)), m(35));
    expect(p.nextAfter(m(1000)), m(1005));
    final nudge = p.due(m(41), handled: m(35))!;
    expect((nudge.at, nudge.title, nudge.body(m(41))),
        (m(40), 'Time to stand', "You're 11 min over."));
  });

  test('a gap gives one alert', () {
    final p = planAlerts(TimerSession.start(c, t0), t0);
    expect(p.due(m(3000), handled: t0)!.at, m(3000));
    expect(p.due(m(3000), handled: m(3000)), isNull);
  });

  test('a clock moved back does not silence alerts', () {
    final p = planAlerts(TimerSession.start(c, t0), t0);
    expect(p.due(m(30), handled: m(600))!.title, 'Time to stand');
  });

  test('automatic repeats a whole walk cycle', () {
    final s = TimerSession.start(autoWalk, t0);
    final p = planAlerts(s, t0);
    expect(p.period, const Duration(minutes: 125));
    expect(p.due(m(30), handled: t0)!.body(m(30)),
        'Standing for the next 30 min.');
    expect(p.due(m(120), handled: m(119))!.title, 'Time to walk');
    expect(p.due(m(245), handled: m(244))!.title, 'Time to walk');
  });

  test('a paused session has no alerts', () {
    final s = TimerSession.start(c, t0).pause(m(5));
    expect(planAlerts(s, m(6)).once, isEmpty);
    expect(planAlerts(s, m(6)).nextAfter(m(6)), isNull);
    expect(AlertSchedule.empty.due(m(6), handled: t0), isNull);
  });

  group('wording', () {
    test('sit to stand', () {
      final s = TimerSession.start(c, t0);
      expect(shown(s, m(25)).title, 'Standing soon');
      final over = shown(s, m(30));
      expect((over.title, over.body(m(30))),
          ('Time to stand', "You've been sitting for 30 min."));
      final nudge = shown(s, m(40));
      expect((nudge.title, nudge.body(m(40))),
          ('Time to stand', "You're 10 min over."));
      final a = shown(TimerSession.start(auto, t0), m(30));
      expect((a.title, a.body(m(30))),
          ('Time to stand', 'Standing for the next 30 min.'));
    });

    test('stand to sit', () {
      final s = TimerSession.start(c.copyWith(startPhase: Phase.stand), t0);
      expect(shown(s, m(25)).title, 'Sitting soon');
      expect(shown(s, m(25)).body(m(25)), '5 min of standing left.');
      final over = shown(s, m(30));
      expect((over.title, over.body(m(30))),
          ('Time to sit', "You've been standing for 30 min."));
      expect(shown(s, m(40)).body(m(40)), "You're 10 min over.");
      final a = shown(
          TimerSession.start(auto.copyWith(startPhase: Phase.stand), t0), m(30));
      expect((a.title, a.body(m(30))),
          ('Time to sit', 'Sitting for the next 30 min.'));
    });

    test('stand to walk, and walk to sit', () {
      final s = TimerSession.start(
          walk1.copyWith(startPhase: Phase.stand), t0);
      expect(shown(s, m(25)).title, 'Walking soon');
      final over = shown(s, m(30));
      expect((over.title, over.body(m(30))),
          ('Time to walk', "You've been standing for 30 min."));
      expect(shown(s, m(40)).title, 'Time to walk');
      final a = shown(
          TimerSession.start(
              autoWalk.copyWith(
                  startPhase: Phase.stand, walkFrequency: 1),
              t0),
          m(30));
      expect((a.title, a.body(m(30))),
          ('Time to walk', 'Walking for the next 5 min.'));

      final w = TimerSession.start(
          c.copyWith(startPhase: Phase.walk, walkEnabled: true), t0);
      final wo = shown(w, m(5));
      expect((wo.title, wo.body(m(5))),
          ('Time to sit', "You've been walking for 5 min."));
      expect(shown(w, m(10)).body(m(10)), "You're 5 min over.");
    });

    test('seconds mode says sec', () {
      final s = TimerSession.start(
          c.copyWith(useSeconds: true, sitMinutes: 30, warningTime: 5), t0);
      final over = shown(s, t0.add(const Duration(seconds: 30)));
      expect(over.body(over.at), "You've been sitting for 30 sec.");
      final w = shown(s, t0.add(const Duration(seconds: 25)));
      expect(w.body(w.at), '5 sec of sitting left.');
      expect([for (final a in w.actions) a.label],
          ['Delay 5 sec', 'Delay 10 sec']);
      final n = shown(s, t0.add(const Duration(seconds: 100)));
      expect(n.body(n.at), "You're 70 sec over.");
      expect(n.unit, const Duration(seconds: 1));
    });

    test('a nudge says at least 1', () {
      final s = TimerSession.start(c.copyWith(nudgeMinutes: 1), t0);
      final p = planAlerts(s, t0);
      expect(p.nextAfter(m(30)), m(31));
      final n = p.due(m(31), handled: m(30))!;
      expect(n.body(m(31)), "You're 1 min over.");
      expect(n.body(m(30)), "You're 1 min over.");
      expect(n.body(m(30).add(const Duration(seconds: 59))),
          "You're 1 min over.");
    });

    test('time added makes the sitting time longer', () {
      final s = TimerSession.start(c, t0).addTime(const Duration(minutes: 5), m(10));
      final o = shown(s, m(35), planned: m(10));
      expect(o.body(m(35)), "You've been sitting for 35 min.");
      expect(o.at, m(35));
    });
  });

  group('icons, buttons', () {
    test('warning shows the current phase, the rest the upcoming one', () {
      final s = TimerSession.start(c, t0);
      expect(shown(s, m(25)).icon, Phase.sit);
      expect(shown(s, m(30)).icon, Phase.stand);
      expect(shown(s, m(40)).icon, Phase.stand);
      final a = planAlerts(TimerSession.start(auto, t0), t0);
      expect([for (final x in a.once) x.icon], [Phase.sit, Phase.stand]);
    });

    test('labels, at most three buttons, none for automatic switches', () {
      final p = planAlerts(TimerSession.start(c, t0), t0);
      List<(String, String)> of(Alert a) =>
          [for (final x in a.actions) (x.action.id, x.label)];
      expect(of(p.once[0]),
          [('delay5', 'Delay 5 min'), ('delay10', 'Delay 10 min')]);
      expect(of(p.once[1]),
          [('switch', 'Switch'), ('skip', 'Skip'), ('pause', 'Pause')]);
      expect(of(p.repeating[0]), of(p.once[1]));
      final a = planAlerts(TimerSession.start(autoWalk, t0), t0);
      for (final x in [...p.once, ...p.repeating, ...a.once, ...a.repeating]) {
        expect(x.actions.length, lessThanOrEqualTo(3));
      }
      expect(a.once[1].actions, isEmpty);
      expect([for (final x in a.repeating) if (x.kind == AlertKind.phaseSwitch) x.actions.length],
          everyElement(0));
    });

    test('alerts carry the control and phase end of the session', () {
      final s = TimerSession.start(c, t0).addTime(const Duration(minutes: 5), m(1));
      final p = planAlerts(s, m(1));
      for (final x in [...p.once, ...p.repeating]) {
        expect(x.control, s.control);
        expect(x.phaseEnd, m(35));
      }
      final a = TimerSession.start(auto, t0);
      for (final x in planAlerts(a, t0).repeating) {
        expect(x.control, a.control);
      }
    });
  });

  group('windows', () {
    test('clearAfter', () {
      final p = planAlerts(TimerSession.start(autoWalk, t0), t0);
      expect(p.once[0].clearAfter, const Duration(minutes: 5));
      expect(p.once[1].clearAfter, const Duration(minutes: 30));
      final q = planAlerts(TimerSession.start(c, t0), t0);
      expect(q.once[0].clearAfter, const Duration(minutes: 5));
      expect(q.once[1].clearAfter, isNull);
      expect(q.repeating[0].clearAfter, isNull);
    });

    test('a stale warning is not returned', () {
      final s = AlertSchedule(once: [
        hand(at: m(25), clearAfter: const Duration(minutes: 5)),
      ]);
      expect(s.due(m(29), handled: t0), isNotNull);
      expect(s.due(m(30), handled: t0), isNull);
      expect(s.due(m(31), handled: t0), isNull);
    });

    test('an earlier alert that is not stale stands in for a stale one', () {
      final keep = hand(at: m(10), kind: AlertKind.nudge);
      final s = AlertSchedule(once: [
        keep,
        hand(at: m(25), clearAfter: const Duration(minutes: 5)),
      ]);
      expect(s.due(m(31), handled: t0), same(keep));
      expect(s.due(m(31), handled: m(10)), isNull);
    });

    test('a warning is no longer returned once the phase has ended', () {
      final p = planAlerts(TimerSession.start(auto, t0), t0);
      expect(p.due(m(30), handled: m(26))!.kind, AlertKind.phaseSwitch);
      expect(p.due(m(26), handled: t0)!.kind, AlertKind.warning);
      // Long after: only the latest alert, whatever its kind.
      final late = p.due(m(30 + 60 * 100 + 27), handled: t0)!;
      expect(late.kind, AlertKind.warning);
      expect(late.at, m(30 + 60 * 100 + 25));
    });
  });

  group('plans', () {
    test('already over: no one-off alerts, nudges on the grid', () {
      final s = TimerSession.start(c, t0);
      final p = planAlerts(s, m(42));
      expect(p.once, isEmpty);
      expect(p.nextAfter(m(42)), m(45));
      expect(p.nextAfter(m(45)), m(50));
      final d = p.due(m(42), handled: m(35))!;
      expect(d.at, m(40));
    });

    test('a warning only has to be in the future', () {
      final s = TimerSession.start(c, t0);
      final p = planAlerts(s, m(27));
      expect([for (final a in p.once) a.kind], [AlertKind.phaseOver]);
    });

    test('warnings off, and later phases no longer than the warning', () {
      final off = planAlerts(
          TimerSession.start(c.copyWith(warningEnabled: false), t0), t0);
      expect([for (final a in off.once) a.kind], [AlertKind.phaseOver]);
      final short = planAlerts(
          TimerSession.start(
              autoWalk.copyWith(walkMinutes: 5, warningTime: 5), t0),
          t0);
      // Walk lasts exactly the warning time: it gets no warning.
      expect([
        for (final a in short.repeating)
          if (a.kind == AlertKind.warning) a.title
      ], [
        'Sitting soon',
        'Standing soon',
        'Walking soon',
        'Standing soon',
      ]);
    });

    test('nextAfter agrees with stepping the session through 48 hours', () {
      final start = TimerSession.start(autoWalk, t0);
      final limit = t0.add(const Duration(hours: 48));
      final expected = <DateTime>[];
      var s = start;
      var first = true;
      while (true) {
        final end = s.phaseEndsAt!;
        if (end.isAfter(limit)) break;
        final warn = end.subtract(const Duration(minutes: 5));
        final long = s.settings.lengthOf(s.phase) >
            const Duration(minutes: 5);
        if (first ? warn.isAfter(t0) : long) expected.add(warn);
        expected.add(end);
        s = s.at(end, catchUp: CatchUp.everyPhase)!;
        first = false;
      }
      final p = planAlerts(start, t0);
      final got = <DateTime>[];
      var t = p.nextAfter(t0);
      while (t != null && !t.isAfter(limit)) {
        got.add(t);
        t = p.nextAfter(t);
      }
      expect(got, expected);
    });

    test('askAlert after a Skip that asks for the walk', () {
      final s = TimerSession.start(walk1, t0).skipUpcoming(m(40));
      final a = askAlert(s, m(41));
      expect((a.title, a.body(m(41)), a.at, a.icon),
          ('Time to walk', "You've been sitting for 41 min.", m(41), Phase.walk));
      expect(a.control, s.control);
      expect(a.phaseEnd, m(30));
      expect([for (final x in a.actions) x.action],
          [AlertAction.switchPhase, AlertAction.skip, AlertAction.pause]);
    });

    test('askAlert for a plain over session', () {
      final s = TimerSession.start(c, t0);
      final a = askAlert(s, m(32));
      expect((a.title, a.body(m(32))),
          ('Time to stand', "You've been sitting for 32 min."));
    });
  });

  group('toJson', () {
    int ms(DateTime t) => t.millisecondsSinceEpoch;

    test('confirming', () {
      final s = TimerSession.start(c, t0);
      final control = s.control;
      expect(planAlerts(s, t0).toJson(), {
        'once': [
          {
            'atMs': ms(m(25)),
            'title': 'Standing soon',
            'body': '5 min of sitting left.',
            'icon': 'sit',
            'channel': 'phase_warning',
            'clearAfterMs': 300000,
            'phaseEndMs': ms(m(30)),
            'control': control,
            'unitMs': 60000,
            'actions': [
              {'id': 'delay5', 'label': 'Delay 5 min'},
              {'id': 'delay10', 'label': 'Delay 10 min'},
            ],
          },
          {
            'atMs': ms(m(30)),
            'title': 'Time to stand',
            'body': "You've been sitting for 30 min.",
            'icon': 'stand',
            'channel': 'phase_switch',
            'clearAfterMs': null,
            'phaseEndMs': ms(m(30)),
            'control': control,
            'unitMs': 60000,
            'actions': [
              {'id': 'switch', 'label': 'Switch'},
              {'id': 'skip', 'label': 'Skip'},
              {'id': 'pause', 'label': 'Pause'},
            ],
          },
        ],
        'repeat': [
          {
            'atMs': ms(m(35)),
            'title': 'Time to stand',
            'body': "You're {over} min over.",
            'icon': 'stand',
            'channel': 'phase_switch',
            'clearAfterMs': null,
            'phaseEndMs': ms(m(30)),
            'control': control,
            'unitMs': 60000,
            'actions': [
              {'id': 'switch', 'label': 'Switch'},
              {'id': 'skip', 'label': 'Skip'},
              {'id': 'pause', 'label': 'Pause'},
            ],
          },
        ],
        'periodMs': 300000,
        'phaseEndMoves': false,
      });
    });

    test('automatic', () {
      final s = TimerSession.start(auto.copyWith(warningTime: 5), t0);
      final control = s.control;
      Map<String, Object?> warn(int at, int end, String title, String icon,
              String body) =>
          {
            'atMs': ms(m(at)),
            'title': title,
            'body': body,
            'icon': icon,
            'channel': 'phase_warning',
            'clearAfterMs': 300000,
            'phaseEndMs': ms(m(end)),
            'control': control,
            'unitMs': 60000,
            'actions': [
              {'id': 'delay5', 'label': 'Delay 5 min'},
              {'id': 'delay10', 'label': 'Delay 10 min'},
            ],
          };
      Map<String, Object?> sw(int at, String title, String icon, String body) =>
          {
            'atMs': ms(m(at)),
            'title': title,
            'body': body,
            'icon': icon,
            'channel': 'phase_switch',
            'clearAfterMs': 1800000,
            'phaseEndMs': ms(m(at)),
            'control': control,
            'unitMs': 60000,
            'actions': <Object?>[],
          };
      expect(planAlerts(s, t0).toJson(), {
        'once': [
          warn(25, 30, 'Standing soon', 'sit', '5 min of sitting left.'),
          sw(30, 'Time to stand', 'stand', 'Standing for the next 30 min.'),
        ],
        'repeat': [
          warn(55, 60, 'Sitting soon', 'stand', '5 min of standing left.'),
          sw(60, 'Time to sit', 'sit', 'Sitting for the next 30 min.'),
          warn(85, 90, 'Standing soon', 'sit', '5 min of sitting left.'),
          sw(90, 'Time to stand', 'stand', 'Standing for the next 30 min.'),
        ],
        'periodMs': 3600000,
        'phaseEndMoves': true,
      });
      expect(AlertSchedule.empty.toJson(), {
        'once': <Object?>[],
        'repeat': <Object?>[],
        'periodMs': 0,
        'phaseEndMoves': false,
      });
    });
  });
}
