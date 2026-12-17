import 'package:flutter_test/flutter_test.dart';

import 'support/fake_phone.dart';

const minute = Duration(minutes: 1);

void main() {
  group('AutoLockTimer', () {
    test('a resume without ever leaving never locks', () async {
      final phone = Phone();
      expect(await phone.timer().shouldLockOnResume(minute), isFalse);
    });

    test('back within the minute: no lock', () async {
      final phone = Phone();
      final timer = phone.timer();
      timer.markBackgrounded();
      phone.awake(const Duration(seconds: 20));
      expect(await timer.shouldLockOnResume(minute), isFalse);
    });

    test('away a minute or more, awake: locks', () async {
      final phone = Phone();
      final timer = phone.timer();
      timer.markBackgrounded();
      phone.awake(const Duration(seconds: 61));
      expect(await timer.shouldLockOnResume(minute), isTrue);
    });

    test('17 Dec 2026: a phone that slept for an hour locks, though the stopwatch saw two seconds', () async {
      final phone = Phone();
      final timer = phone.timer();
      timer.markBackgrounded();
      phone.awake(const Duration(seconds: 1));
      phone.sleep(const Duration(hours: 1));
      phone.awake(const Duration(seconds: 1));
      expect(phone.stopwatch.elapsed, const Duration(seconds: 2), reason: 'what the old timer measured');
      expect(await timer.shouldLockOnResume(minute), isTrue);
    });

    test('the wall clock wound back an hour while the phone slept: the boot clock still locks it', () async {
      final phone = Phone();
      final timer = phone.timer();
      timer.markBackgrounded();
      phone.sleep(const Duration(minutes: 10));
      phone.wall = phone.wall.subtract(const Duration(hours: 1));
      expect(await timer.shouldLockOnResume(minute), isTrue);
    });

    test('the wall clock wound back while the phone stayed awake: the stopwatch still locks it (2026-09-06)', () async {
      final phone = Phone()..hasBootClock = false;
      final timer = phone.timer();
      timer.markBackgrounded();
      phone.awake(const Duration(minutes: 5));
      phone.wall = phone.wall.subtract(const Duration(hours: 1));
      expect(await timer.shouldLockOnResume(minute), isTrue);
    });

    test('no boot clock (iOS) or a broken channel: a sleep is still counted by the wall clock', () async {
      for (final broken in [false, true]) {
        final phone = Phone()
          ..hasBootClock = false
          ..bootClockBroken = broken;
        final timer = phone.timer();
        timer.markBackgrounded();
        phone.sleep(const Duration(minutes: 30));
        expect(await timer.shouldLockOnResume(minute), isTrue, reason: broken ? 'broken channel' : 'no boot clock');
      }
    });

    test('a second markBackgrounded before resume does not restart the clocks', () async {
      final phone = Phone();
      final timer = phone.timer();
      timer.markBackgrounded();
      phone.awake(const Duration(seconds: 40));
      timer.markBackgrounded(); // must be a no-op
      phone.awake(const Duration(seconds: 40));
      expect(await timer.shouldLockOnResume(minute), isTrue);
    });

    test('it resets on resume, so a stale result never carries into the next cycle', () async {
      final phone = Phone();
      final timer = phone.timer();
      timer.markBackgrounded();
      phone.sleep(const Duration(minutes: 5));
      expect(await timer.shouldLockOnResume(minute), isTrue);
      expect(await timer.shouldLockOnResume(minute), isFalse);

      timer.markBackgrounded();
      phone.awake(const Duration(seconds: 5));
      expect(await timer.shouldLockOnResume(minute), isFalse, reason: 'the new away-period is measured on its own');
    });
  });
}
