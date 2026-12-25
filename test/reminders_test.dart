import 'dart:async';
import 'dart:io' show File, Platform;

import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/alert_tap.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

final t0 = DateTime.utc(2026, 1, 1, 9);
const auto = TimerSettings(confirmSwitches: false);

/// Told apart by their number of minutes.
AlertSchedule schedule(int id) =>
    AlertSchedule(period: Duration(minutes: id));

final ask = askAlert(TimerSession.start(const TimerSettings(), t0), t0);

Future<void> pump() => Future<void>.delayed(Duration.zero);

class Delivery {
  Delivery(AlertSchedule schedule, this.clearShown, this.show)
      : id = schedule.period.inMinutes;
  final int id;
  final bool clearShown;
  final Alert? show;
}

Future<void> start(Reminders r) => r.init(
      onTap: (_) {},
      onAppleDelay: (_) {},
      onAppleSnooze: (_, __) {},
      onOpen: () {},
    );

class Shown {
  Shown(this.at, this.id, this.title, this.body, this.details);
  final DateTime at;
  final int id;
  final String title;
  final String body;
  final NotificationDetails details;

  /// What each button says and sends back, the same on both platforms.
  List<(String, String)> get buttons {
    final windows = [
      for (final a in details.windows!.actions) (a.content, a.arguments),
    ];
    expect([for (final a in details.linux!.actions) (a.label, a.key)], windows);
    // Every alert has its phase's picture, and the file exists.
    expect(File(details.linux!.icon!.content as String).existsSync(), isTrue);
    return windows;
  }
}

class FakePlugin extends Fake implements FlutterLocalNotificationsPlugin {
  FakePlugin(this.clock);
  final DateTime Function() clock;
  final shown = <Shown>[];
  final methods = <String>[];
  Duration cancelAllTakes = Duration.zero;
  late DidReceiveNotificationResponseCallback respond;

  @override
  Future<bool?> initialize(
    InitializationSettings initializationSettings, {
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
        onDidReceiveBackgroundNotificationResponse,
  }) async {
    respond = onDidReceiveNotificationResponse!;
    return true;
  }

  @override
  Future<void> show(int id, String? title, String? body,
      NotificationDetails? notificationDetails,
      {String? payload}) async {
    methods.add('show');
    shown.add(Shown(clock(), id, title!, body!, notificationDetails!));
  }

  @override
  Future<void> cancel(int id, {String? tag}) async => methods.add('cancel');

  @override
  Future<void> cancelAll() async {
    methods.add('cancelAll');
    if (cancelAllTakes > Duration.zero) {
      await Future<void>.delayed(cancelAllTakes);
    }
  }
}

void main() {
  group('LatestOnly', () {
    test('never overlaps, finishes with the last, first sees it stale',
        () async {
      final queue = LatestOnly();
      var running = 0;
      var maxRunning = 0;
      final ran = <int>[];
      final firstCurrent = <bool>[];
      final gate = Completer<void>();

      Future<void> job(int n, bool Function() isCurrent) async {
        running++;
        maxRunning = running > maxRunning ? running : maxRunning;
        if (n == 1) {
          await gate.future;
          firstCurrent.add(isCurrent());
        } else {
          await pump();
        }
        ran.add(n);
        if (n == 3) expect(isCurrent(), isTrue);
        running--;
      }

      final f1 = queue.run((c) => job(1, c));
      final f2 = queue.run((c) => job(2, c));
      final f3 = queue.run((c) => job(3, c));
      await pump();
      gate.complete();
      await Future.wait([f1, f2, f3]);

      expect(maxRunning, 1);
      expect(firstCurrent, [false]);
      expect(ran.first, 1);
      expect(ran.last, 3);
      expect(ran, isNot(contains(2)));
    });

    test('keeps going after a job throws', () async {
      final queue = LatestOnly();
      await expectLater(
          queue.run((_) async => throw StateError('boom')), throwsStateError);
      var ran = false;
      await queue.run((_) async => ran = true);
      expect(ran, isTrue);
    });
  });

  group('Reminders before init', () {
    test('follow waits for init, then delivers only the latest', () async {
      final deliveries = <Delivery>[];
      final initGate = Completer<void>();
      final r = Reminders(
        initPlatform: () => initGate.future,
        deliver: (schedule, clearShown, show) async {
          deliveries.add(Delivery(schedule, clearShown, show));
        },
      );
      var done = 0;
      final calls = [
        r.follow(schedule(1), clearShown: true).then((_) => done++),
        r.follow(schedule(2), clearShown: false).then((_) => done++),
        r.follow(schedule(3), clearShown: false).then((_) => done++),
      ];
      await pump();
      expect(deliveries, isEmpty);
      expect(done, 0);
      expect(r.isReady, isFalse);

      initGate.complete();
      await start(r);
      await Future.wait(calls);

      expect(r.isReady, isTrue);
      expect(done, 3);
      expect(deliveries.length, 1);
      expect(deliveries.single.id, 3);
      // The earlier call asked to clear shown alerts; that must survive.
      expect(deliveries.single.clearShown, isTrue);
    });

    test('an alert to show survives a later call, unless that one clears',
        () async {
      for (final clears in [false, true]) {
        final deliveries = <Delivery>[];
        final r = Reminders(
          initPlatform: () async {},
          deliver: (schedule, clearShown, show) async {
            deliveries.add(Delivery(schedule, clearShown, show));
          },
        );
        final calls = [
          r.follow(schedule(1), show: ask),
          r.follow(schedule(2), clearShown: clears),
        ];
        await start(r);
        await Future.wait(calls);
        expect(deliveries.single.id, 2);
        expect(deliveries.single.show, clears ? isNull : same(ask));
        // And is shown only once.
        await r.follow(schedule(3), clearShown: false);
        expect(deliveries.last.show, isNull);
      }
    });

    test('a failed init leaves it not ready and calls complete quietly',
        () async {
      final printed = <String>[];
      await runZoned(() async {
        var delivered = false;
        final r = Reminders(
          initPlatform: () async => throw StateError('no plugin'),
          deliver: (_, __, ___) async => delivered = true,
        );
        final waiting = r.follow(schedule(1));
        await start(r);
        await waiting;
        await r.follow(schedule(2));
        expect(r.isReady, isFalse);
        expect(delivered, isFalse);
      }, zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => printed.add(line)));
      expect(printed.any((l) => l.contains('no plugin')), isTrue);
    });

    test('a failed clear is retried by the next call', () async {
      final printed = <String>[];
      await runZoned(() async {
        final seen = <bool>[];
        var fail = true;
        final r = Reminders(
          initPlatform: () async {},
          deliver: (_, clearShown, __) async {
            seen.add(clearShown);
            if (fail) {
              fail = false;
              throw StateError('cancel failed');
            }
          },
        );
        await start(r);
        await r.follow(schedule(1), clearShown: true);
        await r.follow(schedule(2), clearShown: false);
        await r.follow(schedule(3), clearShown: false);
        expect(seen, [true, true, false]);
      }, zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => printed.add(line)));
      expect(printed, isNotEmpty);
    });
  });

  group('Windows and Linux', () {
    const minute = Duration(minutes: 1);
    late FakePlugin plugin;
    late Reminders r;
    // Time the PC has slept: its clock moves, but no timer runs.
    late Duration slept;
    late DateTime Function() clock;
    final taps = <AlertTap>[];
    var opened = 0;

    Future<void> open(WidgetTester tester) async {
      slept = Duration.zero;
      final begun = tester.binding.clock.now();
      clock = () => t0.add(tester.binding.clock.now().difference(begun) + slept);
      taps.clear();
      opened = 0;
      plugin = FakePlugin(() => clock());
      r = Reminders(plugin: plugin, clock: () => clock());
      await r.init(
        onTap: taps.add,
        onAppleDelay: (_) => fail('not on Apple'),
        onAppleSnooze: (_, __) => fail('not on Apple'),
        onOpen: () => opened++,
      );
      expect(r.isReady, isTrue);
    }

    /// Stops the timers, which would otherwise fail the test.
    Future<void> close() => r.follow(AlertSchedule.empty);

    void respond(String actionId) => plugin.respond(NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: actionId,
          payload: actionId,
        ));

    List<(Duration, String, String)> shown() => [
          for (final s in plugin.shown)
            (s.at.difference(t0), s.title, s.body),
        ];

    testWidgets('confirming: warning, phase over and nudges, one at a time',
        (tester) async {
      await open(tester);
      final session = TimerSession.start(const TimerSettings(), clock());
      await r.follow(planAlerts(session, clock()));
      plugin.methods.clear();
      await tester.pump(minute * 41);
      expect(shown(), [
        (minute * 25, 'Standing soon', '5 min of sitting left.'),
        (minute * 30, 'Time to stand', "You've been sitting for 30 min."),
        (minute * 35, 'Time to stand', "You're 5 min over."),
        (minute * 40, 'Time to stand', "You're 10 min over."),
      ]);
      final tail =
          '${session.control}|${session.phaseEndsAt!.millisecondsSinceEpoch}';
      expect(plugin.shown.first.buttons,
          [('Delay 5 min', 'delay5|$tail'), ('Delay 10 min', 'delay10|$tail')]);
      for (final s in plugin.shown.skip(1)) {
        expect(s.buttons, [
          ('Switch', 'switch|$tail'),
          ('Skip', 'skip|$tail'),
          ('Pause', 'pause|$tail'),
        ]);
      }
      expect({for (final s in plugin.shown) s.id}, hasLength(1));
      final clear = Platform.isWindows ? 'cancelAll' : 'cancel';
      expect(plugin.methods,
          [for (var i = 0; i < 4; i++) ...[clear, 'show']]);
      await close();
    });

    testWidgets('automatic: goes on from phase to phase without a new schedule',
        (tester) async {
      await open(tester);
      final session = TimerSession.start(
          auto.copyWith(warningEnabled: false), clock());
      await r.follow(planAlerts(session, clock()));
      await tester.pump(minute * 91);
      expect(shown(), [
        (minute * 30, 'Time to stand', 'Standing for the next 30 min.'),
        (minute * 60, 'Time to sit', 'Sitting for the next 30 min.'),
        (minute * 90, 'Time to stand', 'Standing for the next 30 min.'),
      ]);
      expect(plugin.shown.first.buttons, isEmpty);
      await close();
    });

    for (final (settings, body) in [
      (const TimerSettings(), "You're 182 min over."),
      (auto, 'Standing for the next 30 min.'),
    ]) {
      testWidgets(
          'waking after 3 hours shows one alert, '
          'confirming: ${settings.confirmSwitches}', (tester) async {
        await open(tester);
        await r.follow(
            planAlerts(TimerSession.start(settings, clock()), clock()));
        await tester.pump(minute * 32);
        plugin.shown.clear();
        slept = const Duration(hours: 3);
        // Noticed within 15 seconds, well before the next alert.
        await tester.pump(const Duration(seconds: 15));
        expect([for (final s in plugin.shown) s.body], [body]);
        await tester.pump(minute);
        expect(plugin.shown, hasLength(1));
        await close();
      });
    }

    testWidgets('a clock moved back does not hold up the nudges',
        (tester) async {
      await open(tester);
      await r.follow(planAlerts(
          TimerSession.start(const TimerSettings(), clock()), clock()));
      await tester.pump(minute * 121);
      slept = -const Duration(hours: 1);
      await tester.pump(const Duration(seconds: 15));
      plugin.shown.clear();
      await tester.pump(minute * 10);
      expect([for (final s in plugin.shown) s.body],
          ["You're 35 min over.", "You're 40 min over."]);
      await close();
    });

    testWidgets('a timer that fires a moment early does not delay the alert',
        (tester) async {
      await open(tester);
      await r.follow(planAlerts(
          TimerSession.start(const TimerSettings(), clock()), clock()));
      final real = clock;
      var early = true;
      clock = () {
        final now = real();
        if (!early || now.isBefore(t0.add(minute * 25))) return now;
        early = false;
        return now.subtract(const Duration(microseconds: 1));
      };
      await tester.pump(minute * 26);
      expect(early, isFalse);
      expect(shown(), [(minute * 25, 'Standing soon', '5 min of sitting left.')]);
      await close();
    });

    testWidgets('an alert due while old ones are cleared is shown after that',
        (tester) async {
      await open(tester);
      const second = Duration(seconds: 1);
      final session = TimerSession.start(
          const TimerSettings(), t0.subtract(minute * 25 - second));
      plugin.cancelAllTakes = second * 2;
      final done = r.follow(planAlerts(session, clock()));
      await tester.pump();
      // Only that first clear is slow.
      plugin.cancelAllTakes = Duration.zero;
      await tester.pump(second * 2);
      await done;
      await tester.pump(second);
      expect(shown(), [(second * 2, 'Standing soon', '5 min of sitting left.')]);
      await close();
    });

    testWidgets('reopening over: nothing for the past, then on the grid',
        (tester) async {
      await open(tester);
      final session =
          TimerSession.start(const TimerSettings(), t0.subtract(minute * 42));
      plugin.methods.clear();
      await r.follow(planAlerts(session, clock()), clearShown: false);
      await tester.pump(minute * 2);
      expect(plugin.methods, isEmpty);
      await tester.pump(minute * 2);
      expect(shown(), [(minute * 3, 'Time to stand', "You're 15 min over.")]);
      await close();
    });

    testWidgets('an empty schedule clears and stops', (tester) async {
      await open(tester);
      await r.follow(planAlerts(
          TimerSession.start(const TimerSettings(), clock()), clock()));
      plugin.methods.clear();
      await r.follow(AlertSchedule.empty);
      await tester.pump(minute * 60);
      expect(plugin.methods, ['cancelAll']);
    });

    testWidgets('a button reaches onTap, anything else opens the window',
        (tester) async {
      await open(tester);
      final session = TimerSession.start(const TimerSettings(), clock());
      await r.follow(planAlerts(session, clock()));
      await tester.pump(minute * 31);
      for (final (_, id) in plugin.shown.last.buttons) {
        respond(id);
      }
      expect([for (final t in taps) t.action],
          [AlertAction.switchPhase, AlertAction.skip, AlertAction.pause]);
      for (final t in taps) {
        expect((t.control, t.at), (session.control, clock()));
        expect(t.phaseEndMs, session.phaseEndsAt!.millisecondsSinceEpoch);
      }
      expect(opened, 0);
      respond('');
      respond('delay5:123');
      expect(opened, 2);
      expect(taps, hasLength(3));
      await close();
    });

    testWidgets('Skip on an alert asks for the walk at once, then nudges',
        (tester) async {
      await open(tester);
      final controller = TimerController(
          store: MemoryTimerStore(), reminders: r, clock: clock);
      await r.follow(AlertSchedule.empty);
      controller.updateSettings(
          const TimerSettings(walkEnabled: true, walkFrequency: 1));
      controller.start();
      await tester.pump(minute * 32);
      plugin.shown.clear();
      controller.tap(AlertTap.decode(
          'skip|${controller.session!.control}|'
          '${controller.session!.phaseEndsAt!.millisecondsSinceEpoch}',
          clock())!);
      await tester.pump(minute * 4);
      expect(shown(), [
        (minute * 32, 'Time to walk', "You've been sitting for 32 min."),
        (minute * 35, 'Time to walk', "You're 5 min over."),
      ]);
      controller.stop();
      await tester.pump();
      controller.dispose();
    });
  });
}
