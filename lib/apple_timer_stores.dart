import 'ios_notifications.dart' show plannedPhaseCount;
import 'ios_timer_state.dart';
import 'timer/timer_session.dart';
import 'timer/timer_store.dart';

/// Remembers settings only: quitting on macOS ends the timer.
class MacOSTimerStore extends PrefsTimerStore {
  @override
  Future<TimerSession?> loadSession() async => null;

  @override
  Future<void> saveSession(TimerSession? session) async {}
}

/// Also takes over a timer saved by v0.1.0-alpha.7, and drops an abandoned one.
class IOSTimerStore extends PrefsTimerStore {
  IOSTimerStore({DateTime Function() clock = DateTime.now}) : _clock = clock;

  final DateTime Function() _clock;
  late final Future<void> _imported = _import();

  @override
  Future<TimerSettings> loadSettings() async {
    await _imported;
    return super.loadSettings();
  }

  /// Null once every phase scheduled at the last save has passed.
  @override
  Future<TimerSession?> loadSession() async {
    await _imported;
    final session = await super.loadSession();
    if (session == null || session.isPaused) return session;
    var last = session;
    for (var i = 1; i < plannedPhaseCount; i++) {
      last = last.onPhaseEnd();
    }
    if (_clock().isBefore(last.phaseEndsAt!)) return session;
    await saveSession(null);
    return null;
  }

  Future<void> _import() async {
    try {
      try {
        final old = await IOSTimerState.load();
        if (old != null) {
          final session = _convert(old);
          await saveSettings(session.settings);
          await saveSession(session);
        }
      } catch (e) {
        // ignore: avoid_print
        print('[ERROR] Failed to import the saved timer: $e');
      }
      await IOSTimerState.clear();
    } catch (e) {
      // ignore: avoid_print
      print('[ERROR] Failed to clear the imported timer: $e');
    }
  }

  static TimerSession _convert(IOSTimerState old) {
    final start = old.phaseStart.toUtc();
    return TimerSession.fromJson({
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
