import 'package:flutter/material.dart';
import 'package:silvora_app/screens/auth_gate.dart';
import 'package:silvora_app/screens/device_security_gate.dart';
import 'package:silvora_app/services/session_lock_service.dart';
import 'package:silvora_app/services/vault_service.dart';
import 'package:silvora_app/state/secure_state.dart';
import 'package:silvora_app/theme/silvora_theme.dart';
import 'package:silvora_app/utils/auto_lock_timer.dart';
import 'package:silvora_app/utils/session_lock.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SilvoraApp());
}

class SilvoraApp extends StatefulWidget {
  const SilvoraApp({super.key});

  @override
  State<SilvoraApp> createState() => _SilvoraAppState();
}

class _SilvoraAppState extends State<SilvoraApp> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

  // Auto-lock (utils/session_lock.dart): the in-memory master key is wiped
  // and the password asked again the moment the screen turns off, and after
  // a minute away (Home, another app). Protects an unlocked vault on a lost
  // or borrowed phone; the minute lets a quick trip to the file picker, the
  // share sheet or another app come back without the password. The away
  // time counts the phone's sleep and cannot be wound back
  // (utils/auto_lock_timer.dart).
  late final SessionLock _sessionLock = SessionLock(
    timer: AutoLockTimer(bootMillis: SessionLockService.bootMillis),
    isUnlocked: () => SecureState.isUnlocked,
    lock: _lockNow,
    takeScreenOff: SessionLockService.takeScreenOff,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SessionLock.active = _sessionLock;
    SessionLockService.listen(_sessionLock.screenOff);
  }

  void _lockNow() {
    VaultService.lock();
    _navKey.currentState?.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthGate()),
      (route) => false,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _sessionLock.lifecycle(state);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Silvora',
      navigatorKey: _navKey,
      debugShowCheckedModeBanner: false,
      theme: SilvoraTheme.dark(),
      home: const DeviceSecurityGate(),
    );
  }
}
