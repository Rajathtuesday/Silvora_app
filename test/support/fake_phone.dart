import 'package:silvora_app/utils/auto_lock_timer.dart';

/// A stopwatch the test moves by hand. On Android the real one runs on
/// CLOCK_MONOTONIC, which stops while the phone sleeps: [sleep] moves the
/// other clocks and leaves this one where it is.
class FakeStopwatch implements Stopwatch {
  Duration _elapsed = Duration.zero;
  bool _running = false;

  void advance(Duration d) {
    if (_running) _elapsed += d;
  }

  @override
  void start() => _running = true;
  @override
  void stop() => _running = false;
  @override
  void reset() => _elapsed = Duration.zero;
  @override
  bool get isRunning => _running;
  @override
  Duration get elapsed => _elapsed;
  @override
  int get elapsedMicroseconds => _elapsed.inMicroseconds;
  @override
  int get elapsedMilliseconds => _elapsed.inMilliseconds;
  @override
  int get elapsedTicks => _elapsed.inMicroseconds;
  @override
  int get frequency => 1000000;
}

/// The phone: a stopwatch, a wall clock and a boot clock, moved by hand.
class Phone {
  final stopwatch = FakeStopwatch();
  DateTime wall = DateTime(2026, 12, 17, 18, 0);
  int boot = 5000000;
  bool hasBootClock = true;
  bool bootClockBroken = false;

  /// Awake: every clock moves.
  void awake(Duration d) {
    stopwatch.advance(d);
    wall = wall.add(d);
    boot += d.inMilliseconds;
  }

  /// Asleep (screen off, deep sleep): the stopwatch stops, the others go on.
  void sleep(Duration d) {
    wall = wall.add(d);
    boot += d.inMilliseconds;
  }

  AutoLockTimer timer() => AutoLockTimer(
        stopwatch: stopwatch,
        now: () => wall,
        bootMillis: () async {
          if (bootClockBroken) throw Exception('channel gone');
          return hasBootClock ? boot : null;
        },
      );
}
