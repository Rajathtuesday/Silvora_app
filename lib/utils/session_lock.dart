import 'package:flutter/widgets.dart';

import 'auto_lock_timer.dart';

/// When the vault locks (main.dart), as of 17 Dec 2026:
///
/// - the moment the phone's screen turns off, whether Silvora is on screen
///   or in the background ([screenOff]); and again on the next resume if
///   that news came while nobody was listening;
/// - on coming back after [after] or more away (Home, another app, the
///   file picker), measured on clocks that count the phone's sleep
///   (auto_lock_timer.dart).
///
/// A quick trip to another app and back does not ask for the password.
class SessionLock {
  SessionLock({
    required this.timer,
    required this.isUnlocked,
    required this.lock,
    required this.takeScreenOff,
    this.after = const Duration(minutes: 1),
  });

  final AutoLockTimer timer;
  final bool Function() isUnlocked;

  /// Wipes the key and shows the unlock screen.
  final void Function() lock;

  /// Whether the screen went off since the last ask (asking clears it).
  final Future<bool> Function() takeScreenOff;
  final Duration after;

  /// The screen turned off: lock now.
  void screenOff() {
    if (isUnlocked()) lock();
  }

  /// Follows the app's lifecycle. Returns true when it locked the vault.
  Future<bool> lifecycle(AppLifecycleState state) async {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      timer.markBackgrounded();
      return false;
    }
    if (state != AppLifecycleState.resumed) return false;
    // Both are read on every resume, locked or not, so neither the away
    // timer nor the screen-off news carries over into the next cycle.
    final awayTooLong = await timer.shouldLockOnResume(after);
    final screenWentOff = await takeScreenOff();
    if (isUnlocked() && (awayTooLong || screenWentOff)) {
      lock();
      return true;
    }
    return false;
  }
}
