import 'dart:convert';

import 'package:Uptime/timer/alert_schedule.dart';
import 'package:Uptime/timer/timer_session.dart';
import 'package:Uptime/timer/timer_store.dart';

typedef Commit = ({
  int base,
  TimerSession? session,
  AlertSchedule schedule,
  DateTime plannedAt,
  bool clearShown,
  Alert? show,
});

/// What Android keeps: one session and revision that several writers share.
class FakeBackend {
  String? raw;
  int revision = 0;
  final stores = <FakeSharedStore>[];

  /// False holds back `changed`, as when it is still on its way.
  bool notify = true;

  TimerSession? get session => raw == null
      ? null
      : TimerSession.fromJson(jsonDecode(raw!) as Map<String, Object?>);

  FakeSharedStore open() {
    final store = FakeSharedStore(this);
    stores.add(store);
    return store;
  }
}

class FakeSharedStore extends MemoryTimerStore implements SharedTimerStore {
  FakeSharedStore(this.backend);

  final FakeBackend backend;

  /// Those that were saved.
  final commits = <Commit>[];
  int attempts = 0;
  bool failLoad = false;

  /// Runs before each commit is tried; may throw.
  Future<void> Function()? beforeCommit;
  void Function()? _onChanged;

  @override
  set onChanged(void Function()? callback) => _onChanged = callback;

  @override
  Future<StoredSession> load() async {
    if (failLoad) throw Exception('cannot read');
    return (session: backend.session, revision: backend.revision);
  }

  @override
  Future<int?> commit({
    required int base,
    required TimerSession? session,
    required AlertSchedule schedule,
    required DateTime plannedAt,
    bool clearShown = true,
    Alert? show,
  }) async {
    attempts++;
    await beforeCommit?.call();
    if (base != backend.revision) return null;
    backend.raw = session == null ? null : jsonEncode(session.toJson());
    backend.revision++;
    commits.add((
      base: base,
      session: session,
      schedule: schedule,
      plannedAt: plannedAt,
      clearShown: clearShown,
      show: show,
    ));
    if (backend.notify) {
      for (final other in backend.stores) {
        if (other != this) other._onChanged?.call();
      }
    }
    return backend.revision;
  }

  @override
  Future<TimerSession?> loadSession() => throw UnsupportedError('use load');

  @override
  Future<void> saveSession(TimerSession? session) =>
      throw UnsupportedError('use commit');
}
