import 'dart:async';
import 'dart:convert';

import 'package:Uptime/apple_reminders.dart';
import 'package:Uptime/apple_timer_stores.dart';
import 'package:Uptime/ios_notifications.dart';
import 'package:Uptime/ios_timer_state.dart';
import 'package:Uptime/main.dart';
import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const channel = MethodChannel('dexterous.com/flutter/local_notifications');

class FailingIOSStore extends IOSTimerStore {
  FailingIOSStore({this.settings = false, this.session = false});

  bool settings;
  bool session;

  @override
  Future<void> saveSettings(TimerSettings value) async {
    if (settings) throw Exception('disk full');
    return super.saveSettings(value);
  }

  @override
  Future<void> saveSession(TimerSession? value) async {
    if (session) throw Exception('disk full');
    return super.saveSession(value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late DateTime now;
  late bool enabled;
  late bool failInit;
  Completer<bool?>? prompt;
  Map<String, Object?>? launch;
  late Reminders reminders;
  late TimerController controller;

  const minute = Duration(minutes: 1);
  const walks = TimerSettings(
      sitMinutes: 45, standMinutes: 15, walkEnabled: true, walkFrequency: 2);

  List<MethodCall> of(String method) =>
      calls.where((c) => c.method == method).toList();
  List<String> titles(String method) =>
      [for (final c in of(method)) c.arguments['title'] as String];
  DateTime timeOf(MethodCall call) =>
      DateTime.parse(call.arguments['scheduledDateTimeISO8601']);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    enabled = true;
    failInit = false;
    prompt = null;
    launch = null;
    // IOSReminders compares with the real time, so the fake clock starts there.
    now = DateTime.fromMillisecondsSinceEpoch(
        DateTime.now().millisecondsSinceEpoch,
        isUtc: true);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'initialize':
          if (failInit) throw PlatformException(code: 'no');
          return false; // What Apple answers when it isn't asked to prompt.
        case 'requestPermissions':
          return prompt?.future;
        case 'checkPermissions':
          return {'isEnabled': enabled};
        case 'getNotificationAppLaunchDetails':
          return launch;
        case 'zonedSchedule':
          if (!enabled) throw PlatformException(code: 'Error 1');
      }
      return null;
    });
  });

  tearDown(() {
    controller.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> settle() async {
    await pumpEventQueue();
    await controller.idle;
  }

  /// Opens the app the way main() does.
  Future<void> open(AppleReminders apple, [TimerStore? store]) async {
    reminders = Reminders(apple: apple);
    controller = TimerController(
      store: store ?? apple.store,
      reminders: reminders,
      follower: apple,
      clock: () => now,
    );
    await controller.load();
    await reminders.init(
      onTap: (_) => fail('Apple alerts have no taps'),
      onAppleDelay: (amount) => snoozeRunningSession(controller, amount, null),
      onAppleSnooze: (amount, phaseEndMs) =>
          snoozeRunningSession(controller, amount, phaseEndMs),
      onOpen: () {},
    );
    await settle();
  }

  Future<void> openMacOS() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    return open(MacOSSessionReminders(clock: () => now));
  }

  Future<void> openIOS([TimerStore? store]) {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    IOSFlutterLocalNotificationsPlugin.registerWith();
    return open(IOSSessionReminders(clock: () => now), store);
  }

  Future<void> start([TimerSettings settings = const TimerSettings()]) async {
    controller.updateSettings(settings);
    controller.start();
    await settle();
  }

  Future<void> pass(Duration by) async {
    now = now.add(by);
    controller.refresh();
    await settle();
  }

  /// Taps Delay 5 on a notification with [payload].
  Future<void> delay(String? payload) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
          MethodCall('didReceiveNotificationResponse', {
        'notificationId': 0,
        'actionId': 'delay5',
        'payload': payload,
        'notificationResponseType':
            NotificationResponseType.selectedNotificationAction.index,
      })),
      (_) {},
    );
    await settle();
  }

  Future<void> showScreen(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: UptimeScreen(
        controller: controller,
        reminders: reminders,
        themeMode: ThemeMode.system,
        onThemeModeChanged: (_) {},
      ),
    ));
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    // The setup list builds only what is on screen.
    if (find.text(label).evaluate().isEmpty) {
      await tester.scrollUntilVisible(find.text(label), 100,
          scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }

  for (final (name, openApp) in [('macOS', openMacOS), ('iOS', openIOS)]) {
    group(name, () {
      test('is ready although initialize returns false and the prompt hangs',
          () async {
        prompt = Completer();
        await openApp();
        expect(reminders.isReady, isTrue);
        final setup = of('initialize').single.arguments;
        expect(setup['requestAlertPermission'], isFalse);
        expect(of('requestPermissions'), hasLength(1));
        expect(await reminders.appleProblem(), isNull);
      });

      test('says where to enable notifications, or that setup failed',
          () async {
        enabled = false;
        await openApp();
        expect(await reminders.appleProblem(), contains('Settings'));
        controller.dispose();
        failInit = true;
        await openApp();
        expect(await reminders.appleProblem(),
            'Could not initialize notifications.');
      });

      test('the test notification is shown; macOS clears the last one first',
          () async {
        await openApp();
        calls.clear();
        expect(await reminders.showTest(), isTrue);
        expect(calls.map((c) => c.method),
            [if (name == 'macOS') 'cancel', 'show']);
        expect(calls.last.arguments['id'], 999);
      });

      test('a phase no longer than the warning warns at once', () async {
        await openApp();
        await start(const TimerSettings(sitMinutes: 5, warningTime: 5));
        expect(titles('show'), ['Phase ending soon']);
      });

      test('keeps running past 8 hours without a stopped alert', () async {
        await openApp();
        await start();
        await pass(const Duration(hours: 9, minutes: 10));
        final left = minute * (name == 'macOS' ? 30 : 20);
        expect(controller.remaining, left);
        controller.addTime(minute);
        await settle();
        expect(controller.remaining, left + minute);
        expect([...titles('show'), ...titles('zonedSchedule')],
            isNot(contains('Uptime has stopped')));
      });

      testWidgets('Start works without permission and shows the message',
          (tester) async {
        enabled = false;
        await tester.runAsync(openApp);
        await showScreen(tester);
        expect(find.byType(SnackBar), findsNothing);
        await tap(tester, 'Start');
        expect(find.text('Current Phase: Sit'), findsOneWidget);
        expect(
            find.text(name == 'macOS'
                ? 'Enable Uptime in System Settings → Notifications for reminders.'
                : 'Enable notifications for Uptime in Settings for reminders.'),
            findsOneWidget);
        controller.stop();
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('the Test Notification button checks permission first',
          (tester) async {
        enabled = false;
        await tester.runAsync(openApp);
        await showScreen(tester);
        await tap(tester, 'Developer Mode');
        await tap(tester, 'Test Notification');
        expect(of('show'), isEmpty);
        expect(find.textContaining('Settings'), findsOneWidget);
        enabled = true;
        await tap(tester, 'Test Notification');
        expect(titles('show'), ['Test Notification']);
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      });
    });
  }

  group('macOS', () {
    String payload() =>
        of('show').lastWhere((c) => c.arguments['id'] == 0).arguments['payload'];

    test('one warning per phase, then a switch alert after clearing 0 and 1',
        () async {
      await openMacOS();
      await start();
      calls.clear();
      await pass(minute * 24);
      expect(calls, isEmpty);
      await pass(minute);
      await pass(minute);
      expect(titles('show'), ['Phase ending soon']);
      calls.clear();
      await pass(minute * 4);
      expect(calls.map((c) => c.method), ['cancel', 'cancel', 'show']);
      expect(of('cancel').map((c) => c.arguments), [0, 1]);
      expect(calls.last.arguments['body'], "It's time to Stand!");
      await pass(minute * 25);
      expect(titles('show'), ['Phase switched', 'Phase ending soon']);
    });

    test('a phase no longer than the warning warns after its switch alert',
        () async {
      await openMacOS();
      await start(const TimerSettings(standMinutes: 5));
      await pass(minute * 25);
      calls.clear();
      await pass(minute * 5);
      expect(titles('show'), ['Phase switched', 'Phase ending soon']);
    });

    test('no warning when warnings are off', () async {
      await openMacOS();
      await start(const TimerSettings(warningEnabled: false));
      await pass(minute * 26);
      expect(of('show'), isEmpty);
    });

    for (final wake in [59, 70]) {
      test('asleep from minute 25 to $wake: one phase on, in full, one alert',
          () async {
        await openMacOS();
        await start();
        await pass(minute * 25);
        calls.clear();
        now = now.add(minute * (wake - 25));
        // Reading it first changes nothing.
        for (var i = 0; i < 2; i++) {
          expect(controller.session!.phase, Phase.stand);
          expect(controller.remaining, minute * 30);
        }
        await pass(Duration.zero);
        await pass(const Duration(seconds: 1));
        expect(controller.session!.phase, Phase.stand);
        expect(controller.remaining, const Duration(minutes: 29, seconds: 59));
        expect(titles('show'), ['Phase switched']);
        expect(of('show').single.arguments['body'], "It's time to Stand!");
      });
    }

    test('phases ended by a late tick alert once each and lose no more than that',
        () async {
      await openMacOS();
      await start(const TimerSettings(warningEnabled: false));
      final begun = now;
      for (var i = 1; i <= 4; i++) {
        await pass(minute * 30);
        await pass(const Duration(milliseconds: 300));
        expect(of('show'), hasLength(i));
      }
      expect(controller.session!.phaseEndsAt!.difference(begun),
          lessThan(const Duration(minutes: 150, seconds: 2)));
    });

    test('skip, add time and stop clear alerts and show no switch', () async {
      await openMacOS();
      await start();
      for (final change in [
        controller.switchPhase,
        () => controller.addTime(minute * 5),
        controller.stop,
      ]) {
        calls.clear();
        change();
        await settle();
        expect(calls.map((c) => c.method), ['cancelAll']);
      }
    });

    test('adding time allows another warning', () async {
      await openMacOS();
      await start();
      await pass(minute * 26);
      controller.addTime(minute * 5);
      await pass(minute * 5);
      expect(titles('show'), ['Phase ending soon', 'Phase ending soon']);
    });

    test('pause and resume neither clear nor warn again', () async {
      await openMacOS();
      await start();
      await pass(minute * 26);
      calls.clear();
      controller.pause();
      await pass(minute * 60);
      controller.resume();
      await pass(minute);
      expect(calls, isEmpty);
    });

    test('Delay counts once, and only for the current warning', () async {
      await openMacOS();
      await start();
      await pass(minute * 26);
      final first = payload();
      await delay(first);
      await delay(first);
      expect(controller.remaining, minute * 9);
      await pass(minute * 5);
      final second = payload();
      // The phase has ended, but no tick has noticed yet.
      now = now.add(minute * 5);
      await delay(second);
      expect(controller.session!.phase, Phase.stand);
      expect(controller.remaining, minute * 30);
    });

    test('Delay works while paused and after resuming', () async {
      await openMacOS();
      await start();
      await pass(minute * 26);
      controller.pause();
      await delay(payload());
      expect(controller.session!.isPaused, isTrue);
      expect(controller.remaining, minute * 9);
      controller.resume();
      await pass(minute * 5);
      controller.pause();
      now = now.add(minute);
      controller.resume();
      await delay(payload());
      expect(controller.remaining, minute * 9);
    });

    test('a running timer is not restored, but settings are', () async {
      await openMacOS();
      await start(walks);
      controller.dispose();
      await openMacOS();
      expect(controller.session, isNull);
      expect(controller.settings.sitMinutes, 45);
    });
  });

  group('iOS', () {
    String warningFor(DateTime end) => 'warning-${end.millisecondsSinceEpoch}';

    test('schedules the next 16 phases, matching the session', () async {
      await openIOS();
      await start(walks);
      final all = of('zonedSchedule');
      expect(all, hasLength(32));
      var s = controller.session!;
      for (var i = 0; i < 16; i++) {
        expect(all[i * 2].arguments['payload'], warningFor(s.phaseEndsAt!));
        final late = timeOf(all[i * 2 + 1]).difference(s.phaseEndsAt!);
        expect(late.inMilliseconds, inInclusiveRange(0, 999));
        expect(all[i * 2 + 1].arguments['body'],
            "It's time to ${s.upcomingPhase.label}!");
        s = s.onPhaseEnd();
      }
    });

    test('completed phases top the schedule up and are saved', () async {
      await openIOS();
      await start();
      calls.clear();
      await pass(minute * 30);
      expect(of('zonedSchedule'), hasLength(2));
      expect((await IOSTimerStore(clock: () => now).loadSession())!.toJson(),
          controller.session!.toJson());
      calls.clear();
      await pass(minute * 60);
      expect(of('zonedSchedule'), hasLength(4));
      expect(of('cancelAll'), isEmpty);
    });

    test('a plain tick schedules nothing', () async {
      await openIOS();
      await start();
      calls.clear();
      await pass(minute);
      expect(calls, isEmpty);
    });

    test('returning after permission was granted schedules everything',
        () async {
      enabled = false;
      await openIOS();
      await start();
      calls.clear();
      enabled = true;
      controller.appReturned();
      await settle();
      expect(of('zonedSchedule'), hasLength(32));
    });

    testWidgets('the screen tells the timer when the app returns',
        (tester) async {
      enabled = false;
      await tester.runAsync(openIOS);
      await tester.runAsync(start);
      await showScreen(tester);
      calls.clear();
      enabled = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(pumpEventQueue);
      expect(of('zonedSchedule'), hasLength(32));
      controller.stop();
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    });

    test('returning saves the running session again', () async {
      await openIOS();
      await start();
      await IOSTimerStore().saveSession(null);
      controller.appReturned();
      await settle();
      expect(await IOSTimerStore().loadSession(), isNotNull);
    });

    test('pausing cancels, returning keeps it so, resuming schedules again',
        () async {
      await openIOS();
      await start();
      calls.clear();
      controller.pause();
      controller.appReturned();
      await settle();
      expect(calls.map((c) => c.method), ['cancelAll']);
      controller.resume();
      await settle();
      expect(of('zonedSchedule'), hasLength(32));
    });

    test('skip and add time rebuild the schedule; stop only clears it',
        () async {
      await openIOS();
      await start();
      for (final change in [
        controller.switchPhase,
        () => controller.addTime(minute * 5),
      ]) {
        calls.clear();
        change();
        await settle();
        expect(calls.first.method, 'cancelAll');
        expect(of('zonedSchedule'), hasLength(32));
      }
      calls.clear();
      controller.stop();
      await settle();
      expect(calls.map((c) => c.method), ['cancelAll']);
    });

    test('Delay applies once, only to the phase it names, and not while paused',
        () async {
      await openIOS();
      await start();
      final first = controller.session!.phaseEndsAt!;
      now = now.add(minute * 26);
      await delay(warningFor(first));
      await delay(warningFor(first));
      expect(controller.remaining, minute * 9);

      final second = controller.session!.phaseEndsAt!;
      controller.pause();
      await delay(warningFor(second));
      expect(controller.remaining, minute * 9);
      controller.resume();

      // Suspended over the phase end: the old warning no longer counts, the
      // one for the phase now running does.
      now = now.add(minute * 10);
      await delay(warningFor(second));
      expect(controller.remaining, minute * 29);
      await delay(warningFor(second.add(minute * 30)));
      expect(controller.remaining, minute * 34);
    });

    test('a Delay that launched the app finds the restored session', () async {
      await openIOS();
      await start();
      controller.dispose();
      // The third phase ends 90 minutes after the start.
      final third = controller.session!.phaseEndsAt!.add(minute * 60);
      now = now.add(minute * 86);
      launch = {
        'notificationLaunchedApp': true,
        'notificationResponse': {
          'notificationId': 1004,
          'actionId': 'delay5',
          'payload': warningFor(third),
          'notificationResponseType':
              NotificationResponseType.selectedNotificationAction.index,
        },
      };
      await openIOS();
      expect(controller.session!.phase, Phase.sit);
      expect(controller.remaining, minute * 9);
    });

    test('opening rebuilds the schedule of the previous launch', () async {
      await openIOS();
      await start();
      controller.dispose();
      calls.clear();
      now = now.add(minute * 40);
      await openIOS();
      expect(controller.session!.phase, Phase.stand);
      expect(controller.remaining, minute * 20);
      expect(
          calls.map((c) => c.method).takeWhile((m) => m != 'zonedSchedule'),
          contains('cancelAll'));
      expect(of('zonedSchedule'), hasLength(32));
    });

    test('abandoned once all 16 phases planned at the last save have passed',
        () async {
      await openIOS();
      await start();
      // Saves again, so the 16 phases now end after 17 * 30 minutes.
      await pass(minute * 30);
      controller.dispose();
      now = now.add(minute * 30 * 16 - const Duration(seconds: 1));
      await openIOS();
      expect(controller.session, isNotNull);
      controller.dispose();
      // Opening saved it again.
      now = now.add(minute * 30 * 16);
      await openIOS();
      expect(controller.session, isNull);
      expect((await SharedPreferences.getInstance()).getString('timer_session'),
          isNull);
    });

    test('a paused session is never abandoned', () async {
      await openIOS();
      await start();
      controller.pause();
      await settle();
      controller.dispose();
      now = now.add(const Duration(days: 30));
      calls.clear();
      await openIOS();
      expect(controller.session!.isPaused, isTrue);
      expect(of('zonedSchedule'), isEmpty);
    });
  });

  group('an iOS session saved by alpha.8', () {
    Future<void> saveOld(Map<String, Object?> changes) async {
      final json = TimerSession.start(
              const TimerSettings(confirmSwitches: false), now)
          .toJson()
        ..addAll(changes);
      for (final key in ['version', 'controls', 'phaseSpanMs']) {
        json.remove(key);
      }
      json['settings'] = {...json['settings'] as Map<String, Object?>}
        ..remove('confirmSwitches')
        ..remove('nudgeMinutes');
      SharedPreferences.setMockInitialValues(
          {'timer_session': jsonEncode(json)});
    }

    test('has no 8-hour rule, and stays automatic', () async {
      await saveOld({
        'lastControlAt':
            now.subtract(const Duration(hours: 20)).toIso8601String(),
      });
      now = now.add(minute * 40);
      await openIOS();
      expect(controller.session!.settings.confirmSwitches, isFalse);
      expect(controller.settings.confirmSwitches, isFalse);
      expect(controller.session!.phase, Phase.stand);
      expect(controller.remaining, minute * 20);
    });

    test('with a negative paused time is unreadable', () async {
      await saveOld(const {'phaseEndsAt': null, 'pausedRemainingMs': -1});
      await openIOS();
      expect(controller.session, isNull);
    });
  });

  group('a timer saved by v0.1.0-alpha.7', () {
    Future<void> saveOld({bool paused = false, String phase = 'Stand'}) =>
        IOSTimerState(
          phase: phase,
          phaseStart: now.subtract(minute * 10).toLocal(),
          durationSeconds: 20 * 60,
          remainingSeconds: 9 * 60,
          paused: paused,
          walkCycles: 1,
          settings: {
            'sitMinutes': 45,
            'standMinutes': 15,
            'walkEnabled': true,
            'walkMinutes': 3,
            'walkFrequency': 2,
            'startPhase': 'Stand',
            'useSeconds': false,
            'warningEnabled': true,
            'warningTime': 4,
            'keepScreenOn': true,
          },
        ).save();

    test('carries over once, running, with its settings', () async {
      await saveOld();
      await openIOS();
      final s = controller.session!;
      expect(s.phase, Phase.stand);
      expect(s.phaseEndsAt, now.add(minute * 10));
      expect(s.upcomingPhase, Phase.walk);
      for (final settings in [s.settings, controller.settings]) {
        expect(settings.toJson(), {
          'sitMinutes': 45,
          'standMinutes': 15,
          'walkEnabled': true,
          'walkMinutes': 3,
          'walkFrequency': 2,
          'startPhase': 'stand',
          'useSeconds': false,
          'warningEnabled': true,
          'warningTime': 4,
          'keepScreenOn': true,
          'confirmSwitches': false,
          'nudgeMinutes': 5,
        });
      }
      expect(await IOSTimerState.load(), isNull);
      controller.stop();
      await settle();
      controller.dispose();
      await openIOS();
      expect(controller.session, isNull);
    });

    test('carries over paused', () async {
      await saveOld(paused: true);
      await openIOS();
      expect(controller.session!.isPaused, isTrue);
      expect(controller.remaining, minute * 9);
    });

    for (final what in ['settings', 'session']) {
      test('a failed $what save still uses the timer and keeps it for next time',
          () async {
        await saveOld();
        await openIOS(FailingIOSStore(
            settings: what == 'settings', session: what == 'session'));
        expect(controller.remaining, minute * 10);
        expect(controller.settings.sitMinutes, 45);
        expect(await IOSTimerState.load(), isNotNull);
        controller.dispose();
        await openIOS();
        expect(controller.remaining, minute * 10);
        expect(controller.settings.sitMinutes, 45);
        expect(await IOSTimerState.load(), isNull);
      });
    }

    test('a later save finishes a failed import, so it does not come back',
        () async {
      await saveOld();
      final store = FailingIOSStore(settings: true);
      await openIOS(store);
      store.settings = false;
      controller.stop();
      await settle();
      expect(await IOSTimerState.load(), isNull);
      controller.dispose();
      await openIOS();
      expect(controller.session, isNull);
      expect(controller.settings.sitMinutes, 45);
    });

    test('unreadable data is ignored and cleared', () async {
      Future<void> check() async {
        await openIOS();
        expect(controller.session, isNull);
        expect(controller.settings.toJson(),
            const TimerSettings(confirmSwitches: false).toJson());
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.get('ios_running_timer'), isNull);
      }

      await saveOld(phase: 'Jump');
      await check();
      controller.dispose();
      for (final Object bad in ['{"phase":1}', 'x', 3]) {
        SharedPreferences.setMockInitialValues({'ios_running_timer': bad});
        await check();
        if (bad != 3) controller.dispose();
      }
    });
  });

  test('planPhases and TimerSession agree on order and end times', () {
    controller = TimerController(
        store: MemoryTimerStore(), reminders: Reminders(), clock: () => now);
    for (var frequency = 1; frequency <= 3; frequency++) {
      final settings = walks.copyWith(walkFrequency: frequency);
      var s = TimerSession.start(settings, now);
      final planned = planPhases(
        phase: 'Sit',
        start: now,
        durationSeconds: 45 * 60,
        walkCycles: 0,
        walkEnabled: true,
        walkFrequency: frequency,
        secondsFor: (p) => 60 * {'Sit': 45, 'Stand': 15, 'Walk': 5}[p]!,
      );
      expect(planned.map((p) => p.phase), contains('Walk'));
      for (final p in planned) {
        expect(p.phase, s.phase.label);
        expect(p.next, s.upcomingPhase.label);
        expect(p.end, s.phaseEndsAt);
        s = s.onPhaseEnd();
      }
    }
  });
}
