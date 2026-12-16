import 'package:Uptime/main.dart';
import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/reminder_plan.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSink implements ReminderSink {
  final calls = <List<Reminder>>[];
  final clearFlags = <bool>[];

  @override
  Future<void> replaceAll(List<Reminder> reminders,
      {bool clearShown = true}) async {
    calls.add(reminders);
    clearFlags.add(clearShown);
  }
}

void main() {
  late DateTime now;
  late MemoryTimerStore store;
  late TimerController controller;
  late FakeSink sink;
  Reminders screenReminders = Reminders();

  setUp(() {
    now = DateTime.utc(2026, 1, 1, 9);
    store = MemoryTimerStore();
  });

  Future<void> open(WidgetTester tester) async {
    sink = FakeSink();
    controller =
        TimerController(store: store, reminders: sink, clock: () => now);
    await tester.runAsync(controller.load);
    await tester.pumpWidget(MaterialApp(
      home: UptimeScreen(
        controller: controller,
        reminders: screenReminders,
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
      ),
    ));
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final finder = find.text(label);
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump();
  }

  testWidgets('Start shows the sit phase with 30:00', (tester) async {
    await open(tester);
    await tap(tester, 'Start');
    await tester.pump();
    expect(find.text('Current Phase: Sit'), findsOneWidget);
    expect(find.text('30:00'), findsOneWidget);
    await close(tester);
  });

  testWidgets('custom add time keeps at most three digits', (tester) async {
    await open(tester);
    await tap(tester, 'Start');
    await tester.pump();
    await tap(tester, 'Custom');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '120000000000');
    await tap(tester, 'OK');
    await tester.pumpAndSettle();
    expect(controller.remaining, const Duration(minutes: 150));
    await close(tester);
  });

  testWidgets('add, skip, pause, resume and stop', (tester) async {
    await open(tester);
    await tap(tester, 'Start');
    await tester.pump();

    await tap(tester, 'Add 5 min');
    expect(find.text('35:00'), findsOneWidget);

    await tap(tester, 'Skip Phase');
    expect(find.text('Current Phase: Stand'), findsOneWidget);
    expect(find.text('30:00'), findsOneWidget);

    await tap(tester, 'Pause');
    expect(find.text('Resume'), findsOneWidget);
    now = now.add(const Duration(minutes: 10));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('30:00'), findsOneWidget);

    await tap(tester, 'Resume');
    expect(find.text('Pause'), findsOneWidget);
    expect(find.text('30:00'), findsOneWidget);

    await tap(tester, 'Stop');
    expect(find.text('Start'), findsOneWidget);
    await close(tester);
  });

  testWidgets('the countdown follows the clock', (tester) async {
    await open(tester);
    await tap(tester, 'Start');
    await tester.pump();
    now = now.add(const Duration(seconds: 90));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('28:30'), findsOneWidget);
    await close(tester);
  });

  testWidgets('opens on a stored running session', (tester) async {
    await store.saveSession(TimerSession.start(
            const TimerSettings(), now.subtract(const Duration(minutes: 10)))
        .skip(now.subtract(const Duration(minutes: 5))));
    await open(tester);
    expect(find.text('Current Phase: Stand'), findsOneWidget);
    expect(find.text('25:00'), findsOneWidget);
    await close(tester);
  });

  testWidgets('walk off with a saved Walk start phase builds and shows Sit',
      (tester) async {
    await store.saveSettings(const TimerSettings(startPhase: Phase.walk));
    await open(tester);
    expect(tester.takeException(), isNull);
    expect(
        tester
            .widget<DropdownButton<Phase>>(find.byType(DropdownButton<Phase>))
            .value,
        Phase.sit);
    await close(tester);
  });

  testWidgets('out-of-range saved numbers do not break the setup screen',
      (tester) async {
    await store.saveSettings(const TimerSettings(
        sitMinutes: 500, walkEnabled: true, walkFrequency: 40, warningTime: 99));
    await open(tester);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('Add buttons use the session unit', (tester) async {
    await store.saveSession(TimerSession.start(
        const TimerSettings(useSeconds: true), now));
    await open(tester);
    expect(find.text('Add 5 sec'), findsOneWidget);
    expect(find.text('00:30'), findsOneWidget);
    await tap(tester, 'Add 5 sec');
    expect(find.text('00:35'), findsOneWidget);
    await close(tester);
  });

  group('resume', () {
    late bool notification;

    Future<void> openWithRunning(WidgetTester tester) async {
      notification = false;
      screenReminders = Reminders(
        initPlatform: () async {},
        deliver: (_, __, ___) async {},
        readPermissions: () async =>
            (notification: notification, exactAlarm: false),
      );
      await screenReminders.init(onSnooze: (_, __) {}, onOpen: () {});
      await screenReminders.replaceAll(const []);
      await store.saveSession(TimerSession.start(const TimerSettings(), now));
      await open(tester);
      sink.calls.clear();
      sink.clearFlags.clear();
    }

    Future<void> resume(WidgetTester tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
    }

    tearDown(() => screenReminders = Reminders());

    testWidgets('a permission change plans the reminders again',
        (tester) async {
      await openWithRunning(tester);
      final before = controller.session!.lastControlAt;
      notification = true;
      await resume(tester);
      expect(sink.calls, hasLength(1));
      expect(sink.clearFlags, [false]);
      expect(controller.session!.lastControlAt, before);
      await close(tester);
    });

    testWidgets('no change means no reminder update', (tester) async {
      await openWithRunning(tester);
      await resume(tester);
      expect(sink.calls, isEmpty);
      await close(tester);
    });
  });

  test('a snooze uses the running session\'s own unit', () async {
    await store.saveSession(TimerSession.start(
        const TimerSettings(useSeconds: true), now));
    controller = TimerController(
        store: store, reminders: FakeSink(), clock: () => now);
    await controller.load();
    final end = controller.session!.phaseEndsAt!.millisecondsSinceEpoch;
    snoozeRunningSession(controller, 5, end);
    expect(controller.remaining, const Duration(seconds: 30 * 1 + 5));
    controller.dispose();
  });

  test('a snooze without a session does nothing', () async {
    controller = TimerController(
        store: store, reminders: FakeSink(), clock: () => now);
    await controller.load();
    snoozeRunningSession(controller, 5, 123);
    expect(controller.session, isNull);
    controller.dispose();
  });
}
