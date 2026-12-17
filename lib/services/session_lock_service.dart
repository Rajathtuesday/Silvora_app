// lib/services/session_lock_service.dart
import 'package:flutter/services.dart';

/// The phone's side of the auto-lock (MainActivity.kt, "silvora/session_lock"):
/// a clock that counts deep sleep, and the news that the screen turned off.
///
/// Android has no app lifecycle event that tells "the screen turned off"
/// apart from "pressed Home", and the vault must lock on the first at once
/// (17 Dec 2026: a tester locked the phone, unlocked it, and Silvora was
/// still open). Everything here fails quietly: off Android, or with the
/// channel broken, there is no boot clock and no screen-off news, and the
/// 1-minute auto-lock still works on the other clocks (auto_lock_timer.dart).
class SessionLockService {
  static const _channel = MethodChannel('silvora/session_lock');

  /// Milliseconds since boot, deep sleep included; null when unknown.
  static Future<int?> bootMillis() async {
    try {
      final value = await _channel.invokeMethod<int>('elapsedRealtime');
      return value;
    } catch (_) {
      return null;
    }
  }

  /// Whether the screen went off since the last ask (asking clears it).
  /// Read on every resume, in case the screen-off call came before Dart
  /// was listening.
  static Future<bool> takeScreenOff() async {
    try {
      return await _channel.invokeMethod<bool>('takeScreenOff') == true;
    } catch (_) {
      return false;
    }
  }

  /// Runs [onScreenOff] the moment the screen turns off, also while
  /// Silvora is in the background.
  static void listen(void Function() onScreenOff) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'screenOff') onScreenOff();
      return null;
    });
  }
}
