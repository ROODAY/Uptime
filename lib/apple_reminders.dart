import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'apple_timer_stores.dart';
import 'ios_notifications.dart';
import 'macos_notifications.dart';
import 'timer/timer_controller.dart';
import 'timer/timer_session.dart';
import 'timer/timer_store.dart';

/// Connects the timer to the macOS or iOS notifications. These follow the
/// session as it changes instead of taking a plan of alerts.
abstract class AppleReminders implements SessionFollower {
  AppleReminders(this._clock);

  /// Null on other platforms.
  static AppleReminders? forPlatform() {
    if (kIsWeb) return null;
    if (Platform.isMacOS) return MacOSSessionReminders();
    if (Platform.isIOS) return IOSSessionReminders();
    return null;
  }

  final DateTime Function() _clock;
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  TimerSession? _session;
  bool _ready = false;
  void Function(int amount) _onDelay = (_) {};
  void Function(int amount, int phaseEndMs) _onSnooze = (_, __) {};
  void Function() _onOpen = () {};

  TimerStore get store;

  /// Where to turn notifications on.
  String get permissionMessage;

  Future<bool> hasPermission();

  /// Throws if the plugin can't be set up. Never waits for the prompt. macOS
  /// uses [onDelay], for the current phase, even paused; iOS uses [onSnooze].
  Future<void> init({
    required void Function(int amount) onDelay,
    required void Function(int amount, int phaseEndMs) onSnooze,
    required void Function() onOpen,
  }) {
    _onDelay = onDelay;
    _onSnooze = onSnooze;
    _onOpen = onOpen;
    return _setUp();
  }

  Future<void> _setUp();

  /// Reports a tap on a Delay button, if it still counts.
  void _delay(NotificationResponse response, int amount);

  Future<void> showTest(int id, String title, String body) => _plugin.show(
        id,
        title,
        body,
        const NotificationDetails(
          macOS: DarwinNotificationDetails(),
          iOS: DarwinNotificationDetails(),
        ),
      );

  void _onResponse(NotificationResponse response) {
    switch (response.actionId) {
      case 'delay5':
        _delay(response, 5);
      case 'delay10':
        _delay(response, 10);
      default:
        _onOpen();
    }
  }

  void _cancelAll() {
    _plugin.cancelAll().catchError((Object error) {
      debugPrint('[ERROR] Failed to clear reminders: $error');
    });
  }
}

class MacOSSessionReminders extends AppleReminders {
  MacOSSessionReminders({DateTime Function() clock = DateTime.now})
      : super(clock);

  late final MacOSReminders _macOS = MacOSReminders(_plugin);

  @override
  final TimerStore store = MacOSTimerStore();

  /// The Mac may have slept: nobody was there for the phases missed.
  @override
  CatchUp get catchUp => CatchUp.onePhase;

  @override
  String get permissionMessage =>
      'Enable Uptime in System Settings → Notifications for reminders.';

  @override
  Future<bool> hasPermission() => _macOS.hasPermission();

  @override
  Future<void> _setUp() async {
    // Returns false even on success, as it isn't asked to prompt.
    await _plugin.initialize(
      macOSSettings,
      onDidReceiveNotificationResponse: _onResponse,
    );
    _ready = true;
    // macOS can leave the prompt pending indefinitely.
    unawaited(_macOS.requestPermission());
  }

  @override
  Future<void> showTest(int id, String title, String body) async {
    // Otherwise macOS can silently update the previous test in history.
    await _plugin.cancel(id);
    await super.showTest(id, title, body);
  }

  @override
  void follow(TimerSession? session, SessionEvent event) {
    _session = session;
    if (!_ready) return;
    switch (event) {
      case SessionEvent.changed:
        _macOS.reset();
        _cancelAll();
      case SessionEvent.phaseEnded:
        // The warning check waits, so a warning can't come before the switch.
        unawaited(
            _macOS.switchPhase(session!.phase.label).then((_) => _checkWarning()));
        return;
      case SessionEvent.paused:
      case SessionEvent.resumed:
      case SessionEvent.tick:
      case SessionEvent.returned:
        break;
    }
    _checkWarning();
  }

  void _checkWarning() {
    final s = _session;
    if (s == null || s.isPaused || !s.settings.warningEnabled) return;
    unawaited(_macOS.checkWarning(
      phase: s.phase.label,
      remaining: _wholeSeconds(s.remaining(_clock())),
      warningTime: s.settings.warningTime,
      useSeconds: s.settings.useSeconds,
    ));
  }

  @override
  void _delay(NotificationResponse response, int amount) {
    final s = _session;
    // At zero the phase has ended, though no tick has noticed yet.
    if (s == null || s.remaining(_clock()) == Duration.zero) return;
    if (_macOS.isCurrentWarning(response)) _onDelay(amount);
  }
}

class IOSSessionReminders extends AppleReminders {
  IOSSessionReminders({DateTime Function() clock = DateTime.now})
      : store = IOSTimerStore(clock: clock),
        super(clock);

  late final IOSReminders _iOS = IOSReminders(_plugin);

  @override
  final TimerStore store;

  /// iOS has already shown the alerts of the phases missed.
  @override
  CatchUp get catchUp => CatchUp.everyPhase;

  @override
  String get permissionMessage =>
      'Enable notifications for Uptime in Settings for reminders.';

  @override
  Future<bool> hasPermission() => _iOS.hasPermission();

  @override
  Future<void> _setUp() async {
    // Returns false even on success, as it isn't asked to prompt.
    await _plugin.initialize(
      iOSSettings,
      onDidReceiveNotificationResponse: _onResponse,
    );
    final launch = await _plugin.getNotificationAppLaunchDetails();
    // Rebuild the schedule left by the previous launch.
    await _plugin.cancelAll();
    _ready = true;
    final response = launch?.notificationResponse;
    if (launch?.didNotificationLaunchApp == true && response != null) {
      _onResponse(response);
    }
    _sync();
    unawaited(_iOS.requestPermission());
  }

  @override
  void follow(TimerSession? session, SessionEvent event) {
    final previous = _session;
    _session = session;
    if (!_ready) return;
    switch (event) {
      case SessionEvent.tick:
        return;
      case SessionEvent.changed:
      case SessionEvent.paused:
        _iOS.reset();
        _cancelAll();
      case SessionEvent.phaseEnded:
        for (var s = previous!;
            s.phaseEndsAt!.isBefore(session!.phaseEndsAt!);
            s = s.onPhaseEnd()) {
          _iOS.phaseCompleted();
        }
      case SessionEvent.resumed:
      case SessionEvent.returned:
        break;
    }
    _sync();
  }

  /// Schedules whatever is missing. Does nothing without a running session.
  void _sync() {
    final s = _session;
    final end = s?.phaseEndsAt;
    if (s == null || end == null) return;
    final settings = s.settings;
    final remaining = _wholeSeconds(s.remaining(_clock()));
    unawaited(_iOS.sync(
      planPhases(
        phase: s.phase.label,
        // When the phase really started doesn't matter, only that it has.
        start: end.subtract(Duration(seconds: remaining)),
        durationSeconds: remaining,
        walkCycles: s.walkCycles,
        walkEnabled: settings.walkEnabled,
        walkFrequency: settings.walkFrequency,
        secondsFor: (label) => settings
            .lengthOf(Phase.values.firstWhere((p) => p.label == label))
            .inSeconds,
      ),
      warningSeconds: settings.warningEnabled
          ? settings.units(settings.warningTime).inSeconds
          : null,
      useSeconds: settings.useSeconds,
    ));
  }

  @override
  void _delay(NotificationResponse response, int amount) {
    // The app may have been suspended: catch up before checking the phase.
    // Null while paused.
    final end = _session?.at(_clock(), catchUp: catchUp).phaseEndsAt;
    if (end != null && isWarningFor(response, end)) {
      _onSnooze(amount, end.millisecondsSinceEpoch);
    }
  }
}

/// Rounds up, like the countdown on screen.
int _wholeSeconds(Duration d) => (d.inMilliseconds + 999) ~/ 1000;
