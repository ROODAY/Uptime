import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:timezone/timezone.dart' as tz;

import 'timer/reminder_plan.dart';
import 'timer/timer_controller.dart';

/// Action ids look like 'delay5:1767258000000'. Null for anything else.
({int amount, int phaseEndMs})? parseSnooze(String? actionId) {
  if (actionId == null) return null;
  final match = RegExp(r'^delay(\d+):(\d+)$').firstMatch(actionId);
  if (match == null) return null;
  final amount = int.tryParse(match.group(1)!);
  final phaseEndMs = int.tryParse(match.group(2)!);
  if (amount == null || phaseEndMs == null) return null;
  return (amount: amount, phaseEndMs: phaseEndMs);
}

String snoozeActionId(int amount, int phaseEndMs) =>
    'delay$amount:$phaseEndMs';

/// Runs jobs one at a time and drops queued ones superseded by a newer call.
/// A job already running is not interrupted; it can ask `isCurrent` whether
/// a newer call has arrived since.
class LatestOnly {
  int _latest = 0;
  int _unfinished = 0;
  Future<void> _tail = Future.value();

  Future<void> run(Future<void> Function(bool Function() isCurrent) job) {
    final mine = ++_latest;
    bool isCurrent() => mine == _latest;
    final Future<void> result;
    if (_unfinished == 0) {
      result = job(isCurrent);
    } else {
      result = _tail.then((_) {
        if (!isCurrent()) return null;
        return job(isCurrent);
      });
    }
    _unfinished++;
    final settled = result.then<void>((_) {}, onError: (Object _) {});
    _tail = settled;
    settled.whenComplete(() => _unfinished--);
    return result;
  }
}

/// The plugin only calls this from a background isolate for actions that
/// don't open the app. Ours all do, so there is nothing to handle there.
@pragma('vm:entry-point')
void reminderTapBackground(NotificationResponse response) {}

typedef ReminderDelivery = Future<void> Function(
    List<Reminder> plan, bool clearShown, bool Function() isCurrent);

/// Delivers [Reminder]s: scheduled through the system on Android, by in-app
/// timers on Windows and Linux. iOS and macOS get no reminders.
class Reminders implements ReminderSink {
  Reminders({
    @visibleForTesting Future<void> Function()? initPlatform,
    @visibleForTesting ReminderDelivery? deliver,
  })  : _initPlatformOverride = initPlatform,
        _deliverOverride = deliver;

  final Future<void> Function()? _initPlatformOverride;
  final ReminderDelivery? _deliverOverride;

  static const _phaseWarning = 'phase_warning';
  static const _phaseSwitch = 'phase_switch';
  static const _warningId = 0;
  static const _switchId = 1;
  static const _testId = 999;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final LatestOnly _queue = LatestOnly();
  final Completer<void> _initDone = Completer<void>();
  final List<Timer> _timers = [];
  bool _initStarted = false;
  bool _ready = false;
  // Set by every call that asked to clear shown alerts, and cleared once a
  // job has done so. A call that is dropped or overtaken can't lose it.
  bool _clearPending = false;
  void Function(int amount, int phaseEndMs) _onSnooze = (_, __) {};
  void Function() _onOpen = () {};

  bool get isReady => _ready;

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;
  bool get _isDesktop => !kIsWeb && (Platform.isWindows || Platform.isLinux);

  /// Never throws. On failure [isReady] stays false and every call to
  /// [replaceAll] completes without doing anything.
  Future<void> init({
    required void Function(int amount, int phaseEndMs) onSnooze,
    required void Function() onOpen,
  }) async {
    if (_initStarted) return _initDone.future;
    _initStarted = true;
    _onSnooze = onSnooze;
    _onOpen = onOpen;
    try {
      final override = _initPlatformOverride;
      if (override != null) {
        await override();
        _ready = true;
      } else if (_isAndroid || _isDesktop) {
        await _initPlatform();
        _ready = true;
      }
    } catch (e, stackTrace) {
      _log('initialize notifications', e);
      // ignore: avoid_print
      print('[ERROR] Stack trace: $stackTrace');
      _ready = false;
    } finally {
      _initDone.complete();
    }
  }

  Future<void> _initPlatform() async {
    final bool? initialized;
    if (_isAndroid) {
      // Channels are required on Android 8.0+.
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        _phaseWarning,
        'Phase Warning',
        description: 'Warn before phase ends',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ));
      await android?.createNotificationChannel(const AndroidNotificationChannel(
        _phaseSwitch,
        'Phase Switch',
        description: 'Notify when phase switches',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ));
      initialized = await _plugin.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
        onDidReceiveNotificationResponse: _onResponse,
        onDidReceiveBackgroundNotificationResponse: reminderTapBackground,
      );
    } else if (Platform.isWindows) {
      initialized = await _plugin.initialize(
        const InitializationSettings(
          windows: WindowsInitializationSettings(
            appName: 'Uptime',
            appUserModelId: 'com.example.Uptime',
            guid: '91ed2d00-88a5-4d3a-952c-19df33332fbc',
          ),
        ),
        onDidReceiveNotificationResponse: _onResponse,
        onDidReceiveBackgroundNotificationResponse: reminderTapBackground,
      );
    } else {
      // Linux requires its own settings; initialize() throws without them.
      initialized = await _plugin.initialize(
        const InitializationSettings(
          linux: LinuxInitializationSettings(defaultActionName: 'Open Uptime'),
        ),
        onDidReceiveNotificationResponse: _onResponse,
      );
    }
    if (initialized != true) {
      throw StateError('the plugin reported it could not initialize');
    }
    if (_isAndroid) {
      // A tap that started the app arrives here, not through the callback.
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final response = launch?.notificationResponse;
      if (launch != null &&
          launch.didNotificationLaunchApp &&
          response != null) {
        _onResponse(response);
      }
    }
  }

  void _onResponse(NotificationResponse response) {
    // Buttons report their id in actionId (Windows: in payload as well).
    final snooze = parseSnooze(response.actionId ?? response.payload);
    if (snooze != null) {
      _onSnooze(snooze.amount, snooze.phaseEndMs);
    } else {
      _onOpen();
    }
  }

  @override
  Future<void> replaceAll(List<Reminder> reminders,
      {bool clearShown = true}) {
    if (clearShown) _clearPending = true;
    return _queue.run((isCurrent) async {
      await _initDone.future;
      if (!_ready || !isCurrent()) return;
      final clear = _clearPending;
      _clearPending = false;
      try {
        final deliver = _deliverOverride ?? _deliver;
        await deliver(reminders, clear, isCurrent);
      } catch (e) {
        _log('update reminders', e);
      }
    });
  }

  Future<void> _deliver(
      List<Reminder> plan, bool clearShown, bool Function() isCurrent) {
    if (_isAndroid) return _deliverAndroid(plan, clearShown, isCurrent);
    if (_isDesktop) return _deliverDesktop(plan, clearShown);
    return Future.value();
  }

  Future<void> _deliverAndroid(
      List<Reminder> plan, bool clearShown, bool Function() isCurrent) async {
    if (clearShown) {
      await _plugin.cancelAll();
    } else {
      await _plugin.cancelAllPendingNotifications();
    }
    if (plan.isEmpty || !isCurrent()) return;
    if (!(await Permission.notification.status).isGranted) {
      _log('schedule reminders', 'notification permission not granted');
      return;
    }
    final exact = (await Permission.scheduleExactAlarm.status).isGranted;
    final mode = exact
        ? AndroidScheduleMode.exactAllowWhileIdle
        : AndroidScheduleMode.inexactAllowWhileIdle;
    for (final r in plan) {
      if (!isCurrent()) return;
      try {
        await _plugin.zonedSchedule(
          r.id,
          r.title,
          r.body,
          tz.TZDateTime.from(r.at, tz.UTC),
          NotificationDetails(android: _androidDetails(r)),
          androidScheduleMode: mode,
        );
      } catch (e) {
        _log('schedule reminder ${r.id}', e);
      }
    }
  }

  AndroidNotificationDetails _androidDetails(Reminder r) {
    final isWarning = r.kind == ReminderKind.warning;
    final unit = r.useSeconds ? 'sec' : 'min';
    final phaseEndMs = r.phaseEndMs;
    return AndroidNotificationDetails(
      isWarning ? _phaseWarning : _phaseSwitch,
      isWarning ? 'Phase Warning' : 'Phase Switch',
      channelDescription:
          isWarning ? 'Warn before phase ends' : 'Notify when phase switches',
      importance: Importance.max,
      priority: Priority.high,
      icon: 'ic_stat_notify',
      enableVibration: true,
      vibrationPattern: Int64List.fromList(
          isWarning ? [0, 200, 100, 200] : [0, 250, 250, 250]),
      timeoutAfter: r.clearAfter?.inMilliseconds,
      actions: isWarning && phaseEndMs != null
          ? <AndroidNotificationAction>[
              // showsUserInterface sends the tap to the app's foreground
              // handler; the background one can't reach the timer.
              AndroidNotificationAction(
                  snoozeActionId(5, phaseEndMs), 'Delay 5 $unit',
                  showsUserInterface: true),
              AndroidNotificationAction(
                  snoozeActionId(10, phaseEndMs), 'Delay 10 $unit',
                  showsUserInterface: true),
            ]
          : null,
    );
  }

  Future<void> _deliverDesktop(List<Reminder> plan, bool clearShown) async {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    if (clearShown) await _plugin.cancelAll();
    final now = DateTime.now();
    for (final r in plan) {
      var wait = r.at.difference(now);
      if (wait.isNegative) wait = Duration.zero;
      _timers.add(Timer(wait, () => _showDesktop(r)));
    }
  }

  Future<void> _showDesktop(Reminder r) async {
    try {
      if (r.kind == ReminderKind.warning) {
        await _plugin.show(
            _warningId, r.title, r.body, _desktopWarningDetails(r));
      } else {
        // The warning no longer applies once the phase has switched.
        await _plugin.cancel(_warningId);
        await _plugin.show(
          _switchId,
          r.title,
          r.body,
          const NotificationDetails(
            windows: WindowsNotificationDetails(),
            linux: LinuxNotificationDetails(),
          ),
        );
      }
    } catch (e) {
      _log('show reminder ${r.id}', e);
    }
  }

  NotificationDetails _desktopWarningDetails(Reminder r) {
    final unit = r.useSeconds ? 'sec' : 'min';
    final phaseEndMs = r.phaseEndMs;
    if (phaseEndMs == null) {
      return const NotificationDetails(
        windows: WindowsNotificationDetails(),
        linux: LinuxNotificationDetails(),
      );
    }
    final id5 = snoozeActionId(5, phaseEndMs);
    final id10 = snoozeActionId(10, phaseEndMs);
    return NotificationDetails(
      windows: WindowsNotificationDetails(
        actions: <WindowsAction>[
          WindowsAction(content: 'Delay 5 $unit', arguments: id5),
          WindowsAction(content: 'Delay 10 $unit', arguments: id10),
        ],
      ),
      linux: LinuxNotificationDetails(
        actions: <LinuxNotificationAction>[
          LinuxNotificationAction(key: id5, label: 'Delay 5 $unit'),
          LinuxNotificationAction(key: id10, label: 'Delay 10 $unit'),
        ],
      ),
    );
  }

  /// Shows a test alert now. False if it could not be shown.
  Future<bool> showTest() async {
    if (!_ready) return false;
    try {
      final NotificationDetails details;
      if (_isAndroid) {
        if (!(await Permission.notification.status).isGranted) return false;
        details = const NotificationDetails(
          android: AndroidNotificationDetails(
            _phaseSwitch,
            'Phase Switch',
            channelDescription: 'Notify when phase switches',
            importance: Importance.max,
            priority: Priority.high,
            icon: 'ic_stat_notify',
          ),
        );
      } else if (_isDesktop) {
        details = const NotificationDetails(
          windows: WindowsNotificationDetails(),
          linux: LinuxNotificationDetails(),
        );
      } else {
        return false;
      }
      await _plugin.show(_testId, 'Test Notification',
          'If you see this, notifications are working!', details);
      return true;
    } catch (e) {
      _log('show test notification', e);
      return false;
    }
  }

  void _log(String what, Object e) {
    // ignore: avoid_print
    print('[ERROR] Failed to $what: $e');
  }
}
