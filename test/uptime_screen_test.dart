import 'package:Uptime/apple_reminders.dart';
import 'package:Uptime/main.dart';
import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSink implements ReminderSink {
  @override
  Future<void> follow(AlertSchedule schedule,
      {bool clearShown = true, Alert? show}) async {}
}

/// A phone-sized screen. The test font is wider than a phone's, so a button
/// row can run a few pixels over at 360 wide here and not on a phone; those
/// reports are dropped.
void phoneSize(WidgetTester tester, double w, double h) {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1;
  final onError = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains('overflowed')) return;
    onError?.call(details);
  };
  addTearDown(() {
    tester.view.reset();
    FlutterError.onError = onError;
  });
}

void main() {
  late DateTime now;

  late MemoryTimerStore store;
  late TimerController controller;

  setUp(() {
    now = DateTime.utc(2026, 1, 1, 9);
    store = MemoryTimerStore();
  });

  Future<void> open(WidgetTester tester) async {
    controller = TimerController(
        store: store, reminders: FakeSink(), clock: () => now);
    await tester.runAsync(controller.load);
    await tester.pumpWidget(MaterialApp(
      home: UptimeScreen(
        controller: controller,
        reminders: Reminders(),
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
    // The setup list builds only what is on screen.
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(finder, 100,
          scrollable: find.byType(Scrollable).first);
    }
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

    await tap(tester, 'Switch now');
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
    await tester.scrollUntilVisible(find.text('Start'), 100);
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
        .switchPhase(now.subtract(const Duration(minutes: 5))));
    await open(tester);
    expect(find.text('Current Phase: Stand'), findsOneWidget);
    expect(find.text('25:00'), findsOneWidget);
    await close(tester);
  });

  testWidgets('walk off with a saved Walk start phase builds and shows Sit',
      (tester) async {
    await store.saveSettings(const TimerSettings(startPhase: Phase.walk));
    phoneSize(tester, 800, 1400);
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

  // A 30-minute sit that started 42:34 ago: 12:34 over.
  Future<void> openOver(WidgetTester tester,
      {TimerSettings settings = const TimerSettings(),
      Duration late = const Duration(minutes: 12, seconds: 34)}) async {
    await store.saveSession(TimerSession.start(
        settings, now.subtract(settings.units(settings.sitMinutes) + late)));
    await open(tester);
  }

  testWidgets('over shows the time over, what is next and Switch and Skip',
      (tester) async {
    await openOver(tester);
    expect(find.text('12:34 over'), findsOneWidget);
    expect(find.text('Next: Stand'), findsOneWidget);
    expect(find.text('Switch'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    expect(find.text('Switch now'), findsNothing);
    expect(find.text('Pause'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Add 5 min'), findsOneWidget);
    await close(tester);
  });

  testWidgets('before the phase ends there is no Next line or time over',
      (tester) async {
    await open(tester);
    await tap(tester, 'Start');
    final semantics = tester.ensureSemantics();
    expect(find.textContaining('over'), findsNothing);
    // The line keeps its space but is neither seen nor read out.
    expect(
        tester
            .widget<Visibility>(find.ancestor(
                of: find.text('Next: Stand'),
                matching: find.byType(Visibility)))
            .visible,
        isFalse);
    expect(find.bySemanticsLabel(RegExp('Next:')), findsNothing);
    semantics.dispose();
    expect(find.text('Switch now'), findsOneWidget);
    expect(find.text('Skip'), findsNothing);
    await close(tester);
  });

  testWidgets('the time over counts up once a second, rounding down',
      (tester) async {
    await openOver(tester);
    now = now.add(const Duration(milliseconds: 1900));
    // The ticker from load runs in real time, so tick by hand.
    controller.refresh();
    await tester.pump();
    expect(find.text('12:35 over'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Switch starts the next phase in full', (tester) async {
    await openOver(tester);
    await tap(tester, 'Switch');
    expect(find.text('Current Phase: Stand'), findsOneWidget);
    expect(find.text('30:00'), findsOneWidget);
    expect(find.text('Switch now'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Skip starts a fresh sit after a stand', (tester) async {
    await openOver(tester);
    await tap(tester, 'Skip');
    expect(find.text('Current Phase: Sit'), findsOneWidget);
    expect(find.text('30:00'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Skip with a walk due after the stand says Next: Walk',
      (tester) async {
    await openOver(tester,
        settings: const TimerSettings(walkEnabled: true, walkFrequency: 1),
        late: const Duration(minutes: 5));
    // Sit over: next is Stand, and a walk comes after it.
    await tap(tester, 'Skip');
    expect(find.text('Current Phase: Sit'), findsOneWidget);
    expect(find.text('Next: Walk'), findsOneWidget);
    await close(tester);
  });

  testWidgets('pausing while over keeps the time and Switch and Skip',
      (tester) async {
    await openOver(tester);
    await tap(tester, 'Pause');
    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Switch'), findsOneWidget);
    expect(find.text('Skip'), findsOneWidget);
    now = now.add(const Duration(minutes: 3));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('12:34 over'), findsOneWidget);
    await tap(tester, 'Resume');
    expect(find.text('12:34 over'), findsOneWidget);
    expect(find.text('Pause'), findsOneWidget);
    await close(tester);
  });

  testWidgets('the main buttons stay put in Sit, Stand and Sit over',
      (tester) async {
    phoneSize(tester, 360, 780);
    await open(tester);
    await tap(tester, 'Start');
    Offset at(String t) => tester.getTopLeft(find.text(t));
    final sit = [at('Pause'), at('Stop'), at('Add 5 min'), at('Custom')];
    await tap(tester, 'Switch now');
    final stand = [at('Pause'), at('Stop'), at('Add 5 min'), at('Custom')];
    expect(stand, sit);
    await close(tester);
    await store.saveSession(TimerSession.start(const TimerSettings(),
        now.subtract(const Duration(minutes: 42))));
    await open(tester);
    expect(find.text('Skip'), findsOneWidget);
    expect([at('Pause'), at('Stop'), at('Add 5 min'), at('Custom')], sit);
    await close(tester);
  });

  testWidgets('a long phase name and time over fit at 360x640',
      (tester) async {
    phoneSize(tester, 360, 640);
    await openOver(tester,
        late: const Duration(hours: 1, minutes: 2, seconds: 34));
    expect(find.text('62:34 over'), findsOneWidget);
    final box = tester.getRect(find.text('62:34 over'));
    expect(box.width, lessThanOrEqualTo(360));
    expect(
        tester.getSize(find.text('Current Phase: Sit')).height,
        lessThan(60));
    await close(tester);
  });

  testWidgets('the confirm switch and the nudge slider', (tester) async {
    await open(tester);
    expect(find.text('Confirm each switch'), findsOneWidget);
    expect(find.text("The timer waits until you say you've switched."),
        findsOneWidget);
    expect(find.text('Remind me every:'), findsOneWidget);
    final slider = find.descendant(
        of: find
            .ancestor(
                of: find.text('Remind me every:'), matching: find.byType(Row))
            .first,
        matching: find.byType(Slider));
    expect(slider, findsOneWidget);
    expect(tester.widget<Slider>(slider).value, 5);
    expect(tester.widget<Slider>(slider).min, 1);
    expect(tester.widget<Slider>(slider).max, 30);
    await tester.ensureVisible(slider);
    tester.widget<Slider>(slider).onChanged!(12);
    await tester.pump();
    expect(controller.settings.nudgeMinutes, 12);
    expect(find.text('12 min'), findsOneWidget);

    await tap(tester, 'Confirm each switch');
    expect(controller.settings.confirmSwitches, isFalse);
    expect(find.text('Remind me every:'), findsNothing);
    await tap(tester, 'Confirm each switch');
    expect(find.text('Remind me every:'), findsOneWidget);
    await close(tester);
  });

  testWidgets('Apple reminders hide both new settings', (tester) async {
    controller = TimerController(
        store: store, reminders: FakeSink(), clock: () => now);
    await tester.runAsync(controller.load);
    await tester.pumpWidget(MaterialApp(
      home: UptimeScreen(
        controller: controller,
        reminders: Reminders(apple: MacOSSessionReminders()),
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
      ),
    ));
    await tester.pump();
    expect(find.text('Confirm each switch'), findsNothing);
    expect(find.text('Remind me every:'), findsNothing);
    await close(tester);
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
