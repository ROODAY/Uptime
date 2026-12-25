import 'dart:async';

import 'package:Uptime/exact_alarm.dart';
import 'package:Uptime/main.dart';
import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSink implements ReminderSink {
  @override
  Future<void> follow(AlertSchedule schedule,
      {bool clearShown = true, Alert? show}) async {}
}

const _permissionChannel = MethodChannel('flutter.baseflow.com/permissions/methods');
const _timerChannel = MethodChannel('com.rooday.uptime/timer');

const _title = 'Reminders on time';
const _setting = 'Alarms & reminders';
const _text =
    'Android can hold reminders back to save battery. Allow alarms for Uptime so they come on time. You can change this later in Settings.';

void main() {
  late DateTime now;
  late MemoryTimerStore store;
  late TimerController controller;
  late bool granted;
  late int opened;
  late bool notificationsGranted;
  late ExactAlarm exactAlarm;

  ExactAlarm make({bool supported = true, bool hasSetting = true}) =>
      ExactAlarm(
        supported: supported,
        hasSetting: () async => hasSetting,
        isGranted: () async => granted,
        openSettings: () async => opened++,
      );

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    now = DateTime.utc(2026, 1, 1, 9);
    store = MemoryTimerStore();
    granted = false;
    opened = 0;
    notificationsGranted = true;
    exactAlarm = make();
    // The notification request, answered as granted or denied.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_permissionChannel, (call) async {
      if (call.method == 'requestPermissions') {
        return {17: notificationsGranted ? 1 : 0};
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_permissionChannel, null);
  });

  Future<void> open(WidgetTester tester, {ExactAlarm? alarm}) async {
    controller = TimerController(
        store: store, reminders: FakeSink(), clock: () => now);
    await tester.runAsync(controller.load);
    await tester.pumpWidget(MaterialApp(
      home: UptimeScreen(
        controller: controller,
        reminders: Reminders(),
        exactAlarm: alarm ?? exactAlarm,
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
      ),
    ));
    await tester.pump();
    await tester.pump();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final finder = find.text(label);
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(finder, 100,
          scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pump();
    await tester.pump();
  }

  group('ExactAlarm', () {
    test('explains once: supported, not granted, never explained', () async {
      expect(await make().shouldExplain(), isTrue);
    });

    test('does not explain when granted', () async {
      granted = true;
      expect(await make().shouldExplain(), isFalse);
    });

    test('does not explain off Android', () async {
      expect(await make(supported: false).shouldExplain(), isFalse);
    });

    test('does not explain again once marked, even in a new instance',
        () async {
      final first = make();
      expect(await first.shouldExplain(), isTrue);
      await first.markExplained();
      expect(await first.shouldExplain(), isFalse);
      expect(await make().shouldExplain(), isFalse);
      expect((await SharedPreferences.getInstance())
          .getBool('exact_alarm_explained'), isTrue);
    });

    test('two quick questions get one yes', () async {
      final a = make();
      final answers =
          await Future.wait<bool>([a.shouldExplain(), a.shouldExplain()]);
      expect(answers.where((x) => x), hasLength(1));
    });

    test('a failing check says no instead of throwing', () async {
      final a = ExactAlarm(
          supported: true,
          isGranted: () async => throw StateError('plugin'),
          openSettings: () async {});
      expect(await a.shouldExplain(), isFalse);
    });
  });

  group('on Start', () {
    testWidgets('explains once across two Starts', (tester) async {
      await open(tester);
      await tap(tester, 'Start');
      expect(find.text(_title), findsOneWidget);
      expect(find.text(_text), findsOneWidget);
      await tap(tester, 'Not now');
      expect(find.text(_title), findsNothing);
      await tap(tester, 'Stop');
      await tester.pumpAndSettle();
      await tap(tester, 'Start');
      expect(find.text(_title), findsNothing);
      expect(controller.session, isNotNull);
      await close(tester);
    });

    testWidgets('is not shown when granted', (tester) async {
      granted = true;
      await open(tester);
      await tap(tester, 'Start');
      expect(find.text(_title), findsNothing);
      expect(controller.session, isNotNull);
      await close(tester);
    });

    testWidgets('the timer runs while the dialog is open', (tester) async {
      await open(tester);
      await tap(tester, 'Start');
      expect(find.text(_title), findsOneWidget);
      expect(controller.session, isNotNull);
      await close(tester);
    });

    testWidgets('Not now opens nothing', (tester) async {
      await open(tester);
      await tap(tester, 'Start');
      await tap(tester, 'Not now');
      expect(opened, 0);
      await close(tester);
    });

    testWidgets('Open settings opens the setting', (tester) async {
      await open(tester);
      await tap(tester, 'Start');
      await tap(tester, 'Open settings');
      expect(opened, 1);
      expect(find.text(_title), findsNothing);
      await close(tester);
    });

    testWidgets('marked explained when shown, even if dismissed outside it',
        (tester) async {
      await open(tester);
      await tap(tester, 'Start');
      await tester.tapAt(const Offset(2, 2));
      await tester.pump();
      await tester.pump();
      expect(find.text(_title), findsNothing);
      expect(opened, 0);
      expect(await exactAlarm.shouldExplain(), isFalse);
      await close(tester);
    });

    testWidgets('waits for the notification dialog to close', (tester) async {
      await open(tester);
      // Denied from Start on, not when the app opened.
      notificationsGranted = false;
      await tap(tester, 'Start');
      expect(find.text('Notification Permission Required'), findsOneWidget);
      expect(find.text(_title), findsNothing);
      expect(controller.session, isNotNull);
      await tap(tester, 'OK');
      await tester.pump();
      expect(find.text('Notification Permission Required'), findsNothing);
      expect(find.text(_title), findsOneWidget);
      await close(tester);
    });

    testWidgets('a failing check never stops the timer', (tester) async {
      final broken = ExactAlarm(
          supported: true,
          isGranted: () async => throw StateError('plugin'),
          openSettings: () async {});
      await open(tester, alarm: broken);
      await tap(tester, 'Start');
      expect(controller.session, isNotNull);
      expect(find.text(_title), findsNothing);
      await close(tester);
    });

    testWidgets('a failing open never throws', (tester) async {
      final broken = ExactAlarm(
          supported: true,
          isGranted: () async => false,
          openSettings: () async => throw StateError('plugin'));
      await open(tester, alarm: broken);
      await tap(tester, 'Start');
      await tap(tester, 'Open settings');
      expect(tester.takeException(), isNull);
      expect(controller.session, isNotNull);
      await close(tester);
    });

    testWidgets('a permission channel that throws never stops Start',
        (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_permissionChannel,
              (call) async => throw PlatformException(code: 'broken'));
      await open(tester);
      await tap(tester, 'Start');
      expect(tester.takeException(), isNull);
      expect(controller.session, isNotNull);
      await close(tester);
    });

    testWidgets('shows nothing off Android', (tester) async {
      await open(tester, alarm: make(supported: false));
      await tap(tester, 'Start');
      expect(find.text(_title), findsNothing);
      expect(controller.session, isNotNull);
      await close(tester);
    });
  });

  group('on opening', () {
    testWidgets('explains when a timer is already running', (tester) async {
      await store.saveSession(TimerSession.start(const TimerSettings(), now));
      await open(tester);
      expect(find.text(_title), findsOneWidget);
      await close(tester);
    });

    testWidgets('explains for a paused timer too', (tester) async {
      await store.saveSession(
          TimerSession.start(const TimerSettings(), now).pause(now));
      await open(tester);
      expect(find.text(_title), findsOneWidget);
      await close(tester);
    });

    testWidgets('does not explain without a timer', (tester) async {
      await open(tester);
      expect(find.text(_title), findsNothing);
      await close(tester);
    });

    testWidgets('does not explain a running timer when granted',
        (tester) async {
      granted = true;
      await store.saveSession(TimerSession.start(const TimerSettings(), now));
      await open(tester);
      expect(find.text(_title), findsNothing);
      await close(tester);
    });

    testWidgets('Stop and Start while the notification request is pending',
        (tester) async {
      // As the plugin does: a second request fails while one is pending.
      final answer = Completer<Map<int, int>>();
      var requests = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_permissionChannel, (call) async {
        if (call.method != 'requestPermissions') return null;
        if (requests++ > 0) {
          throw PlatformException(code: 'already running');
        }
        return answer.future;
      });
      await store.saveSession(TimerSession.start(const TimerSettings(), now));
      await open(tester);
      expect(find.text(_title), findsNothing);
      await tap(tester, 'Stop');
      expect(controller.session, isNull);
      await tap(tester, 'Start');
      expect(requests, 2);
      expect(controller.session, isNotNull);
      expect(find.text(_title), findsOneWidget);
      await tap(tester, 'Not now');
      answer.complete({17: 1});
      await tester.pumpAndSettle();
      expect(find.text(_title), findsNothing);
      expect(tester.takeException(), isNull);
      expect(controller.session, isNotNull);
      await close(tester);
    });

    testWidgets('returning to the app does not explain again',
        (tester) async {
      await store.saveSession(TimerSession.start(const TimerSettings(), now));
      await open(tester);
      await tap(tester, 'Not now');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(find.text(_title), findsNothing);
      await close(tester);
    });
  });

  group('Settings', () {
    Future<void> openSettings(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.settings));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Privacy policy'), 100,
          scrollable: find.byType(Scrollable).first);
    }

    testWidgets('shows Not allowed, opens the setting, and refreshes on return',
        (tester) async {
      SharedPreferences.setMockInitialValues({'exact_alarm_explained': true});
      await open(tester);
      await openSettings(tester);
      expect(find.text('Permissions'), findsOneWidget);
      expect(find.text(_setting), findsOneWidget);
      expect(find.text('Not allowed: reminders may be late'), findsOneWidget);
      await tester.tap(find.text(_setting));
      await tester.pump();
      expect(opened, 1);
      granted = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(find.text('Allowed: reminders come on time'), findsOneWidget);
      expect(find.text('Not allowed: reminders may be late'), findsNothing);
      await close(tester);
    });

    testWidgets('shows Allowed when granted', (tester) async {
      granted = true;
      await open(tester);
      await openSettings(tester);
      expect(find.text('Allowed: reminders come on time'), findsOneWidget);
      await close(tester);
    });

    testWidgets('tapping it while allowed opens the setting', (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(_permissionChannel, (call) async {
        if (call.method == 'checkPermissionStatus') return 1;
        return {for (final p in call.arguments as List) p as int: 1};
      });
      messenger.setMockMethodCallHandler(_timerChannel, (call) async {
        calls.add(call.method);
        return call.method == 'hasExactAlarmSetting' ? true : null;
      });
      addTearDown(
          () => messenger.setMockMethodCallHandler(_timerChannel, null));
      // The real one, down to the channels.
      await open(tester, alarm: ExactAlarm(supported: true));
      await openSettings(tester);
      expect(find.text('Allowed: reminders come on time'), findsOneWidget);
      calls.clear();
      await tester.tap(find.text(_setting));
      await tester.pump();
      expect(calls, ['openExactAlarmSetting']);
      await close(tester);
    });

    testWidgets('is absent where Android has no such setting',
        (tester) async {
      granted = true;
      await open(tester, alarm: make(hasSetting: false));
      await openSettings(tester);
      expect(find.text('Permissions'), findsNothing);
      expect(find.text(_setting), findsNothing);
      await close(tester);
    });

    testWidgets('is absent off Android', (tester) async {
      await open(tester, alarm: make(supported: false));
      await openSettings(tester);
      expect(find.text('Permissions'), findsNothing);
      expect(find.text(_setting), findsNothing);
      await close(tester);
    });
  });
}
