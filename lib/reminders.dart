import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'android_timer.dart' show showAndroidTest;
import 'apple_reminders.dart';
import 'phase_image.dart';
import 'timer/alert_schedule.dart';
import 'timer/alert_tap.dart';
import 'timer/timer_controller.dart';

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

typedef ReminderDelivery = Future<void> Function(
    AlertSchedule schedule, bool clearShown, Alert? show);

/// Delivers alerts by in-app timers on Windows, Linux and macOS. iOS is given
/// them ahead of time. On Android the timer store delivers them and [follow]
/// does nothing.
class Reminders implements ReminderSink {
  Reminders({
    DateTime Function() clock = DateTime.now,
    @visibleForTesting Future<void> Function()? initPlatform,
    @visibleForTesting ReminderDelivery? deliver,
    @visibleForTesting FlutterLocalNotificationsPlugin? plugin,
    @visibleForTesting AppleReminders? apple,
  })  : apple = apple ?? AppleReminders.forPlatform(),
        _clock = clock,
        _initPlatformOverride = initPlatform,
        _deliverOverride = deliver,
        _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  /// Null except on macOS and iOS.
  final AppleReminders? apple;

  /// Alerts are given to the system ahead of time and can run out, so they have
  /// to be planned again whenever the app comes back to the front.
  bool get plansAhead => apple?.isIOS ?? false;
  final DateTime Function() _clock;
  final Future<void> Function()? _initPlatformOverride;
  final ReminderDelivery? _deliverOverride;
  final FlutterLocalNotificationsPlugin _plugin;

  // One for every alert, as each replaces the last.
  static const _alertId = 0;
  static const _testId = 999;

  final LatestOnly _queue = LatestOnly();
  final Completer<void> _initDone = Completer<void>();
  AlertSchedule? _lastFollowed;
  AlertSchedule _schedule = AlertSchedule.empty;
  // Alerts due up to here have been shown, or were missed for good.
  late DateTime _handled = _clock();
  Timer? _timer;
  // Bumped by each desktop schedule, so a timer or alert of an older one stops.
  int _generation = 0;
  bool _initStarted = false;
  bool _ready = false;
  // Set by every call that asked to clear shown alerts, and cleared once a
  // job has done so. A call that is dropped or overtaken can't lose it.
  bool _clearPending = false;
  // The alert to show at once, until a job takes it or a call clears it.
  Alert? _showPending;
  void Function(AlertTap tap) _onTap = (_) {};
  void Function() _onOpen = () {};

  bool get isReady => _ready;

  bool get _isAndroid => !kIsWeb && Platform.isAndroid;
  bool get _isDesktop => apple != null
      ? !apple!.isIOS
      : !kIsWeb && (Platform.isWindows || Platform.isLinux);

  /// Never throws. On failure [isReady] stays false and every call to
  /// [follow] completes without doing anything.
  Future<void> init({
    required void Function(AlertTap tap) onTap,
    required void Function() onOpen,
  }) async {
    if (_initStarted) return _initDone.future;
    _initStarted = true;
    _onTap = onTap;
    _onOpen = onOpen;
    try {
      final override = _initPlatformOverride;
      if (override != null) {
        await override();
        _ready = true;
      } else if (apple != null) {
        await apple!.setUp(_onResponse);
        _ready = true;
        // Not awaited: the prompt can stay open indefinitely.
        unawaited(_askApple());
      } else if (_isAndroid) {
        _ready = true;
      } else if (_isDesktop) {
        await _initDesktop();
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

  /// Without permission iOS refuses alerts, so they are given again after.
  Future<void> _askApple() async {
    final allowed = await apple!.requestPermission();
    final last = _lastFollowed;
    if (allowed && plansAhead && last != null) {
      await follow(last, clearShown: false);
    }
  }

  Future<void> _initDesktop() async {
    final bool? initialized;
    if (Platform.isWindows) {
      initialized = await _plugin.initialize(
        const InitializationSettings(
          windows: WindowsInitializationSettings(
            appName: 'Uptime',
            appUserModelId: 'com.example.Uptime',
            guid: '91ed2d00-88a5-4d3a-952c-19df33332fbc',
          ),
        ),
        onDidReceiveNotificationResponse: _onResponse,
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
  }

  void _onResponse(NotificationResponse response) {
    // Buttons report their id in actionId (Windows: in payload as well).
    final tap = apple != null
        ? apple!.tapOf(response)
        : AlertTap.decode(response.actionId ?? response.payload, _clock());
    if (tap != null) {
      _onTap(tap);
    } else {
      _onOpen();
    }
  }

  /// Shows none of the alerts in [schedule] that are already past.
  @override
  Future<void> follow(AlertSchedule schedule,
      {bool clearShown = true, Alert? show}) {
    final received = _clock();
    _lastFollowed = schedule;
    apple?.cancelTopUp();
    if (clearShown) {
      _clearPending = true;
      _showPending = null;
    }
    if (show != null) _showPending = show;
    return _queue.run((isCurrent) async {
      await _initDone.future;
      if (!_ready || !isCurrent()) return;
      final clear = _clearPending;
      final showNow = _showPending;
      _clearPending = false;
      _showPending = null;
      try {
        final override = _deliverOverride;
        if (override != null) {
          await override(schedule, clear, showNow);
        } else if (_isDesktop) {
          await _deliverDesktop(schedule, clear, showNow, received);
        } else if (plansAhead) {
          await apple!.deliverAhead(
            schedule,
            clearShown: clear,
            show: showNow,
            received: received,
            topUp: () => follow(schedule, clearShown: false),
          );
        }
      } catch (e) {
        // The clear may not have happened; leave it for the next job.
        if (clear) _clearPending = true;
        _log('update reminders', e);
      }
    });
  }

  Future<void> _deliverDesktop(AlertSchedule schedule, bool clearShown,
      Alert? show, DateTime received) async {
    final generation = ++_generation;
    _timer?.cancel();
    _timer = null;
    _schedule = schedule;
    _handled = received;
    Object? clearError;
    if (clearShown) {
      try {
        await _plugin.cancelAll();
      } catch (e) {
        clearError = e;
      }
    }
    // Keep the alerts even if clearing failed.
    if (show != null) await _showDesktop(show, generation);
    _arm(generation);
    if (clearError != null) throw clearError;
  }

  /// Wakes at the next alert, but at least every 15 seconds, so a clock jump
  /// after sleep is noticed. Then only the latest alert due is shown.
  void _arm(int generation) {
    final now = _clock();
    // From what was handled, not from now: an alert may have come due since,
    // and is then shown at once.
    final next = _schedule.nextAfter(_handled.isAfter(now) ? now : _handled);
    if (next == null) return;
    final wait = next.difference(now);
    const longest = Duration(seconds: 15);
    _timer = Timer(wait > longest ? longest : wait, () async {
      if (generation != _generation) return;
      final now = _clock();
      final alert = _schedule.due(now, handled: _handled);
      _handled = now;
      if (alert != null) await _showDesktop(alert, generation);
      if (generation == _generation) _arm(generation);
    });
  }

  Future<void> _showDesktop(Alert alert, int generation) async {
    try {
      // The last alert no longer applies. Windows can't cancel one by id
      // without package identity, so clear all.
      try {
        if (apple == null && Platform.isWindows) {
          await _plugin.cancelAll();
        } else {
          await _plugin.cancel(_alertId);
        }
      } catch (e) {
        _log('cancel the last reminder', e);
      }
      if (generation != _generation) return;
      final body = alert.body(_clock());
      if (apple != null) {
        await apple!.show(_alertId, alert, body,
            isCurrent: () => generation == _generation);
      } else {
        await _plugin.show(_alertId, alert.title, body, _desktopDetails(alert));
      }
    } catch (e) {
      _log('show "${alert.title}"', e);
    }
  }

  NotificationDetails _desktopDetails(Alert alert) {
    final buttons = [
      for (final a in alert.actions)
        (
          label: a.label,
          id: AlertTap(
            action: a.action,
            control: alert.control,
            phaseEndMs: alert.phaseEnd.millisecondsSinceEpoch,
            at: alert.at,
          ).encode(),
        ),
    ];
    final image = phaseImageFile(alert.icon);
    return NotificationDetails(
      windows: WindowsNotificationDetails(
        images: [
          if (image != null)
            WindowsImage(
              Uri.file(image, windows: true),
              altText: alert.icon.label,
              placement: WindowsImagePlacement.appLogoOverride,
            ),
        ],
        actions: [
          for (final b in buttons)
            WindowsAction(content: b.label, arguments: b.id),
        ],
      ),
      linux: LinuxNotificationDetails(
        icon: AssetsLinuxIcon(phaseImageAsset(alert.icon)),
        actions: [
          for (final b in buttons)
            LinuxNotificationAction(key: b.id, label: b.label),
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
      if (_isAndroid) return await showAndroidTest(title, body);
      if (!_isDesktop) return false;
      const details = NotificationDetails(
        windows: WindowsNotificationDetails(),
        linux: LinuxNotificationDetails(),
      );
      await _plugin.show(_testId, title, body, details);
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
