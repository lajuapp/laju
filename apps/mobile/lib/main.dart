import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'core/core.dart';
import 'features/auth/domain/auth_controller.dart';
import 'features/auth/presentation/screens/splash_screen.dart';
import 'features/auth/presentation/screens/suspended_account_screen.dart';
import 'features/calls/domain/call_session_controller.dart';
import 'features/calls/presentation/widgets/floating_call_overlay.dart';
import 'features/home/presentation/screens/home_screen.dart';
import 'features/settings/domain/account_controller.dart';
import 'features/settings/domain/data_storage_controller.dart';
import 'features/settings/domain/privacy_controller.dart';

Future<void> _safeInit(
  String name,
  Future<void> Function() task, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  try {
    await task().timeout(timeout);
  } catch (e) {
    debugPrint('[main] $name init skipped/error: $e');
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _safeInit('EnvConfig', () => EnvConfig.instance.init());
  await _safeInit('LocalDatabase', () => LocalDatabase.instance.init());
  await _safeInit('ThemeModeController', () => ThemeModeController.instance.init());
  await _safeInit('LocaleController', () => LocaleController.instance.init());
  await _safeInit('ChatAppearanceController', () => ChatAppearanceController.instance.init());
  await _safeInit('DataStorageController', () => DataStorageController.instance.init());
  await _safeInit('AppLockController', () => AppLockController.instance.init());
  await _safeInit('AccountController', () => AccountController.instance.init());
  await _safeInit('PrivacyController', () => PrivacyController.instance.init());
  ChatWebSocketService.instance; // Ensure WS callbacks are registered on ApiClient
  await _safeInit('AuthController', () => AuthController.instance.initSession());
  if (AuthController.instance.isAuthenticated) {
    ChatWebSocketService.instance.connect();
  }
  // Defer non-critical / IO-heavy init so runApp() always draws the first frame immediately
  // (prevents cold-start blank black screen when launched from a notification tap)
  LajuMediaCacheManager.instance.init().catchError((_) {});
  AppVersionController.instance.init().catchError((_) {});
  PushNotificationService.instance.init().catchError((_) {});
  ForegroundSyncService.instance.init();
  CallSessionController.instance;
  runApp(const LajuApp());
}

class LajuApp extends StatelessWidget {
  const LajuApp({super.key});

  Widget _buildRootHome() {
    if (AuthController.instance.isSuspended) {
      return SuspendedAccountScreen(reason: AuthController.instance.suspendedReason);
    }
    if (AuthController.instance.isAuthenticated) {
      return const HomeScreen();
    }
    return const SplashScreen();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        LocaleController.instance,
        ThemeModeController.instance,
        AuthController.instance,
      ]),
      builder: (context, _) {
        final currentLocale = LocaleController.instance.value;
        final currentThemeMode = ThemeModeController.instance.value;

        return MaterialApp(
          navigatorKey: AppNavigation.navigatorKey,
          title: 'LAJU',
          debugShowCheckedModeBanner: false,
          locale: currentLocale,
          supportedLocales: const [
            Locale('en'),
            Locale('id'),
            Locale('ru'),
            Locale('zh'),
            Locale('ja'),
          ],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: currentThemeMode,
          builder: (context, child) => FloatingCallOverlay(
            child: AppUpdateGate(
              child: AppLockGate(child: child ?? const SizedBox.shrink()),
            ),
          ),
          home: _buildRootHome(),
          // Guard against Android Intent deep-link / ACTION_VIEW routes that could otherwise leave an empty black Navigator
          onUnknownRoute: (_) => MaterialPageRoute(builder: (_) => _buildRootHome()),
        );
      },
    );
  }
}
