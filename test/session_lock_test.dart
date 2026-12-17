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
}
