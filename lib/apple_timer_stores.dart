import 'package:shared_preferences/shared_preferences.dart';

import 'ios_timer_state.dart';
import 'timer/timer_session.dart';
import 'timer/timer_store.dart';

/// Up to v0.1.0-alpha.14, macOS and iOS always saved confirming as off, without
/// offering it. That was nobody's choice, so it starts on.
class AppleTimerStore extends PrefsTimerStore {
  AppleTimerStore({super.clock});

  static const _confirmOfferedKey = 'confirm_offered';

  @override
  Future<TimerSettings> loadSettings() async {
    final settings = await super.loadSettings();
    final prefs = await SharedPreferences.getInstance();
    return prefs.get(_confirmOfferedKey) == true
        ? settings
        : settings.copyWith(confirmSwitches: true);
  }

  @override
  Future<void> saveSettings(TimerSettings settings) async {
    await super.saveSettings(settings);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_confirmOfferedKey, true);
  }
}

/// Also takes over a timer saved by v0.1.0-alpha.7.
class IOSTimerStore extends AppleTimerStore {
  IOSTimerStore({super.clock});

  late final Future<void> _imported = _import();

  // What was imported but not saved yet.
  TimerSettings? _unsavedSettings;
  TimerSession? _unsavedSession;

  @override
  Future<TimerSettings> loadSettings() async {
    await _imported;
    return _unsavedSettings ?? await super.loadSettings();
  }

  @override
  Future<TimerSession?> loadSession() async {
    await _imported;
    return _unsavedSession ?? await super.loadSession();
  }

  /// alpha.8 had no 8-hour limit here, and phases still end by themselves.
  @override
  Future<TimerSession?> loadUnversioned(Map<String, Object?> json) async =>
      TimerSession.fromUnversioned(json);

  @override
  Future<void> saveSettings(TimerSettings settings) async {
    await super.saveSettings(settings);
    _unsavedSettings = null;
  }

  /// Also finishes an import that could not be saved earlier, as the old timer
  /// would otherwise come back on the next launch.
  @override
  Future<void> saveSession(TimerSession? session) async {
    final settings = _unsavedSettings;
    if (settings != null) await saveSettings(settings);
    await super.saveSession(session);
    if (_unsavedSession == null) return;
    _unsavedSession = null;
    await _clearOld();
  }

  Future<void> _import() async {
    final TimerSession session;
    try {
      final old = await IOSTimerState.load();
      if (old == null) return await _clearOld(); // Missing or unreadable.
      session = _convert(old);
    } catch (e) {
      _log('read the old timer', e);
      return _clearOld();
    }
    // As when saved: developer options are not kept in settings.
    _unsavedSettings = session.settings
        .copyWith(useSeconds: false, confirmSwitches: true);
    _unsavedSession = session;
    try {
      await saveSession(session);
    } catch (e) {
      _log('import the old timer', e);
    }
  }

  Future<void> _clearOld() async {
    try {
      await IOSTimerState.clear();
    } catch (e) {
      _log('clear the old timer', e);
    }
  }

  void _log(String what, Object e) {
    // ignore: avoid_print
    print('[ERROR] Failed to $what: $e');
  }

  static TimerSession _convert(IOSTimerState old) {
    final start = old.phaseStart.toUtc();
    return TimerSession.fromUnversioned({
      'settings': {
        ...old.settings,
        // Phases were saved by label.
        'startPhase': '${old.settings['startPhase']}'.toLowerCase(),
      },
      'phase': old.phase.toLowerCase(),
      'walkCycles': old.walkCycles,
      'phaseEndsAt': old.paused
          ? null
          : start.add(Duration(seconds: old.durationSeconds)).toIso8601String(),
      'pausedRemainingMs': old.paused ? old.remainingSeconds * 1000 : null,
      'lastControlAt': start.toIso8601String(),
    });
  }
}
