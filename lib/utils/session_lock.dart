import 'package:flutter/widgets.dart';

import 'auto_lock_timer.dart';

/// When the vault locks (main.dart), as of 17 Dec 2026:
///
/// - the moment the phone's screen turns off, whether Silvora is on screen
///   or in the background ([screenOff]); and again on the next resume if
///   that news came while nobody was listening;
/// - on coming back after [after] or more away (Home, another app),
///   measured on clocks that count the phone's sleep (auto_lock_timer.dart);
/// - on coming back from Silvora's own file picker ([picking]) after
///   [afterPicking] or more: choosing several files easily takes more than a
///   minute, and locking behind the picker threw the choice away.
///
/// A quick trip to another app and back does not ask for the password.
class SessionLock {
  SessionLock({
    required this.timer,
    required this.isUnlocked,
    required this.lock,
    required this.takeScreenOff,
    this.after = const Duration(minutes: 1),
    this.afterPicking = const Duration(minutes: 10),
  });

  final AutoLockTimer timer;
  final bool Function() isUnlocked;

  /// Wipes the key and shows the unlock screen.
  final void Function() lock;

  /// Whether the screen went off since the last ask (asking clears it).
  final Future<bool> Function() takeScreenOff;
  final Duration after;
  final Duration afterPicking;

  /// The app's lock (set in main.dart), for screens that open a picker.
  static SessionLock? active;

  /// [picking] on the app's lock, or just [pick] when there is none.
  static Future<T> whilePicking<T>(Future<T> Function() pick) =>
      active?.picking(pick) ?? pick();

  /// Silvora's own picker was opened and the resume that ends that trip has
  /// not been read yet.
  bool _picking = false;

  /// The app left the screen while [_picking] (the picker really opened).
  bool _pickerTookScreen = false;

  /// Runs [pick], a system file picker Silvora opens itself, under the
  /// longer [afterPicking] limit. The screen turning off still locks at once.
  Future<T> picking<T>(Future<T> Function() pick) async {
    _picking = true;
    _pickerTookScreen = false;
    try {
      return await pick();
    } finally {
      // Normally the resume reads and clears the flag. If the picker never
      // took the screen (it failed to open), clear it here so the next
      // ordinary trip away keeps the one minute rule.
      if (!_pickerTookScreen) _picking = false;
    }
  }

  /// The screen turned off: lock now.
  void screenOff() {
    if (isUnlocked()) lock();
  }

  /// Follows the app's lifecycle. Returns true when it locked the vault.
  Future<bool> lifecycle(AppLifecycleState state) async {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      if (_picking) _pickerTookScreen = true;
      timer.markBackgrounded();
      return false;
    }
    if (state != AppLifecycleState.resumed) return false;
    final limit = _picking ? afterPicking : after;
    _picking = false;
    _pickerTookScreen = false;
    // Both are read on every resume, locked or not, so neither the away
    // timer nor the screen-off news carries over into the next cycle.
    final awayTooLong = await timer.shouldLockOnResume(limit);
    final screenWentOff = await takeScreenOff();
    if (isUnlocked() && (awayTooLong || screenWentOff)) {
      lock();
      return true;
    }
    return false;
  }
}
