import 'dart:io';

/// Only the first running copy of the app on Windows or Linux may save
/// anything, so a second copy can't overwrite the first copy's data.
class InstanceLock {
  /// False once another copy holds the lock.
  static bool isPrimary = true;

  // Held, never closed: the lock lasts as long as the process.
  static RandomAccessFile? _file;

  /// Takes an exclusive, non-blocking lock on `uptime.lock`. Failing to lock
  /// means another copy is running; failing to open the file leaves
  /// [isPrimary] true.
  static void acquire() {
    if (!Platform.isWindows && !Platform.isLinux) return;
    if (_file != null) return;
    final RandomAccessFile file;
    try {
      final dir = (Platform.isWindows
              ? Platform.environment['LOCALAPPDATA']
              : Platform.environment['XDG_RUNTIME_DIR']) ??
          Directory.systemTemp.path;
      file = File('$dir${Platform.pathSeparator}uptime.lock')
          .openSync(mode: FileMode.append);
    } catch (e) {
      print('[ERROR] Failed to open the instance lock file: $e');
      return;
    }
    try {
      file.lockSync(FileLock.exclusive);
      _file = file;
    } catch (_) {
      isPrimary = false;
      file.closeSync();
    }
  }
}
