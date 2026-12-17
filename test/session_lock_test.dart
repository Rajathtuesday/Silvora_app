import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:silvora_app/utils/session_lock.dart';

import 'support/fake_phone.dart';

/// The vault, the screen-off news and the lock, as fakes.
class Rig {
  final phone = Phone();
  bool unlocked = true;
  bool screenWentOff = false;
  int locks = 0;
  int screenAsks = 0;
  late final SessionLock lock = SessionLock(
    timer: phone.timer(),
    isUnlocked: () => unlocked,
    lock: () {
      locks += 1;
      unlocked = false;
    },
    takeScreenOff: () async {
      screenAsks += 1;
      final was = screenWentOff;
      screenWentOff = false;
      return was;
    },
  );

  /// Home (or another app), then back after [away] with the screen on.
  Future<bool> homeAndBack(Duration away) async {
    await lock.lifecycle(AppLifecycleState.inactive);
    await lock.lifecycle(AppLifecycleState.paused);
    phone.awake(away);
    return lock.lifecycle(AppLifecycleState.resumed);
  }
}

void main() {
  group('SessionLock (17 Dec 2026)', () {
    test('the screen turning off locks the vault at once', () {
      final rig = Rig();
      rig.lock.screenOff();
      expect(rig.locks, 1);
      expect(rig.unlocked, isFalse);
    });

    test('the screen turning off with the vault already locked does nothing', () {
      final rig = Rig()..unlocked = false;
      rig.lock.screenOff();
      expect(rig.locks, 0);
    });

    test('the phone locked and unlocked within seconds: locked on return, from the news kept for the resume', () async {
      // The tester's report: lock the phone, unlock it, Silvora still open.
      // Even if the screen-off call never reached Dart, the resume asks.
      final rig = Rig();
      await rig.lock.lifecycle(AppLifecycleState.inactive);
      await rig.lock.lifecycle(AppLifecycleState.paused);
      rig.screenWentOff = true;
      rig.phone.sleep(const Duration(seconds: 5));
      expect(await rig.lock.lifecycle(AppLifecycleState.resumed), isTrue);
      expect(rig.locks, 1);
    });

    test('a quick trip to another app with the screen on does not ask for the password', () async {
      final rig = Rig();
      expect(await rig.homeAndBack(const Duration(seconds: 30)), isFalse);
      expect(rig.unlocked, isTrue);
    });

    test('a minute or more away with the screen on locks', () async {
      final rig = Rig();
      expect(await rig.homeAndBack(const Duration(minutes: 2)), isTrue);
    });

    test('every resume clears the screen-off news, locked or not, so it never locks a later session', () async {
      final rig = Rig()..unlocked = false;
      rig.screenWentOff = true;
      await rig.homeAndBack(const Duration(seconds: 3));
      expect(rig.screenAsks, 1);
      expect(rig.screenWentOff, isFalse);

      rig.unlocked = true; // the person unlocks again
      expect(await rig.homeAndBack(const Duration(seconds: 3)), isFalse);
      expect(rig.locks, 0);
    });
  });

  group('SessionLock while Silvora\'s own file picker is open (17 Dec 2026)', () {
    // Found on a vivo phone: choosing 3 files took over a minute, and the
    // vault locked behind the picker and lost the selection.

    /// Opens the picker, spends [inPicker] in it, comes back. [answerFirst]:
    /// the picker's answer reaches Dart before the resume does.
    Future<bool> pickFor(Rig rig, Duration inPicker, {bool answerFirst = false}) async {
      late bool locked;
      await rig.lock.picking(() async {
        await rig.lock.lifecycle(AppLifecycleState.inactive);
        await rig.lock.lifecycle(AppLifecycleState.paused);
        rig.phone.awake(inPicker);
        if (!answerFirst) locked = await rig.lock.lifecycle(AppLifecycleState.resumed);
        return 'files';
      });
      if (answerFirst) locked = await rig.lock.lifecycle(AppLifecycleState.resumed);
      return locked;
    }

    test('five minutes choosing files does not lock', () async {
      final rig = Rig();
      expect(await pickFor(rig, const Duration(minutes: 5)), isFalse);
      expect(rig.unlocked, isTrue);
    });

    test('the same when the picker answers before the app resumes', () async {
      final rig = Rig();
      expect(await pickFor(rig, const Duration(minutes: 5), answerFirst: true), isFalse);
    });

    test('more than ten minutes in the picker locks', () async {
      final rig = Rig();
      expect(await pickFor(rig, const Duration(minutes: 11)), isTrue);
    });

    test('the screen turning off while picking still locks at once', () async {
      final rig = Rig();
      await rig.lock.picking(() async {
        await rig.lock.lifecycle(AppLifecycleState.paused);
        rig.lock.screenOff();
        return null;
      });
      expect(rig.locks, 1);
    });

    test('after the picker, an ordinary two minutes at Home locks again', () async {
      final rig = Rig();
      expect(await pickFor(rig, const Duration(minutes: 3)), isFalse);
      expect(await rig.homeAndBack(const Duration(minutes: 2)), isTrue);
    });

    test('screens reach the app\'s lock through SessionLock.whilePicking', () async {
      final rig = Rig();
      SessionLock.active = rig.lock;
      addTearDown(() => SessionLock.active = null);
      final answer = await SessionLock.whilePicking(() async {
        await rig.lock.lifecycle(AppLifecycleState.paused);
        rig.phone.awake(const Duration(minutes: 4));
        await rig.lock.lifecycle(AppLifecycleState.resumed);
        return 'files';
      });
      expect(answer, 'files');
      expect(rig.locks, 0);
    });

    test('with no app lock (a widget test), whilePicking just runs the picker', () async {
      SessionLock.active = null;
      expect(await SessionLock.whilePicking(() async => 7), 7);
    });

    test('a picker that never opened leaves the one minute rule in place', () async {
      final rig = Rig();
      await expectLater(
        rig.lock.picking<void>(() async => throw Exception('no picker')),
        throwsException,
      );
      expect(await rig.homeAndBack(const Duration(minutes: 2)), isTrue);
    });
  });
}
