import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/env_config.dart';
import '../network/api_client.dart';
import '../network/api_endpoints.dart';
import '../../features/auth/domain/auth_controller.dart';

class PushNotificationService {
  PushNotificationService._();
  static final PushNotificationService instance = PushNotificationService._();

  static const MethodChannel _systemNotifChannel = MethodChannel('com.laju/system_notifications');

  static const String _kPushToken = 'laju_push_token';
  static const String _kPushEndpoint = 'laju_push_endpoint'; // 'gotify' or 'fcm'
  static const String _kGotifyServerUrl = 'laju_gotify_server_url';
  static const String _kGotifyAppToken = 'laju_gotify_app_token';
  static const String _kPushEnabled = 'laju_push_enabled';

  String _pushToken = '';
  String _pushEndpoint = 'gotify';
  String _iosApnsToken = '';
  String _iosVoipToken = '';
  String _gotifyServerUrl = '';
  String _gotifyAppToken = '';
  bool _isPushEnabled = true;

  String get pushToken => _pushToken;
  String get pushEndpoint => _pushEndpoint;
  String get gotifyServerUrl => _gotifyServerUrl.isNotEmpty ? _gotifyServerUrl : EnvConfig.instance.apiBaseUrl;
  String get gotifyAppToken => _gotifyAppToken;
  bool get isPushEnabled => _isPushEnabled;

  static Future<void> showMessageNotification({
    required String conversationId,
    required String title,
    required String message,
  }) async {
    try {
      await _systemNotifChannel.invokeMethod('showMessageNotification', {
        'conversationId': conversationId,
        'title': title,
        'message': message,
      });
    } catch (_) {}
  }

  /// Sets the currently active conversation in native platform layer to suppress heads-up notifications
  static Future<void> setActiveConversation(String? conversationId) async {
    try {
      await _systemNotifChannel.invokeMethod('setActiveConversation', {
        'conversationId': conversationId,
      });
    } catch (_) {}
  }

  /// Dismisses/cancels the system notification for a specific conversation from the status bar
  static Future<void> cancelMessageNotification(String conversationId) async {
    try {
      await _systemNotifChannel.invokeMethod('cancelMessageNotification', {
        'conversationId': conversationId,
      });
    } catch (_) {}
  }

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _pushToken = prefs.getString(_kPushToken) ?? '';
      _pushEndpoint = prefs.getString(_kPushEndpoint) ?? 'gotify';
      _gotifyServerUrl = prefs.getString(_kGotifyServerUrl) ?? EnvConfig.instance.apiBaseUrl;
      _gotifyAppToken = prefs.getString(_kGotifyAppToken) ?? '';
      _isPushEnabled = prefs.getBool(_kPushEnabled) ?? true;

      if (_pushToken.isEmpty) {
        final deviceUuid = await AuthController.instance.getOrCreateLocalDeviceUuid();
        _pushToken = 'gotify_device_${deviceUuid.replaceAll('-', '').substring(0, 12)}';
        await prefs.setString(_kPushToken, _pushToken);
      }

      // Sync with backend asynchronously in background without blocking runApp()
      if (ApiClient.instance.authToken != null) {
        syncPushTokenToBackend().catchError((e) {
          debugPrint('[PushNotificationService] Background syncPushToken error: $e');
          return false;
        });
      }
    } catch (e) {
      debugPrint('[PushNotificationService] init error: $e');
    }
  }

  /// Called by native iOS bridge when Apple APNs alert or PushKit VoIP tokens are issued/refreshed.
  Future<void> handleNativeIosPushTokens({String? apnsToken, String? voipToken}) async {
    if (kIsWeb || !Platform.isIOS) return;
    bool changed = false;
    final cleanApns = (apnsToken ?? '').trim();
    final cleanVoip = (voipToken ?? '').trim();
    if (cleanApns.isNotEmpty && cleanApns != _iosApnsToken) {
      _iosApnsToken = cleanApns;
      changed = true;
    }
    if (cleanVoip.isNotEmpty && cleanVoip != _iosVoipToken) {
      _iosVoipToken = cleanVoip;
      changed = true;
    }
    if (changed && ApiClient.instance.authToken != null) {
      await syncPushTokenToBackend();
    }
  }

  Future<bool> syncPushTokenToBackend() async {
    try {
      final deviceUuid = await AuthController.instance.getOrCreateLocalDeviceUuid();
      final authToken = ApiClient.instance.authToken;

      if (!kIsWeb && Platform.isIOS) {
        // Fetch latest Apple APNs & PushKit VoIP tokens from native iOS bridge
        try {
          final tokens = await _systemNotifChannel.invokeMapMethod<String, dynamic>('getApnsTokens');
          final apns = (tokens?['apnsToken'] as String?)?.trim() ?? '';
          final voip = (tokens?['voipToken'] as String?)?.trim() ?? '';
          if (apns.isNotEmpty) _iosApnsToken = apns;
          if (voip.isNotEmpty) _iosVoipToken = voip;
        } catch (_) {}

        bool anySuccess = false;
        if (_iosApnsToken.isNotEmpty) {
          final resp = await ApiClient.instance.post(
            ApiEndpoints.devicePushToken,
            body: {
              'deviceUuid': deviceUuid,
              'pushToken': 'apns_$_iosApnsToken',
              'endpoint': 'apns',
            },
          );
          anySuccess = anySuccess || resp.isSuccess;
        }
        if (_iosVoipToken.isNotEmpty) {
          final resp = await ApiClient.instance.post(
            ApiEndpoints.devicePushToken,
            body: {
              'deviceUuid': deviceUuid,
              'pushToken': 'apns_voip_$_iosVoipToken',
              'endpoint': 'apns_voip',
            },
          );
          anySuccess = anySuccess || resp.isSuccess;
        }
        if (anySuccess) return true;
      }

      final tokenToRegister = _gotifyAppToken.isNotEmpty ? _gotifyAppToken : _pushToken;

      // Start Android native background push service (iOS uses APNs + PushKit natively)
      if (authToken != null && !kIsWeb && Platform.isAndroid) {
        _systemNotifChannel.invokeMethod('startBackgroundService', {
          'baseUrl': EnvConfig.instance.apiBaseUrl,
          'token': authToken,
        }).catchError((_) {});
      }

      final resp = await ApiClient.instance.post(
        ApiEndpoints.devicePushToken,
        body: {
          'deviceUuid': deviceUuid,
          'pushToken': tokenToRegister,
          'endpoint': _pushEndpoint,
        },
      );

      return resp.isSuccess;
    } catch (e) {
      debugPrint('[PushNotificationService] syncPushTokenToBackend error: $e');
      return false;
    }
  }

  Future<void> stopBackgroundService() async {
    try {
      await _systemNotifChannel.invokeMethod('stopBackgroundService');
    } catch (_) {}
  }

  Future<void> updatePushSettings({
    bool? enabled,
    String? token,
    String? serverUrl,
    String? appToken,
    String? endpoint,
  }) async {
    final prefs = await SharedPreferences.getInstance();

    if (enabled != null) {
      _isPushEnabled = enabled;
      await prefs.setBool(_kPushEnabled, enabled);
    }
    if (token != null) {
      _pushToken = token;
      await prefs.setString(_kPushToken, token);
    }
    if (serverUrl != null) {
      _gotifyServerUrl = serverUrl;
      await prefs.setString(_kGotifyServerUrl, serverUrl);
    }
    if (appToken != null) {
      _gotifyAppToken = appToken;
      await prefs.setString(_kGotifyAppToken, appToken);
    }
    if (endpoint != null) {
      _pushEndpoint = endpoint;
      await prefs.setString(_kPushEndpoint, endpoint);
    }

    await syncPushTokenToBackend();
  }

  Future<Map<String, dynamic>> testPushNotification() async {
    try {
      if (ApiClient.instance.authToken == null) {
        return {'success': false, 'message': 'Belum login ke server.'};
      }

      // Make sure current token is synced first
      await syncPushTokenToBackend();

      final resp = await ApiClient.instance.post(ApiEndpoints.deviceTestPush);
      if (resp.isSuccess && resp.rawJson is Map) {
        return Map<String, dynamic>.from(resp.rawJson);
      }
      return {
        'success': false,
        'message': resp.errorMessage ?? 'Gagal menghubungi server notifikasi.'
      };
    } catch (e) {
      return {'success': false, 'message': 'Terjadi kesalahan: $e'};
    }
  }

  Future<bool> hasNotificationPermission() async {
    try {
      final res = await _systemNotifChannel.invokeMethod<bool>('hasNotificationPermission');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<bool> requestNotificationPermission() async {
    try {
      final res = await _systemNotifChannel.invokeMethod<bool>('requestNotificationPermission');
      return res ?? true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      final res = await _systemNotifChannel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      final res = await _systemNotifChannel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }
}
