import 'dart:convert';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'timer/alert_schedule.dart';
import 'timer/alert_tap.dart';
import 'timer/timer_session.dart';
import 'timer/timer_store.dart';
import 'timer/widget_plan.dart';

/// The other end is TimerChannel.kt.
const _channel = MethodChannel('com.rooday.uptime/timer');

const _maxConflicts = 10;

void _log(String what, Object e) {
  // ignore: avoid_print
  print('[ERROR] Failed to $what: $e');
}

/// Keeps the session and its alerts on the Android side, which the app and
/// [timerBackgroundMain] share. Settings stay in shared preferences; only the
/// app writes those.
class AndroidTimerStore extends PrefsTimerStore implements SharedTimerStore {
  AndroidTimerStore({
    DateTime Function() clock = DateTime.now,
    @visibleForTesting Future<void> Function()? cancelOld,
  })  : _clock = clock,
        _cancelOld = cancelOld ?? FlutterLocalNotificationsPlugin().cancelAll;

  final DateTime Function() _clock;
  final Future<void> Function() _cancelOld;

  /// The session as last loaded or committed here.
  TimerSession? _last;

  /// True if nothing had been saved here before this launch.
  bool get startedEmpty => _startedEmpty;
  bool _startedEmpty = false;

  /// Takes over the timer alpha.8 saved if nothing has been saved here yet.
  @override
  Future<StoredSession> load() async => await _read() ?? await _takeOver();

  /// Null if nothing readable was ever saved.
  Future<StoredSession?> _read() async {
    final stored = (await _channel.invokeMapMethod<String, Object?>('load'))!;
    if (stored['exists'] != true) return null;
    _last = decodeSession(stored['session']);
    return (session: _last, revision: stored['revision']! as int);
  }

  Future<StoredSession> _takeOver() async {
    _startedEmpty = true;
    final plannedAt = _clock();
    // Throws here if the old timer can't be read, before anything is changed.
    await SharedPreferences.getInstance();
    try {
      await _cancelOld();
    } catch (e) {
      _log('cancel the old reminders', e);
    }
    final session = await super.loadSession();
    final int? revision;
    try {
      revision = await commit(
        base: 0,
        session: session,
        schedule: session == null
            ? AlertSchedule.empty
            : planAlerts(session, plannedAt),
        plannedAt: plannedAt,
      );
    } catch (e) {
      _log('save the alpha.8 timer', e);
      return (session: session, revision: 0);
    }
    try {
      await super.saveSession(null);
    } catch (e) {
      _log('remove the alpha.8 timer', e);
    }
    if (revision != null) return (session: session, revision: revision);
    // The other writer took it over first.
    return await _read() ?? (session: null, revision: 0);
  }

  /// Saved by [_takeOver] instead.
  @override
  Future<TimerSession?> loadUnversioned(Map<String, Object?> json) async =>
      TimerSession.fromAlpha8(json, _clock());

  @override
  Future<int?> commit({
    required int base,
    required TimerSession? session,
    required AlertSchedule schedule,
    required DateTime plannedAt,
    bool clearShown = true,
    Alert? show,
  }) async {
    final revision = await _channel.invokeMethod<int>('commit', {
      'base': base,
      'session': session == null ? null : encodeSession(session),
      'schedule': jsonEncode(schedule.toJson()),
      'plannedMs': plannedAt.millisecondsSinceEpoch,
      'clearShown': clearShown,
      'show': show == null ? null : jsonEncode(show.toJson()),
      'widget': session == null
          ? null
          : jsonEncode(planWidget(session, plannedAt).toJson()),
    });
    if (revision == null) return null;
    final before = _last?.at(plannedAt).phase;
    _last = session;
    if (before != null && session != null && session.phase != before) {
      // Not awaited: counting must not hold up the timer.
      _channel.invokeMethod<void>('addSwitch').catchError(
          (Object e) => _log('count a switch', e));
    }
    return revision;
  }

  /// Plans what the widget shows for a timer saved before there was one.
  Future<void> addWidgetPlan() async {
    final stored = await load();
    final session = stored.session;
    if (session == null) return;
    await _channel.invokeMethod<void>('saveWidgetPlan', {
      'base': stored.revision,
      'widget': jsonEncode(planWidget(session, _clock()).toJson()),
    });
  }

  @override
  set onChanged(void Function()? callback) {
    _channel.setMethodCallHandler(callback == null
        ? null
        : (call) async {
            if (call.method == 'changed') callback();
          });
  }

  @override
  Future<TimerSession?> loadSession() async => (await load()).session;

  @override
  Future<void> saveSession(TimerSession? session) =>
      throw UnsupportedError('Use commit: the session has another writer.');
}

/// Sets the alarm for the next alert again, in case it was lost. Never throws.
Future<void> repairAndroidReminders() async {
  try {
    await _channel.invokeMethod<void>('repair');
  } catch (e) {
    _log('repair the reminders', e);
  }
}

/// Whether Android has a page for exact alarms. Before Android 12 there is
/// none, and they are always allowed.
Future<bool> hasExactAlarmSetting() async =>
    await _channel.invokeMethod<bool>('hasExactAlarmSetting') ?? false;

/// Opens Android's exact alarm page for Uptime, whether or not it is allowed.
Future<void> openExactAlarmSetting() =>
    _channel.invokeMethod<void>('openExactAlarmSetting');

/// What SwitchCount.kt has counted.
Future<Map<String, Object?>> loadSwitches() async =>
    await _channel.invokeMapMethod<String, Object?>('switches') ?? const {};

/// Asks Play to show its rating card. Play may show nothing.
Future<void> askPlayForRating() => _channel.invokeMethod<void>('askForRating');

/// Opens Uptime's page in the Play Store.
Future<void> openPlayListing() => _channel.invokeMethod<void>('openListing');

/// Whether the launcher lets an app offer its widget. From Android 8.
Future<bool> canAddAndroidWidget() async =>
    await _channel.invokeMethod<bool>('canAddWidget') ?? false;

/// Asks the launcher to add the widget; it asks the user.
Future<void> addAndroidWidget() => _channel.invokeMethod<void>('addWidget');

/// Shows a test alert now. False if it could not be shown.
Future<bool> showAndroidTest(String title, String body) async =>
    await _channel
        .invokeMethod<bool>('showTest', {'title': title, 'body': body}) ??
    false;

/// Reads, applies, commits, and retries on a conflict. A stale tap saves
/// nothing. Never throws.
Future<void> handleTap(SharedTimerStore store, AlertTap tap) async {
  try {
    for (var i = 0; i <= _maxConflicts; i++) {
      final stored = await store.load();
      final settings = tap.action == AlertAction.start
          ? await store.loadSettings()
          : const TimerSettings();
      final result = applyWidgetTap(stored.session, tap, settings);
      if (result == null) return;
      final next = result.session;
      final revision = await store.commit(
        base: stored.revision,
        session: next,
        schedule: next == null ? AlertSchedule.empty : planAlerts(next, tap.at),
        plannedAt: tap.at,
        show: next == null ? null : alertAfter(tap, next, tap.at),
      );
      if (revision != null) return;
    }
    throw StateError('another writer was first every time');
  } catch (e) {
    _log('apply "${tap.action.id}" from an alert or the widget', e);
  }
}

/// Run by BackgroundTimer.kt in an engine without a screen. Answers one request
/// at a time, each with `backgroundDone`, whatever became of it.
@pragma('vm:entry-point')
Future<void> timerBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  final store = AndroidTimerStore();
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'tap':
        final tap = _decodeTap(call.arguments);
        if (tap != null) await handleTap(store, tap);
      case 'takeOver':
        try {
          await store.load();
        } catch (e) {
          _log('take over the alpha.8 timer', e);
        }
      case 'planWidget':
        try {
          await store.addWidgetPlan();
        } catch (e) {
          _log('plan the widget', e);
        }
      default:
        return; // `changed`: nothing is kept here.
    }
    await _channel.invokeMethod<void>('backgroundDone');
  });
  await _channel.invokeMethod<void>('backgroundReady');
}

AlertTap? _decodeTap(Object? args) {
  if (args
      case {
        'action': final String action,
        'control': final String control,
        'phaseEndMs': final int phaseEndMs,
        'atMs': final int atMs,
      }) {
    return AlertTap.decode('$action|$control|$phaseEndMs',
        DateTime.fromMillisecondsSinceEpoch(atMs));
  }
  return null;
}
