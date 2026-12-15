import 'package:Uptime/ios_timer_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // Microseconds matter: Delay compares exact phase end times.
  final start = DateTime.fromMicrosecondsSinceEpoch(1797364800123456);
  final state = IOSTimerState(
    phase: 'Stand',
    phaseStart: start,
    durationSeconds: 2100,
    remainingSeconds: 900,
    paused: true,
    walkCycles: 1,
    settings: {'sitMinutes': 45, 'walkEnabled': true},
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('restores what was saved', () async {
    await state.save();
    final loaded = (await IOSTimerState.load())!;
    expect(loaded.phase, 'Stand');
    expect(loaded.phaseStart, start);
    expect(loaded.durationSeconds, 2100);
    expect(loaded.remainingSeconds, 900);
    expect(loaded.paused, isTrue);
    expect(loaded.walkCycles, 1);
    expect(loaded.settings, {'sitMinutes': 45, 'walkEnabled': true});
  });

  test('restores nothing once cleared', () async {
    await state.save();
    await IOSTimerState.clear();
    expect(await IOSTimerState.load(), isNull);
  });

  test('ignores unreadable data', () async {
    SharedPreferences.setMockInitialValues({'ios_running_timer': '{"phase":1}'});
    expect(await IOSTimerState.load(), isNull);
  });
}
