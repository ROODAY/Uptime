import 'package:Uptime/exact_alarm.dart';
import 'package:Uptime/guide.dart';
import 'package:Uptime/instance_lock.dart';
import 'package:Uptime/main.dart';
import 'package:Uptime/rating.dart';
import 'package:Uptime/reminders.dart';
import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/timer_controller.dart';
import 'package:Uptime/timer/timer_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSink implements ReminderSink {
  @override
  Future<void> follow(AlertSchedule schedule,
      {bool clearShown = true, Alert? show}) async {}
}

const _permissions = MethodChannel('flutter.baseflow.com/permissions/methods');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> permissionCalls;
  late TimerController controller;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    permissionCalls = [];
    messenger.setMockMethodCallHandler(_permissions, (call) async {
      permissionCalls.add(call.method);
      return call.method == 'requestPermissions' ? {17: 1} : null;
    });
    controller =
        TimerController(store: MemoryTimerStore(), reminders: FakeSink());
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_permissions, null);
    controller.dispose();
  });

  group('shouldShowGuide', () {
    test('on a first launch, until it has been seen', () async {
      expect(InstanceLock.isPrimary, isTrue);
      expect(await shouldShowGuide(usedBefore: false), isTrue);
      // Closed halfway: by now Android's timer store exists.
      expect(await shouldShowGuide(usedBefore: true), isTrue);
      await markGuideSeen();
      expect(await shouldShowGuide(usedBefore: false), isFalse);
    });

    test('not after an update, also once the timer is stopped', () async {
      expect(await shouldShowGuide(usedBefore: true), isFalse);
      expect(await shouldShowGuide(usedBefore: false), isFalse);
    });

    test('not after an update with anything saved', () async {
      SharedPreferences.setMockInitialValues({'exact_alarm_explained': true});
      expect(await shouldShowGuide(usedBefore: false), isFalse);
    });
  });

  testWidgets('comes before the notification request', (tester) async {
    var done = 0;
    await tester.pumpWidget(MainApp(
      controller: controller,
      reminders: Reminders(),
      showGuide: true,
      onGuideDone: () => done++,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Sit, stand, repeat'), findsOneWidget);
    expect(find.text('1 of 3'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Uptime tells you when to switch'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Two things to allow'), findsOneWidget);
    expect(find.text('Skip').hitTestable(), findsNothing);
    expect(permissionCalls, isEmpty);
    expect(done, 0);

    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(find.byType(UptimeScreen), findsOneWidget);
    expect(find.byType(GuideScreen), findsNothing);
    expect(permissionCalls, contains('requestPermissions'));
    expect(done, 1);
  });

  testWidgets('Skip ends it', (tester) async {
    var done = 0;
    await tester.pumpWidget(
        MaterialApp(home: GuideScreen(onDone: () => done++)));
    await tester.tap(find.text('Skip'));
    expect(done, 1);
  });

  testWidgets('back goes to the page before', (tester) async {
    await tester.pumpWidget(MaterialApp(home: GuideScreen(onDone: () {})));
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
  });

  testWidgets('fits large text on a small phone', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: GuideScreen(onDone: () {}),
    ));
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
    }
    expect(find.text('Get started'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no guide or help text promises confirming on macOS or iOS',
      (tester) async {
    for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
      final theme = ThemeData(platform: platform);
      await tester.pumpWidget(
          MaterialApp(theme: theme, home: GuideScreen(onDone: () {})));
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Skip or Pause'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester
          .pumpWidget(MaterialApp(theme: theme, home: const HelpScreen()));
      expect(find.textContaining('Confirm'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  group('the screen', () {
    var left = 0;
    var opened = 0;

    Future<void> open(WidgetTester tester,
        {bool rate = false, TargetPlatform? platform}) async {
      left = 0;
      opened = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        if (call.method == 'SystemNavigator.pop') left++;
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform ?? defaultTargetPlatform),
        home: UptimeScreen(
          controller: controller,
          reminders: Reminders(),
          themeMode: ThemeMode.system,
          onThemeModeChanged: (_) {},
          exactAlarm: ExactAlarm(supported: false),
          rating: Rating(
            supported: rate,
            load: () async => const {},
            openListing: () async => opened++,
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> back(WidgetTester tester) async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    testWidgets('back asks first: Stay stays, Leave leaves', (tester) async {
      await open(tester);
      await back(tester);
      expect(find.text('Leave Uptime?'), findsOneWidget);
      expect(find.textContaining('keep going'), findsNothing);
      await tester.tap(find.text('Stay'));
      await tester.pumpAndSettle();
      expect(find.text('Leave Uptime?'), findsNothing);
      expect(left, 0);

      await back(tester);
      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();
      expect(left, 1);
    });

    testWidgets('back again closes the question', (tester) async {
      await open(tester);
      await back(tester);
      await back(tester);
      expect(find.text('Leave Uptime?'), findsNothing);
      expect(left, 0);
    });

    testWidgets('with a timer it says what happens to it', (tester) async {
      await open(tester);
      controller.start();
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Your timer and reminders will keep going.'),
          findsOneWidget);
      await tester.tap(find.text('Stay'));
      await tester.pump(const Duration(seconds: 1));
      controller.pause();
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Your timer stays paused.'), findsOneWidget);
    });

    testWidgets('back from Settings and help just goes back', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('How Uptime works'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show the guide again'));
      await tester.pumpAndSettle();
      expect(find.byType(GuideScreen), findsOneWidget);
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
      expect(find.byType(HelpScreen), findsOneWidget);
      await back(tester);
      expect(find.byType(SettingsScreen), findsOneWidget);
      await back(tester);
      expect(find.byType(SettingsScreen), findsNothing);
      expect(find.text('Leave Uptime?'), findsNothing);
    });

    testWidgets('only Android asks', (tester) async {
      await open(tester, platform: TargetPlatform.linux);
      expect(
          find.byWidgetPredicate((w) => w is PopScope && !w.canPop),
          findsNothing);
    });

    testWidgets('Rate Uptime only in a store build', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Rate Uptime'), findsNothing);

      await tester.scrollUntilVisible(find.text('Local build'), 100);
      await tester.pumpWidget(const SizedBox());
      await open(tester, rate: true);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rate Uptime'));
      expect(opened, 1);
    });
  });
}
