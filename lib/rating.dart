import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import 'android_timer.dart';

/// The store a build is made for, set by release.yml. Empty for every build
/// that doesn't come from a store, such as the APK on GitHub.
const String _store = String.fromEnvironment('STORE');

/// Rating Uptime on Google Play. Google's rules: the card may not be asked for
/// from a button, nor after a question of our own, so the button in Settings
/// opens the store page instead.
class Rating {
  Rating({
    @visibleForTesting bool? supported,
    Future<Map<String, Object?>> Function()? load,
    Future<void> Function()? ask,
    Future<void> Function()? openListing,
    DateTime Function() clock = DateTime.now,
  })  : supported =
            supported ?? (_store == 'play' && !kIsWeb && Platform.isAndroid),
        _load = load ?? loadSwitches,
        _ask = ask ?? askPlayForRating,
        _openListing = openListing ?? openPlayListing,
        _clock = clock;

  static const minSwitches = 10;
  static const minAge = Duration(days: 3);
  static const askAgainAfter = Duration(days: 90);

  /// Only in the build made for Google Play.
  final bool supported;
  final Future<Map<String, Object?>> Function() _load;
  final Future<void> Function() _ask;
  final Future<void> Function() _openListing;
  final DateTime Function() _clock;

  /// Asks for the card once the app has been used enough to judge it, if
  /// [isGoodMoment] still holds after looking that up. Never throws.
  Future<void> maybeAsk({required bool Function() isGoodMoment}) async {
    if (!supported || !isGoodMoment()) return;
    try {
      if (_isDue(await _load()) && isGoodMoment()) await _ask();
    } catch (e) {
      _log('ask for a rating', e);
    }
  }

  bool _isDue(Map<String, Object?> switches) {
    bool passed(Object? sinceMs, Duration wait) =>
        sinceMs is int &&
        _clock().difference(DateTime.fromMillisecondsSinceEpoch(sinceMs)) >=
            wait;
    final count = switches['count'];
    final asked = switches['askedMs'];
    return count is int &&
        count >= minSwitches &&
        passed(switches['firstMs'], minAge) &&
        (asked == null || passed(asked, askAgainAfter));
  }

  /// Never throws.
  Future<void> openListing() async {
    try {
      await _openListing();
    } catch (e) {
      _log('open the store page', e);
    }
  }
}

void _log(String what, Object e) {
  // ignore: avoid_print
  print('[ERROR] Failed to $what: $e');
}
