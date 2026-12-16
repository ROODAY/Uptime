import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:timezone/timezone.dart' as tz;

import 'apple_reminders.dart';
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

/// Which of a plan's reminders to show now, judged against the wall clock so
/// a sleeping PC doesn't release a burst of old alerts. Pure: no plugin, no
/// timers.
class DueReminders {
  DueReminders(List<Reminder> plan)
      : _pending = ([...plan]..sort((a, b) => a.at.compareTo(b.at)));

  final List<Reminder> _pending;

  bool get isEmpty => _pending.isEmpty;

  /// Removes every reminder due at [now] and returns the latest one that is
  /// not stale, if any. A reminder is stale once `at + clearAfter` has
  /// passed; `stopped` has no clearAfter, so it never is.
  Reminder? takeDue(DateTime now) {
    Reminder? latest;
    while (_pending.isNotEmpty && !_pending.first.at.isAfter(now)) {
      final r = _pending.removeAt(0);
      final clearAfter = r.clearAfter;
      if (clearAfter != null && !r.at.add(clearAfter).isAfter(now)) continue;
      latest = r;
    }
    return latest;
  }

  /// Time until the next reminder is due, or null if none are left.
  Duration? untilNext(DateTime now) {
    if (_pending.isEmpty) return null;
    final wait = _pending.first.at.difference(now);
    return wait.isNegative ? Duration.zero : wait;
  }
}

/// When Android shows [r]. The plugin drops milliseconds, so this rounds up to
/// a whole second: an alert must not come before its phase has ended.
DateTime androidDue(Reminder r) => DateTime.fromMillisecondsSinceEpoch(
    (r.at.millisecondsSinceEpoch / 1000).ceil() * 1000,
    isUtc: true);

// Due seconds wrap after 17 years, which keeps ids within 32 bits.
const _idSeconds = 0x20000000;

/// The same alert gets the same id in every plan. The last two bits hold the
/// kind and are never 3, which keeps ids clear of the test alert's 999.
int androidId(Reminder r) =>
    androidDue(r).millisecondsSinceEpoch ~/ 1000 % _idSeconds * 4 +
    r.kind.index;

/// What to change when a plan is delivered again and alarms with the ids
/// [pending] are still waiting. Pure: no plugin.
///
/// Android delays an alarm set for less than 5 seconds ahead, so a pending
/// one due within [soon] is left alone, as is one that has only just come due
/// and may still be on its way. All others are set again even if pending: a
/// force stop drops the alarms but not the plugin's list of them.
///
/// With [modeChanged], for a changed exact alarm permission, those due soon
/// are set again too: 5 seconds late beats the wait for an inexact alarm.
({List<int> cancel, List<Reminder> set}) androidChanges(
  List<Reminder> plan,
  Iterable<int> pending,
  DateTime now, {
  Duration soon = const Duration(seconds: 10),
  bool modeChanged = false,
}) {
  if (plan.isEmpty) return (cancel: [...pending], set: const []);
  final waiting = pending.toSet();
  final planned = {for (final r in plan) androidId(r)};
  // Rounded up like the due times: a phase may have ended already although
  // its alarm is due at the next whole second.
  final nowSeconds = (now.millisecondsSinceEpoch / 1000).ceil();
  bool justDue(int id) =>
      (nowSeconds - id ~/ 4) % _idSeconds <= soon.inSeconds;
  return (
    cancel: [
      for (final id in waiting)
        if (!planned.contains(id) && !justDue(id)) id,
    ],
    set: [
      for (final r in plan)
        if (androidDue(r).isAfter(now) &&
            (modeChanged ||
                !waiting.contains(androidId(r)) ||
                androidDue(r).difference(now) > soon))
          r,
    ],
  );
}

/// The plugin only calls this from a background isolate for actions that
/// don't open the app. Ours all do, so there is nothing to handle there.
@pragma('vm:entry-point')
void reminderTapBackground(NotificationResponse response) {}

typedef ReminderDelivery = Future<void> Function(
    List<Reminder> plan, bool clearShown, bool Function() isCurrent);

typedef PermissionState = ({bool notification, bool exactAlarm});

/// Null where permissions play no part (everything but Android).
typedef PermissionReader = Future<PermissionState?> Function();

/// Delivers [Reminder]s: scheduled through the system on Android, by in-app
/// timers on Windows and Linux. On macOS and iOS [apple] does it instead, and
/// [replaceAll] does nothing.
class Reminders implements ReminderSink {
  Reminders({
    @visibleForTesting Future<void> Function()? initPlatform,
    @visibleForTesting ReminderDelivery? deliver,
    @visibleForTesting PermissionReader? readPermissions,
    @visibleForTesting AppleReminders? apple,
  })  : apple = apple ?? AppleReminders.forPlatform(),
        _initPlatformOverride = initPlatform,
        _deliverOverride = deliver,
        _readPermissions = readPermissions ?? _readPlatformPermissions;

  /// Null except on macOS and iOS.
  final AppleReminders? apple;
  final Future<void> Function()? _initPlatformOverride;
  final ReminderDelivery? _deliverOverride;
  final PermissionReader _readPermissions;
  // What the last delivery was planned under.
  PermissionState? _lastPermissions;
  // Kept until a delivery has finished without being overtaken.
  bool _exactAlarmChanged = false;

  static const _phaseWarning = 'phase_warning';
  static const _phaseSwitch = 'phase_switch';
  static const _warningId = 0;
  static const _switchId = 1;
  static const _testId = 999;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final LatestOnly _queue = LatestOnly();
  final Completer<void> _initDone = Completer<void>();
  DueReminders _due = DueReminders(const []);
  Timer? _timer;
  // Bumped by each desktop plan, so a timer or alert of an older plan stops.
  int _generation = 0;
  bool _initStarted = false;
  bool _ready = false;
  // Set by every call that asked to clear shown alerts, and cleared once a
  // job has done so. A call that is dropped or overtaken can't lose it.
  bool _clearPending = false;
  void Function(int amount, int? phaseEndMs) _onSnooze = (_, __) {};
  void Function() _onOpen = () {};

  bool get isReady => _ready;

  @visibleForTesting
  bool get exactAlarmChanged => _exactAlarmChanged;

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;
  bool get _isDesktop => !kIsWeb && (Platform.isWindows || Platform.isLinux);

  /// Never throws. On failure [isReady] stays false and every call to
  /// [replaceAll] completes without doing anything. [onSnooze] gets no
  /// phaseEndMs from macOS: the delay is for the current phase, even paused.
  Future<void> init({
    required void Function(int amount, int? phaseEndMs) onSnooze,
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
      } else if (apple != null) {
        await apple!.init(onSnooze: onSnooze, onOpen: onOpen);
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
      try {
        final launch = await _plugin.getNotificationAppLaunchDetails();
        final response = launch?.notificationResponse;
        if (launch != null &&
            launch.didNotificationLaunchApp &&
            response != null) {
          _onResponse(response);
        }
      } catch (e) {
        _log('read launch details', e);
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
        final last = _lastPermissions;
        final permissions = await _readPermissions();
        if (last != null && permissions?.exactAlarm != last.exactAlarm) {
          _exactAlarmChanged = true;
        }
        _lastPermissions = permissions;
        final deliver = _deliverOverride ?? _deliver;
        await deliver(reminders, clear, isCurrent);
        if (isCurrent()) _exactAlarmChanged = false;
      } catch (e) {
        // The clear may not have happened; leave it for the next job.
        if (clear) _clearPending = true;
        _log('update reminders', e);
      }
    });
  }

  /// Whether a notification or exact alarm permission differs from what the
  /// last delivery used. False on non-Android, before init, before any
  /// delivery, or if the permissions can't be read. Never throws.
  Future<bool> permissionsChanged() async {
    final last = _lastPermissions;
    if (!_ready || last == null) return false;
    try {
      final now = await _readPermissions();
      return now != null && now != last;
    } catch (e) {
      _log('read permissions', e);
      return false;
    }
  }

  Future<void> _deliver(
      List<Reminder> plan, bool clearShown, bool Function() isCurrent) {
    if (_isAndroid) return _deliverAndroid(plan, clearShown, isCurrent);
    if (_isDesktop) return _deliverDesktop(plan, clearShown);
    return Future.value();
  }

  Future<void> _deliverAndroid(
      List<Reminder> plan, bool clearShown, bool Function() isCurrent) async {
    var pending = const <int>[];
    if (clearShown) {
      await _plugin.cancelAll();
    } else if (plan.isEmpty) {
      await _plugin.cancelAllPendingNotifications();
    } else {
      pending = [
        for (final p in await _plugin.pendingNotificationRequests()) p.id,
      ];
    }
    final changes = androidChanges(plan, pending, DateTime.now(),
        modeChanged: _exactAlarmChanged);
    for (final id in changes.cancel) {
      await _plugin.cancel(id);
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
    for (final r in changes.set) {
      if (!isCurrent()) return;
      try {
        await _plugin.zonedSchedule(
          androidId(r),
          r.title,
          r.body,
          tz.TZDateTime.from(androidDue(r), tz.UTC),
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
    final generation = ++_generation;
    _timer?.cancel();
    _timer = null;
    _due = DueReminders(plan);
    Object? clearError;
    if (clearShown) {
      try {
        await _plugin.cancelAll();
      } catch (e) {
        clearError = e;
      }
    }
    // Keep the reminders even if clearing failed.
    if (generation == _generation) _arm(generation);
    if (clearError != null) throw clearError;
  }

  /// Wakes at the next due time, but at least every 15 seconds, so a clock
  /// jump after sleep is noticed.
  void _arm(int generation) {
    _timer?.cancel();
    _timer = null;
    final wait = _due.untilNext(DateTime.now());
    if (wait == null) return;
    const longest = Duration(seconds: 15);
    _timer = Timer(wait > longest ? longest : wait, () async {
      if (generation != _generation) return;
      final r = _due.takeDue(DateTime.now());
      if (r != null) await _showDesktop(r, generation);
      if (generation == _generation) _arm(generation);
    });
  }

  Future<void> _showDesktop(Reminder r, int generation) async {
    try {
      if (r.kind != ReminderKind.warning) {
        // The warning no longer applies once the phase has switched. Windows
        // can't cancel one by id without package identity, so clear all.
        try {
          if (Platform.isWindows) {
            await _plugin.cancelAll();
          } else {
            await _plugin.cancel(_warningId);
          }
        } catch (e) {
          _log('cancel the warning', e);
        }
      }
      if (generation != _generation) return;
      if (r.kind == ReminderKind.warning) {
        await _plugin.show(
            _warningId, r.title, r.body, _desktopWarningDetails(r));
      } else {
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

  /// What to tell the user if macOS or iOS won't show reminders, else null.
  Future<String?> appleProblem() async {
    final apple = this.apple;
    if (apple == null) return null;
    if (_initStarted) await _initDone.future;
    if (!_ready) return 'Could not initialize notifications.';
    try {
      if (await apple.hasPermission()) return null;
    } catch (e) {
      _log('check the notification permission', e);
    }
    return apple.permissionMessage;
  }

  /// Shows a test alert now. False if it could not be shown.
  Future<bool> showTest() async {
    if (!_ready) return false;
    const title = 'Test Notification';
    const body = 'If you see this, notifications are working!';
    try {
      if (apple != null) {
        await apple!.showTest(_testId, title, body);
        return true;
      }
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
      await _plugin.show(_testId, title, body, details);
      return true;
    } catch (e) {
      _log('show test notification', e);
      return false;
    }
  }

  static Future<PermissionState?> _readPlatformPermissions() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    return (
      notification: (await Permission.notification.status).isGranted,
      exactAlarm: (await Permission.scheduleExactAlarm.status).isGranted,
    );
  }

  void _log(String what, Object e) {
    // ignore: avoid_print
    print('[ERROR] Failed to $what: $e');
  }
}
