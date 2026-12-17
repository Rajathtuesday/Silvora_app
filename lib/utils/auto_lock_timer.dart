/// How long the app has been away (backgrounded, or the screen off), for
/// the auto-lock in main.dart.
///
/// Three clocks, and the longest of the three counts:
///
/// - The phone's boot clock (Android `SystemClock.elapsedRealtime`, through
///   the "silvora/session_lock" channel in MainActivity.kt). It keeps
///   counting while the phone sleeps and nobody can set it.
/// - A Stopwatch. Nobody can set it either, but on Android it runs on
///   CLOCK_MONOTONIC, which STOPS while the phone is in deep sleep. Until
///   17 Dec 2026 it was the only clock: a phone locked for an hour slept
///   through most of it, measured a few seconds away, and the vault was
///   still open when the phone was unlocked.
/// - The wall clock (DateTime.now()). Someone holding the phone can wind it
///   backward, which is why it was dropped on 2026-09-06; but winding it
///   back only makes it the shortest of the three, and the longest is the
///   one that counts. It covers sleep where there is no boot clock (iOS).
///
/// No clock here can be wound back to keep the vault open.
class AutoLockTimer {
  final Stopwatch _stopwatch;
  final DateTime Function() _now;
  final Future<int?> Function() _bootMillis;

  AutoLockTimer({
    Stopwatch? stopwatch,
    DateTime Function()? now,
    Future<int?> Function()? bootMillis,
  })  : _stopwatch = stopwatch ?? Stopwatch(),
        _now = now ?? DateTime.now,
        _bootMillis = bootMillis ?? _noBootClock;

  static Future<int?> _noBootClock() async => null;

  bool _away = false;
  DateTime? _leftAt;
  Future<int?>? _leftAtBoot;

  /// Call when the app is backgrounded (paused/inactive). Idempotent: a
  /// second call before the next resume does not restart the clocks, so the
  /// measurement is always "time since we FIRST left".
  void markBackgrounded() {
    if (_away) return;
    _away = true;
    _stopwatch
      ..reset()
      ..start();
    _leftAt = _now();
    _leftAtBoot = _safe(_bootMillis);
  }

  /// Call when the app resumes. True if the app was actually away (see
  /// [markBackgrounded]) for at least [threshold] on any of the clocks.
  /// Always resets before returning, so the next away-period starts clean
  /// and a second call right after resume never reports a stale lock.
  Future<bool> shouldLockOnResume(Duration threshold) async {
    if (!_away) return false; // never actually backgrounded
    _away = false;
    final byStopwatch = _stopwatch.elapsed;
    _stopwatch
      ..stop()
      ..reset();
    final byWall = _now().difference(_leftAt!);
    final leftAtBoot = await _leftAtBoot;
    final nowBoot = leftAtBoot == null ? null : await _safe(_bootMillis);
    _leftAt = null;
    _leftAtBoot = null;

    var away = byStopwatch;
    if (byWall > away) away = byWall;
    if (leftAtBoot != null && nowBoot != null) {
      final byBoot = Duration(milliseconds: nowBoot - leftAtBoot);
      if (byBoot > away) away = byBoot;
    }
    return away >= threshold;
  }

  /// A clock that cannot be read counts as no clock: the others still do.
  static Future<int?> _safe(Future<int?> Function() read) async {
    try {
      return await read();
    } catch (_) {
      return null;
    }
  }
}
