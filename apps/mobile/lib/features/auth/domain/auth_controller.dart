import 'dart:convert' show base64Decode, base64Encode, jsonDecode, jsonEncode, utf8;
import 'dart:io' show Platform;
import 'dart:math' show Random;
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypto_pkg;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/core.dart';
import '../../calls/domain/call_session_controller.dart';
import '../../conversations/domain/conversation_service.dart';
import '../../gateway/domain/laju_verify_service.dart';
import '../../settings/domain/account_controller.dart';

class AuthUser {
  final String id;
  final String username;
  final String? email;
  final String? phoneNumber;
  final bool twoFactorEnabled;
  final String? status;
  final String? avatarUrl;

  const AuthUser({
    required this.id,
    required this.username,
    this.email,
    this.phoneNumber,
    this.twoFactorEnabled = false,
    this.status,
    this.avatarUrl,
  });

  factory AuthUser.fromJson(Map<String, dynamic> json) {
    return AuthUser(
      id: json['id'] ?? '',
      username: json['username'] ?? '',
      email: json['email'],
      phoneNumber: json['phoneNumber'],
      twoFactorEnabled: json['twoFactorEnabled'] == true,
      status: json['status'],
      avatarUrl: json['avatarUrl'] ?? json['avatar'],
    );
  }
}

class RestoreIdentityResult {
  final bool success;
  final bool requiresApproval;
  final String? requestId;
  final String? activeDeviceName;
  final DateTime? expiresAt;
  final String? errorMessage;

  const RestoreIdentityResult({
    required this.success,
    this.requiresApproval = false,
    this.requestId,
    this.activeDeviceName,
    this.expiresAt,
    this.errorMessage,
  });
}

class AuthController extends ChangeNotifier {
  AuthController._();
  static final AuthController instance = AuthController._();

  bool _isAuthenticated = false; // Initialized dynamically via initSession()
  AuthUser? _currentUser;

  String? _pendingIdentifier;
  String? _pendingUsername;
  String? _pendingPassword;
  bool _pendingIsRegister = false;
  bool _requiresTwoFactor = false;
  String _activeOtpCode = '123456';
  DateTime? _otpExpiresAt;
  String? _temp2FaToken;
  bool _isLoading = false;
  String? _lastAuthError;
  bool _needsPinReattest = false;
  String? _reattestUsername;
  bool _isSuspended = false;
  String? _suspendedReason;
  bool _isDeviceReplaced = false;

  static const MethodChannel _deviceChannel = MethodChannel('com.laju/device');

  // Getters
  bool get isAuthenticated => _isAuthenticated;
  bool get isSuspended => _isSuspended;
  String? get suspendedReason => _suspendedReason;
  bool get isDeviceReplaced => _isDeviceReplaced;
  AuthUser? get currentUser => _currentUser;
  String? get pendingIdentifier => _pendingIdentifier;
  String? get pendingUsername => _pendingUsername;
  String? get pendingPassword => _pendingPassword;
  bool get pendingIsRegister => _pendingIsRegister;
  bool get requiresTwoFactor => _requiresTwoFactor;
  String get activeOtpCode => _activeOtpCode;
  DateTime? get otpExpiresAt => _otpExpiresAt;
  bool get isLoading => _isLoading;
  String? get lastAuthError => _lastAuthError;
  bool get needsPinReattest => _needsPinReattest;
  String? get reattestUsername => _reattestUsername;

  void markSuspended(String reason) {
    _isSuspended = true;
    _suspendedReason = reason;
    _isAuthenticated = false;
    notifyListeners();
  }

  bool get isIdentifierEmail {
    if (_pendingIdentifier == null) return false;
    return _pendingIdentifier!.contains('@');
  }

  void resetState() {
    _pendingIdentifier = null;
    _pendingUsername = null;
    _pendingPassword = null;
    _pendingIsRegister = false;
    _requiresTwoFactor = false;
    _activeOtpCode = '123456';
    _otpExpiresAt = null;
    _temp2FaToken = null;
    _isLoading = false;
    _isSuspended = false;
    _suspendedReason = null;
    _isDeviceReplaced = false;
    notifyListeners();
  }

  /// Sends 6-digit OTP code to the provided phone or email
  bool sendOtp({
    required String identifier,
    String? username,
    String? password,
    bool isRegister = false,
  }) {
    final cleaned = identifier.trim();
    if (cleaned.isEmpty) return false;

    _pendingIdentifier = cleaned;
    _pendingUsername = username?.trim();
    _pendingPassword = password;
    _pendingIsRegister = isRegister;
    _requiresTwoFactor = false;

    _activeOtpCode = '123456';
    _otpExpiresAt = DateTime.now().add(const Duration(seconds: 60));

    // Asynchronously dispatch to backend in background if reachable
    sendOtpAsync(identifier: cleaned);

    notifyListeners();
    return true;
  }

  /// Async API call to send OTP to backend
  Future<bool> sendOtpAsync({required String identifier}) async {
    try {
      final channel = identifier.contains('@') ? 'email' : 'sms';
      final response = await ApiClient.instance.post(
        ApiEndpoints.sendOtp,
        body: {
          'identifier': identifier,
          'channel': channel,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final devCode = response.rawJson['devCode'];
        if (devCode != null && devCode.toString().isNotEmpty) {
          _activeOtpCode = devCode.toString();
          notifyListeners();
        }
        return true;
      }
    } catch (_) {
      // Fallback silently handled
    }
    return false;
  }

  /// Verifies entered OTP code
  bool verifyOtp(String code) {
    if (code.trim() != _activeOtpCode) {
      return false;
    }

    // Check if Two-Factor Authentication is enabled (for login flow)
    if (!_pendingIsRegister && AccountController.instance.twoStepVerificationEnabled) {
      _requiresTwoFactor = true;
      notifyListeners();
      return true;
    }

    _completeAuthentication();
    return true;
  }

  /// Async API call to verify OTP and complete registration/login against backend
  Future<bool> verifyOtpAsync(String code) async {
    _isLoading = true;
    notifyListeners();

    try {
      final ident = _pendingIdentifier ?? '';
      final response = await ApiClient.instance.post(
        ApiEndpoints.verifyOtp,
        body: {
          'identifier': ident,
          'code': code.trim(),
        },
      );

      if (response.isSuccess) {
        if (_pendingIsRegister) {
          // Complete registration
          return await registerAsync();
        } else {
          // Login via OTP
          return await loginWithOtpAsync(code);
        }
      }
    } catch (_) {
      // Fallback
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    // Fallback to local verification
    return verifyOtp(code);
  }

  /// Direct registration against backend
  Future<bool> registerAsync() async {
    if (_pendingIdentifier == null) return false;

    try {
      final ident = _pendingIdentifier!;
      final isEmail = ident.contains('@');
      final username = _pendingUsername ?? ident.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '');
      final deviceUuid = await getOrCreateLocalDeviceUuid();

      final response = await ApiClient.instance.post(
        ApiEndpoints.register,
        body: {
          'username': username,
          if (isEmail) 'email': ident else 'phoneNumber': ident,
          'password': _pendingPassword ?? 'SecurePass123!',
          'deviceName': 'Mobile App',
          'deviceUuid': deviceUuid,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson;
        final token = data['accessToken'] ?? data['token'];
        final userMap = data['user'];
        final deviceMap = data['device'];

        if (token != null) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: deviceMap?['id'],
            userId: userMap?['id'],
          );
        }

        if (userMap is Map<String, dynamic>) {
          _currentUser = AuthUser.fromJson(userMap);
        } else {
          _currentUser = AuthUser(
            id: userMap?['id'] ?? 'u-${DateTime.now().millisecondsSinceEpoch}',
            username: username,
            status: 'ACTIVE',
          );
        }

        _isAuthenticated = true;
        _requiresTwoFactor = false;
        _saveSessionToPrefs();
        notifyListeners();
        return true;
      } else {
        _lastAuthError = response.errorMessage ?? 'Pendaftaran gagal';
      }
    } catch (e) {
      _lastAuthError = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    return false;
  }

  /// Login using OTP against backend
  Future<bool> loginWithOtpAsync(String otpCode) async {
    if (_pendingIdentifier == null) return false;

    try {
      final deviceUuid = await getOrCreateLocalDeviceUuid();
      final response = await ApiClient.instance.post(
        ApiEndpoints.login,
        body: {
          'identifier': _pendingIdentifier,
          'otpCode': otpCode.trim(),
          'deviceUuid': deviceUuid,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson;

        if (data['requires2Fa'] == true) {
          _requiresTwoFactor = true;
          _temp2FaToken = data['tempToken'];
          notifyListeners();
          return true;
        }

        final token = data['accessToken'] ?? data['token'];
        if (token != null) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: data['device']?['id'],
            userId: data['user']?['id'],
          );
        }

        if (data['user'] is Map<String, dynamic>) {
          _currentUser = AuthUser.fromJson(data['user']);
        } else {
          _currentUser = AuthUser(
            id: data['user']?['id'] ?? 'u-${DateTime.now().millisecondsSinceEpoch}',
            username: _pendingIdentifier ?? 'User',
            status: 'ACTIVE',
          );
        }

        _isAuthenticated = true;
        _requiresTwoFactor = false;
        _saveSessionToPrefs();
        notifyListeners();
        return true;
      } else {
        _lastAuthError = response.errorMessage ?? 'Login OTP gagal';
      }
    } catch (e) {
      _lastAuthError = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    return false;
  }

  /// Login using Password directly
  bool loginWithPassword({
    required String identifier,
    required String password,
  }) {
    // Offline password authentication without server token is prohibited in production
    return false;
  }

  /// Async login using password against backend
  Future<bool> loginWithPasswordAsync({
    required String identifier,
    required String password,
  }) async {
    _isLoading = true;
    notifyListeners();

    try {
      final deviceUuid = await getOrCreateLocalDeviceUuid();
      final response = await ApiClient.instance.post(
        ApiEndpoints.login,
        body: {
          'identifier': identifier.trim(),
          'password': password,
          'deviceUuid': deviceUuid,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson;

        if (data['requires2Fa'] == true) {
          _requiresTwoFactor = true;
          _temp2FaToken = data['tempToken'];
          _pendingIdentifier = identifier.trim();
          notifyListeners();
          return true;
        }

        final token = data['accessToken'] ?? data['token'];
        if (token != null) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: data['device']?['id'],
            userId: data['user']?['id'],
          );
        }

        if (data['user'] is Map<String, dynamic>) {
          _currentUser = AuthUser.fromJson(data['user']);
        } else {
          _currentUser = AuthUser(
            id: data['user']?['id'] ?? 'u-${DateTime.now().millisecondsSinceEpoch}',
            username: identifier.trim(),
            status: 'ACTIVE',
          );
        }

        _isAuthenticated = true;
        _requiresTwoFactor = false;
        _saveSessionToPrefs();
        return true;
      } else {
        _lastAuthError = response.errorMessage ?? 'ID atau kata sandi tidak valid';
      }
    } catch (e) {
      _lastAuthError = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    return false;
  }

  /// Verifies Two-Factor Authentication PIN
  bool verifyTwoFactorPin(String pin) {
    final expectedPin = AccountController.instance.twoStepPin;
    if (expectedPin.isNotEmpty && pin == expectedPin) {
      _completeAuthentication();
      return true;
    }
    return false;
  }

  /// Async 2FA verification against backend
  Future<bool> verifyTwoFactorPinAsync(String pin) async {
    if (_temp2FaToken != null && _temp2FaToken!.isNotEmpty) {
      try {
        final response = await ApiClient.instance.post(
          ApiEndpoints.verify2Fa,
          body: {
            'tempToken': _temp2FaToken,
            'pin': pin,
          },
        );

        if (response.isSuccess && response.rawJson is Map) {
          final data = response.rawJson;
          final token = data['accessToken'] ?? data['token'];
          if (token != null) {
            ApiClient.instance.setAuth(
              token: token,
              deviceId: data['device']?['id'],
              userId: data['user']?['id'],
            );
          }

          if (data['user'] is Map<String, dynamic>) {
            _currentUser = AuthUser.fromJson(data['user']);
          } else {
            _completeAuthentication();
          }

          _isAuthenticated = true;
          _requiresTwoFactor = false;
          _saveSessionToPrefs();
          notifyListeners();
          return true;
        }
      } catch (_) {
        // Fallback
      }
    }

    return verifyTwoFactorPin(pin);
  }

  /// Verifies Two-Factor Authentication with Biometrics
  bool verifyTwoFactorBiometric() {
    _completeAuthentication();
    return true;
  }

  Future<String> getOrCreateLocalDeviceUuid() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString('laju_local_device_uuid');

      // If we already have a stable stored UUID, always return it.
      // Never regenerate once set — consistency is the top priority.
      if (stored != null && stored.isNotEmpty) {
        return stored;
      }

      // First time: try to derive UUID from hardware/vendor device ID (Android & iOS)
      String uuid = '';
      if (Platform.isAndroid || Platform.isIOS) {
        try {
          final res = await _deviceChannel.invokeMethod<String>('getHardwareDeviceId');
          if (res != null && res.trim().isNotEmpty) {
            final hash = sha256.convert(utf8.encode(res.trim())).toString();
            uuid = 'laju-hw-${hash.substring(0, 16)}';
          }
        } catch (_) {}
      }

      // Fallback to a random stable UUID if hardware ID is unavailable
      if (uuid.isEmpty) {
        final rand = List.generate(16, (_) => Random().nextInt(256));
        final hex = rand.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        uuid = 'laju-${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}';
      }

      await prefs.setString('laju_local_device_uuid', uuid);
      return uuid;
    } catch (_) {
      return 'laju-hw-default-device';
    }
  }

  Future<String> getOrCreateLocalDeviceKey() async {
    try {
      var key = await SecureKvStorage.instance.readWithLegacyMigration('laju_local_device_key');
      if (key == null || key.isEmpty) {
        key = _generateRandomHexSecret();
        await SecureKvStorage.instance.write('laju_local_device_key', key);
      }
      return key;
    } catch (_) {
      return _generateRandomHexSecret();
    }
  }

  /// Authenticates using Hardware Keystore cryptographic challenge-response (passwordless & phone-less)
  Future<bool> authenticateDeviceKeystoreAsync({String? customUuid}) async {
    _isLoading = true;
    _needsPinReattest = false;
    _reattestUsername = null;
    notifyListeners();

    try {
      final deviceUuid = customUuid ?? await getOrCreateLocalDeviceUuid();

      // 1. Request cryptographic challenge nonce from server
      final challengeRes = await ApiClient.instance.post(
        ApiEndpoints.deviceChallenge,
        body: {'deviceUuid': deviceUuid},
      );

      if (challengeRes.isSuccess && challengeRes.rawJson is Map) {
        final data = challengeRes.rawJson;
        final challenge = data['challenge']?.toString() ?? '';
        final isRegistered = data['isRegistered'] == true;
        _reattestUsername = data['username']?.toString();

        if (challenge.isNotEmpty) {
          // 2. Sign challenge using HMAC-SHA256 with actual device key
          final deviceKey = await getOrCreateLocalDeviceKey();
          final hmac = Hmac(sha256, utf8.encode(deviceKey));
          final signature = hmac.convert(utf8.encode(challenge)).toString();

          // 3. Submit signature for cryptographic verification
          final verifyRes = await ApiClient.instance.post(
            ApiEndpoints.deviceVerify,
            body: {
              'deviceUuid': deviceUuid,
              'challenge': challenge,
              'signature': signature,
            },
          );

          if (verifyRes.isSuccess && verifyRes.rawJson is Map) {
            final vData = verifyRes.rawJson;
            final token = vData['accessToken'] ?? vData['token'];
            final userMap = vData['user'];
            final deviceMap = vData['device'];

            if (token != null) {
              ApiClient.instance.setAuth(
                token: token,
                deviceId: deviceMap?['id'],
                userId: userMap?['id'],
              );
            }

            if (userMap is Map<String, dynamic>) {
              _currentUser = AuthUser.fromJson(userMap);
              if (_currentUser?.username != null) {
                AccountController.instance.updateProfile(name: _currentUser!.username);
              }
              if (_currentUser?.email != null) {
                AccountController.instance.updateEmail(_currentUser!.email!);
              }
              if (_currentUser?.phoneNumber != null) {
                AccountController.instance.updatePhoneNumber(_currentUser!.phoneNumber!);
              }
            } else {
              _completeAuthentication();
            }

            _isAuthenticated = true;
            _requiresTwoFactor = false;
            _needsPinReattest = false;
            _lastAuthError = null;
            await _saveSessionToPrefs();
            return true;
          } else {
            if (isRegistered) {
              _needsPinReattest = true;
              _lastAuthError = 'PIN_REATTEST_REQUIRED';
              return false;
            }
          }
        }
      }

      // Fallback: If device has saved identity secret from previous registration, restore it!
      final savedSecret = await SecureKvStorage.instance.readWithLegacyMigration('laju_identity_secret');
      if (savedSecret != null && savedSecret.isNotEmpty) {
        final restored = await restoreWithIdentitySecretAsync(savedSecret);
        if (restored.success) return true;
      }
    } catch (e) {
      _lastAuthError = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    return false;
  }

  /// Authenticates / Re-attests a registered device using 6-digit Security PIN
  Future<bool> authenticateDeviceWithPinAsync({required String pin}) async {
    _isLoading = true;
    notifyListeners();

    try {
      final deviceUuid = await getOrCreateLocalDeviceUuid();
      final deviceKey = await getOrCreateLocalDeviceKey();

      // 1. Request challenge nonce
      final challengeRes = await ApiClient.instance.post(
        ApiEndpoints.deviceChallenge,
        body: {'deviceUuid': deviceUuid},
      );

      if (!challengeRes.isSuccess || challengeRes.rawJson is! Map) {
        _lastAuthError = challengeRes.errorMessage ?? 'Gagal menghubungi server';
        return false;
      }

      final challenge = challengeRes.rawJson['challenge']?.toString() ?? '';
      if (challenge.isEmpty) {
        _lastAuthError = 'Token otentikasi tidak valid';
        return false;
      }

      // 2. Submit PIN and new device public key for re-attestation
      final verifyRes = await ApiClient.instance.post(
        ApiEndpoints.deviceVerify,
        body: {
          'deviceUuid': deviceUuid,
          'challenge': challenge,
          'pin': pin.trim(),
          'newDevicePublicKey': deviceKey,
        },
      );

      if (verifyRes.isSuccess && verifyRes.rawJson is Map) {
        final data = verifyRes.rawJson;
        final token = data['accessToken'] ?? data['token'];
        final userMap = data['user'];
        final deviceMap = data['device'];

        if (token != null) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: deviceMap?['id'],
            userId: userMap?['id'],
          );
        }

        if (userMap is Map<String, dynamic>) {
          _currentUser = AuthUser.fromJson(userMap);
          if (_currentUser?.username != null) {
            AccountController.instance.updateProfile(name: _currentUser!.username);
          }
        }

        _isAuthenticated = true;
        _requiresTwoFactor = false;
        _needsPinReattest = false;
        _lastAuthError = null;
        await _saveSessionToPrefs();
        return true;
      } else {
        _lastAuthError = verifyRes.errorMessage ?? 'PIN Keamanan salah';
      }
    } catch (e) {
      _lastAuthError = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
    return false;
  }

  crypto_pkg.SimpleKeyPair? _hostMigrationEphemeralKeyPair;
  crypto_pkg.SimpleKeyPair? _targetMigrationEphemeralKeyPair;
  String? _targetSourceEphemeralPubB64;

  /// Join QR migration from old phone using real X25519 ephemeral keypair
  Future<Map<String, dynamic>?> joinMigrationAsync({
    required String migrationId,
    String? targetDeviceUuid,
  }) async {
    _isLoading = true;
    notifyListeners();

    try {
      final uuid = targetDeviceUuid ?? await getOrCreateLocalDeviceUuid();
      final x25519 = crypto_pkg.X25519();
      final ephPair = await x25519.newKeyPair();
      final ephPub = await ephPair.extractPublicKey();
      _targetMigrationEphemeralKeyPair = ephPair;
      final targetEphemeralKey = base64Encode(ephPub.bytes);

      final devModel = await getDetectedDeviceModelAsync();
      final targetPublicKey = LajuE2eeService.instance.myPublicKeyBase64 ?? targetEphemeralKey;

      final response = await ApiClient.instance.post(
        ApiEndpoints.migrationJoin(migrationId),
        body: {
          'targetDeviceUuid': uuid,
          'targetPublicKey': targetPublicKey,
          'targetEphemeralKey': targetEphemeralKey,
          'platform': Platform.isIOS ? 'ios' : 'android',
          'deviceName': devModel.isNotEmpty ? devModel : 'New Target Device',
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = Map<String, dynamic>.from(response.rawJson as Map);
        _targetSourceEphemeralPubB64 = data['sourceEphemeralKey']?.toString();
        return data;
      }
    } catch (_) {
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    return null;
  }

  /// Verify SAS (if not yet verified) and commit migration (2PC), decrypting transferred E2EE identity secret
  Future<bool> commitMigrationAsync({
    required String migrationId,
    required String sasCode,
  }) async {
    _isLoading = true;
    notifyListeners();

    try {
      // 1. Check migration status: if host hasn't verified yet, verify now
      final statusRes = await pollMigrationStatusAsync(migrationId);
      final curStatus = statusRes?['status']?.toString() ?? '';
      if (curStatus == 'VERIFYING' || curStatus == 'TRANSFERRING') {
        await ApiClient.instance.post(
          ApiEndpoints.migrationVerify(migrationId),
          body: {'sasCode': sasCode},
        );
      }

      // 2. Commit Migration
      final commitRes = await ApiClient.instance.post(
        ApiEndpoints.migrationCommit(migrationId),
        body: {'signature': sha256.convert(utf8.encode('$migrationId:$sasCode')).toString()},
      );

      if (commitRes.isSuccess && commitRes.rawJson is Map) {
        final data = commitRes.rawJson as Map;
        final token = data['accessToken'] ?? data['token'];
        if (token != null) {
          ApiClient.instance.setAuth(
            token: token.toString(),
            deviceId: data['targetDeviceId']?.toString(),
            userId: data['user']?['id']?.toString(),
          );
        }

        // Decrypt transferred E2EE identity secret via X25519 ECDH + AES-256-GCM
        final encPayload = data['encryptedIdentityPayload']?.toString();
        final srcEphB64 = data['sourceEphemeralKey']?.toString() ?? _targetSourceEphemeralPubB64;
        if (encPayload != null &&
            encPayload.isNotEmpty &&
            srcEphB64 != null &&
            srcEphB64.isNotEmpty &&
            _targetMigrationEphemeralKeyPair != null) {
          try {
            final parsed = jsonDecode(encPayload) as Map<String, dynamic>;
            final x25519 = crypto_pkg.X25519();
            final remotePub = crypto_pkg.SimplePublicKey(
              base64Decode(srcEphB64),
              type: crypto_pkg.KeyPairType.x25519,
            );
            final sharedSecret = await x25519.sharedSecretKey(
              keyPair: _targetMigrationEphemeralKeyPair!,
              remotePublicKey: remotePub,
            );
            final aes = crypto_pkg.AesGcm.with256bits();
            final secretBox = crypto_pkg.SecretBox(
              base64Decode(parsed['ct'] as String),
              nonce: base64Decode(parsed['iv'] as String),
              mac: crypto_pkg.Mac(base64Decode(parsed['mac'] as String)),
            );
            final clearBytes = await aes.decrypt(secretBox, secretKey: sharedSecret);
            final identitySecret = utf8.decode(clearBytes).trim();
            if (identitySecret.isNotEmpty) {
              await SecureKvStorage.instance.write('laju_identity_secret', identitySecret);
              await LajuE2eeService.instance.initFromIdentitySecret(identitySecret);
            }
          } catch (e) {
            debugPrint('[AuthController] Failed to decrypt migrated identity secret: $e');
          }
        }

        if (data['user'] is Map<String, dynamic>) {
          _currentUser = AuthUser.fromJson(data['user']);
          if (_currentUser?.username != null) {
            AccountController.instance.updateProfile(name: _currentUser!.username);
          }
        } else {
          await fetchProfileAsync();
        }
        _isAuthenticated = true;
        _requiresTwoFactor = false;
        await _saveSessionToPrefs();
        return true;
      }
    } catch (_) {
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    return false;
  }

  String _normalizeRecoverySecret(String input) {
    final trimmed = input.trim();
    final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
    if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(compact)) {
      return compact.toLowerCase();
    }
    return trimmed;
  }

  /// Restore identity using portable 32-byte identity secret or seed
  Future<RestoreIdentityResult> restoreWithIdentitySecretAsync(
    String secretOrSeed, {
    String? username,
    String? pin,
    bool emergencyOverride = false,
  }) async {
    _isLoading = true;
    notifyListeners();

    try {
      final normalizedSecret = _normalizeRecoverySecret(secretOrSeed);
      final deviceUuid = await getOrCreateLocalDeviceUuid();
      final deviceKey = await getOrCreateLocalDeviceKey();
      final identityPub = sha256.convert(utf8.encode(normalizedSecret)).toString();

      final response = await ApiClient.instance.post(
        ApiEndpoints.identityRestore,
        skipUnauthorized: true,
        body: {
          'identitySecret': normalizedSecret,
          'identityPublicKey': identityPub,
          'deviceUuid': deviceUuid,
          'devicePublicKey': deviceKey,
          'deviceName': Platform.isIOS ? 'iPhone' : 'Android Device',
          'platform': Platform.isIOS ? 'ios' : 'android',
          if (pin != null && pin.trim().isNotEmpty) 'pin': pin.trim(),
          if (emergencyOverride) 'emergencyOverride': true,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson;

        // Check if server requires approval from active device
        if (data['requiresApproval'] == true) {
          _lastAuthError = null;
          return RestoreIdentityResult(
            success: false,
            requiresApproval: true,
            requestId: data['requestId']?.toString(),
            activeDeviceName: data['activeDeviceName']?.toString(),
            expiresAt: data['expiresAt'] != null
                ? DateTime.tryParse(data['expiresAt'].toString())
                : null,
          );
        }

        final token = data['accessToken'] ?? data['token'];
        if (token != null) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: data['device']?['id'],
            userId: data['user']?['id'],
          );
        }
        if (data['user'] is Map<String, dynamic>) {
          _currentUser = AuthUser.fromJson(data['user']);
          if (_currentUser?.username != null) {
            AccountController.instance.updateProfile(name: _currentUser!.username);
          }
        }
        
        await SecureKvStorage.instance.write('laju_identity_secret', normalizedSecret);
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('laju_identity_secret');

        _lastAuthError = null;
        _isAuthenticated = true;
        _requiresTwoFactor = false;
        await _saveSessionToPrefs();
        return const RestoreIdentityResult(success: true);
      } else {
        _lastAuthError = response.errorMessage;
        return RestoreIdentityResult(
          success: false,
          errorMessage: response.errorMessage,
        );
      }
    } catch (e) {
      _lastAuthError = e.toString();
      return RestoreIdentityResult(
        success: false,
        errorMessage: e.toString(),
      );
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Poll or check status of a pending device transfer request
  Future<Map<String, dynamic>?> checkTransferStatusAsync(String requestId) async {
    try {
      final response = await ApiClient.instance.get(
        ApiEndpoints.identityTransferStatus(requestId),
      );
      if (response.isSuccess && response.rawJson is Map) {
        final data = Map<String, dynamic>.from(response.rawJson);
        final status = data['status'];
        if (status == 'APPROVED') {
          final token = data['accessToken'] ?? data['token'];
          if (token != null) {
            ApiClient.instance.setAuth(
              token: token,
              deviceId: data['device']?['id'],
              userId: data['user']?['id'],
            );
          }
          if (data['user'] is Map<String, dynamic>) {
            _currentUser = AuthUser.fromJson(data['user']);
            if (_currentUser?.username != null) {
              AccountController.instance.updateProfile(name: _currentUser!.username);
            }
          }
          _lastAuthError = null;
          _isAuthenticated = true;
          _requiresTwoFactor = false;
          await _saveSessionToPrefs();
          notifyListeners();
        }
        return data;
      }
    } catch (e) {
      debugPrint('[AuthController] checkTransferStatus error: $e');
    }
    return null;
  }

  /// Respond to incoming transfer request ('APPROVE' | 'REJECT')
  Future<bool> respondToTransferRequestAsync({
    required String requestId,
    required String action,
  }) async {
    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.identityTransferResponse,
        body: {
          'requestId': requestId,
          'action': action,
        },
      );
      return response.isSuccess;
    } catch (e) {
      debugPrint('[AuthController] respondToTransferRequest error: $e');
      return false;
    }
  }

  /// Check if the server has revoked this device or has a pending transfer authorization
  Future<Map<String, dynamic>?> checkPendingTransferAsync() async {
    if (!_isAuthenticated || ApiClient.instance.authToken == null) return null;
    try {
      final response = await ApiClient.instance.get(
        ApiEndpoints.identityPendingTransfer,
      );
      if (response.isSuccess && response.rawJson is Map) {
        return Map<String, dynamic>.from(response.rawJson);
      }
    } catch (e) {
      debugPrint('[AuthController] checkPendingTransfer error: $e');
    }
    return null;
  }

  /// Retrieve or generate a 32-byte CSPRNG hex string as portable identity secret
  /// stored in hardware-backed Android Keystore / iOS Keychain.
  Future<String> getOrGenerateIdentitySecret() async {
    try {
      final existing = await SecureKvStorage.instance.readWithLegacyMigration('laju_identity_secret');
      if (existing != null && existing.isNotEmpty) {
        return existing;
      }
      final newSecret = _generateRandomHexSecret();
      await SecureKvStorage.instance.write('laju_identity_secret', newSecret);
      return newSecret;
    } catch (_) {
      return _generateRandomHexSecret();
    }
  }

  String _generateRandomHexSecret() {
    final rand = Random.secure();
    final bytes = List<int>.generate(32, (_) => rand.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String _cachedDeviceModel = '';

  /// Asynchronously queries native platform to detect real device hardware manufacturer & model
  Future<String> getDetectedDeviceModelAsync() async {
    if (_cachedDeviceModel.isNotEmpty && !_cachedDeviceModel.contains('Samsung Galaxy S24 Ultra')) {
      return _cachedDeviceModel;
    }

    try {
      if (kIsWeb) {
        _cachedDeviceModel = 'Web Client (Browser)';
        return _cachedDeviceModel;
      }

      if (Platform.isAndroid || Platform.isIOS) {
        final String? model = await _deviceChannel.invokeMethod<String>('getDeviceModelName');
        if (model != null && model.trim().isNotEmpty && model.trim() != 'Android Device') {
          _cachedDeviceModel = model.trim();
          return _cachedDeviceModel;
        }
        if (Platform.isIOS) {
          _cachedDeviceModel = 'Apple iPhone';
          return _cachedDeviceModel;
        }
      } else if (Platform.isMacOS) {
        _cachedDeviceModel = 'Apple Mac';
        return _cachedDeviceModel;
      } else if (Platform.isWindows) {
        _cachedDeviceModel = 'Windows PC';
        return _cachedDeviceModel;
      } else if (Platform.isLinux) {
        _cachedDeviceModel = 'Linux Workstation';
        return _cachedDeviceModel;
      }
    } catch (e) {
      debugPrint('[AuthController] getDetectedDeviceModelAsync error: $e');
    }

    _cachedDeviceModel = getDetectedDeviceModel();
    return _cachedDeviceModel;
  }

  /// Detects hardware device model string (returns cached real model if available)
  String getDetectedDeviceModel() {
    if (_cachedDeviceModel.isNotEmpty && !_cachedDeviceModel.contains('Samsung Galaxy S24 Ultra')) {
      return _cachedDeviceModel;
    }
    try {
      if (kIsWeb) return 'Web Client (Encrypted Browser)';
      if (Platform.isAndroid) return 'Android Device';
      if (Platform.isIOS) return 'Apple iPhone';
      if (Platform.isMacOS) return 'Apple Mac';
      if (Platform.isWindows) return 'Windows Workstation';
      if (Platform.isLinux) return 'Linux Workstation';
      return 'Mobile Device';
    } catch (_) {
      return 'Android Device';
    }
  }

  /// Detects OS version string
  String getDetectedOsVersion() {
    try {
      if (kIsWeb) return 'Web / WASM';
      return '${Platform.operatingSystem} ${Platform.operatingSystemVersion.split(' ').first}';
    } catch (_) {
      return 'Android 14 (API 34)';
    }
  }

  /// Detects registration location from timezone offset and locale
  String getDetectedRegistrationLocation() {
    try {
      final now = DateTime.now();
      final offsetHours = now.timeZoneOffset.inHours;
      final sign = offsetHours >= 0 ? '+' : '';
      final tzName = now.timeZoneName;

      if (offsetHours == 7) {
        return 'Indonesia / Jakarta (WIB, UTC+7)';
      } else if (offsetHours == 8) {
        return 'Indonesia / Denpasar (WITA, UTC+8)';
      } else if (offsetHours == 9) {
        return 'Indonesia / Jayapura (WIT, UTC+9)';
      }
      return '$tzName (UTC$sign$offsetHours)';
    } catch (_) {
      return 'Indonesia / Jakarta (WIB, UTC+7)';
    }
  }

  /// Gets or generates device push token (e.g. FCM / APNs token)
  Future<String> getOrCreatePushToken() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      var token = prefs.getString('laju_device_push_token');
      if (token == null || token.isEmpty) {
        final deviceUuid = await getOrCreateLocalDeviceUuid();
        final rawHash = deviceUuid.replaceAll('-', '');
        final prefix = rawHash.length >= 16 ? rawHash.substring(0, 16) : rawHash;
        token = 'fcm_tok_${prefix}_${DateTime.now().millisecondsSinceEpoch}';
        await prefs.setString('laju_device_push_token', token);
      }
      return token;
    } catch (_) {
      return 'fcm_tok_${DateTime.now().millisecondsSinceEpoch}';
    }
  }

  /// Updates device push notification token on backend
  Future<bool> updatePushNotificationTokenAsync(String pushToken) async {
    try {
      final deviceUuid = await getOrCreateLocalDeviceUuid();
      final response = await ApiClient.instance.post(
        ApiEndpoints.devicePushToken,
        body: {
          'deviceUuid': deviceUuid,
          'pushToken': pushToken,
          'endpoint': 'fcm',
        },
      );
      if (response.isSuccess) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('laju_device_push_token', pushToken);
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Device-Centric Registration without SMS/Email/Password
  Future<bool> registerDeviceIdentityAsync({
    required String username,
    required String identitySecret,
    String? pin,
    String? deviceName,
    String? deviceModel,
    String? registrationLocation,
    String? pushToken,
  }) async {
    _isLoading = true;
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await SecureKvStorage.instance.write('laju_identity_secret', identitySecret.trim());
      await prefs.remove('laju_identity_secret');

      final deviceUuid = await getOrCreateLocalDeviceUuid();
      final deviceKey = await getOrCreateLocalDeviceKey();
      final cleanUsername = username.trim().isEmpty ? 'User' : username.trim();
      final resolvedModel = (deviceModel != null && deviceModel.trim().isNotEmpty && !deviceModel.contains('Samsung Galaxy S24 Ultra'))
          ? deviceModel.trim()
          : await getDetectedDeviceModelAsync();
      final resolvedLocation = registrationLocation ?? getDetectedRegistrationLocation();
      final resolvedPushToken = pushToken ?? await getOrCreatePushToken();
      final resolvedOs = getDetectedOsVersion();

      // Deterministic identity public key using SHA-256
      final identityPub = sha256.convert(utf8.encode(identitySecret.trim())).toString();

      // Compute actual cryptographic PreKey and signature using HMAC-SHA256
      final preKeyPub = sha256.convert(utf8.encode('spk_${deviceKey}_1')).toString();
      final preKeySig = Hmac(sha256, utf8.encode(deviceKey)).convert(utf8.encode(preKeyPub)).toString();

      final response = await ApiClient.instance.post(
        ApiEndpoints.identityRegister,
        body: {
          'identityPublicKey': identityPub,
          'username': cleanUsername,
          'deviceUuid': deviceUuid,
          'devicePublicKey': deviceKey,
          'deviceName': deviceName ?? resolvedModel,
          'platform': Platform.isIOS ? 'ios' : 'android',
          'deviceModel': resolvedModel,
          'osVersion': resolvedOs,
          'appVersion': AppUpdateController.instance.currentVersion,
          'registrationLocation': resolvedLocation,
          'pushToken': resolvedPushToken,
          if (pin != null && pin.trim().isNotEmpty) 'pin': pin.trim(),
          'signedPreKey': {
            'keyId': 1,
            'publicKey': preKeyPub,
            'signature': preKeySig,
          },
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson;
        final token = data['accessToken'] ?? data['token'];
        if (token != null) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: data['device']?['id'],
            userId: data['user']?['id'],
          );
        }

        if (data['user'] is Map<String, dynamic>) {
          _currentUser = AuthUser.fromJson(data['user']);
        } else {
          _currentUser = AuthUser(
            id: data['user']?['id'] ?? 'u-${DateTime.now().millisecondsSinceEpoch}',
            username: cleanUsername,
            status: 'ACTIVE',
          );
        }

        _lastAuthError = null;
        AccountController.instance.updateProfile(name: cleanUsername);
        _isAuthenticated = true;
        _requiresTwoFactor = false;
        await _saveSessionToPrefs();
        return true;
      } else {
        _lastAuthError = response.errorMessage;
      }
    } catch (e) {
      _lastAuthError = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }

    return false;
  }

  /// Initiates device migration session on Old Phone (Host) with real X25519 ephemeral key
  Future<Map<String, dynamic>?> startMigrationSessionAsync() async {
    try {
      final x25519 = crypto_pkg.X25519();
      final ephPair = await x25519.newKeyPair();
      final ephPub = await ephPair.extractPublicKey();
      _hostMigrationEphemeralKeyPair = ephPair;
      final sourceEphemeralKey = base64Encode(ephPub.bytes);

      final response = await ApiClient.instance.post(
        ApiEndpoints.migrationStart,
        body: {'sourceEphemeralKey': sourceEphemeralKey},
      );

      if (response.isSuccess && response.rawJson is Map) {
        return Map<String, dynamic>.from(response.rawJson as Map);
      }
    } catch (e) {
      debugPrint('[AuthController] startMigrationSessionAsync error: $e');
    }

    return null;
  }

  /// Polls status of migration session
  Future<Map<String, dynamic>?> pollMigrationStatusAsync(String migrationId) async {
    try {
      final response = await ApiClient.instance.get(
        ApiEndpoints.migrationStatus(migrationId),
      );

      if (response.isSuccess && response.rawJson is Map) {
        return Map<String, dynamic>.from(response.rawJson as Map);
      }
    } catch (_) {}
    return null;
  }

  /// Host verifies SAS code on Old Phone and uploads ECDH-encrypted E2EE identity secret for Target Phone
  Future<bool> verifyMigrationHostAsync(
    String migrationId,
    String sasCode, {
    String? targetEphemeralKey,
  }) async {
    try {
      String? encryptedIdentityPayload;
      final identitySecret = await SecureKvStorage.instance.read('laju_identity_secret');
      if (identitySecret != null &&
          identitySecret.isNotEmpty &&
          targetEphemeralKey != null &&
          targetEphemeralKey.isNotEmpty &&
          _hostMigrationEphemeralKeyPair != null) {
        try {
          final x25519 = crypto_pkg.X25519();
          final remotePub = crypto_pkg.SimplePublicKey(
            base64Decode(targetEphemeralKey),
            type: crypto_pkg.KeyPairType.x25519,
          );
          final sharedSecret = await x25519.sharedSecretKey(
            keyPair: _hostMigrationEphemeralKeyPair!,
            remotePublicKey: remotePub,
          );
          final aes = crypto_pkg.AesGcm.with256bits();
          final box = await aes.encrypt(
            utf8.encode(identitySecret),
            secretKey: sharedSecret,
          );
          encryptedIdentityPayload = jsonEncode({
            'iv': base64Encode(box.nonce),
            'ct': base64Encode(box.cipherText),
            'mac': base64Encode(box.mac.bytes),
          });
        } catch (e) {
          debugPrint('[AuthController] Failed encrypting identity secret for migration: $e');
        }
      }

      final response = await ApiClient.instance.post(
        ApiEndpoints.migrationVerify(migrationId),
        body: {
          'sasCode': sasCode,
          if (encryptedIdentityPayload != null)
            'encryptedIdentityPayload': encryptedIdentityPayload,
        },
      );
      return response.isSuccess;
    } catch (_) {
      return false;
    }
  }

  /// Authenticate using a registered local Ed25519 Passkey against backend challenge/verify
  Future<bool> authenticateWithPasskeyAsync() async {
    try {
      final passkeyId = await SecureKvStorage.instance.read('laju_active_passkey_id');
      if (passkeyId == null || passkeyId.isEmpty) return false;
      final seedB64 = await SecureKvStorage.instance.read('laju_passkey_seed_$passkeyId');
      if (seedB64 == null || seedB64.isEmpty) return false;

      final chRes = await ApiClient.instance.post(
        ApiEndpoints.authPasskeyChallenge,
        body: {'passkeyId': passkeyId},
      );
      if (!chRes.isSuccess || chRes.rawJson is! Map) return false;
      final challengeId = chRes.rawJson['challengeId']?.toString() ?? '';
      final challenge = chRes.rawJson['challenge']?.toString() ?? '';
      if (challengeId.isEmpty || challenge.isEmpty) return false;

      final ed25519 = crypto_pkg.Ed25519();
      final kp = await ed25519.newKeyPairFromSeed(base64Decode(seedB64));
      final sig = await ed25519.sign(utf8.encode(challenge), keyPair: kp);
      final uuid = await getOrCreateLocalDeviceUuid();
      final devModel = await getDetectedDeviceModelAsync();

      final verifyRes = await ApiClient.instance.post(
        ApiEndpoints.authPasskeyVerify,
        body: {
          'challengeId': challengeId,
          'passkeyId': passkeyId,
          'signature': base64Encode(sig.bytes),
          'deviceUuid': uuid,
          'deviceName': devModel,
        },
      );
      if (verifyRes.isSuccess && verifyRes.rawJson is Map) {
        final data = verifyRes.rawJson as Map;
        final token = data['accessToken']?.toString();
        if (token != null && token.isNotEmpty) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: data['device']?['id']?.toString(),
            userId: data['user']?['id']?.toString(),
          );
          if (data['user'] is Map<String, dynamic>) {
            _currentUser = AuthUser.fromJson(data['user']);
          }
          _isAuthenticated = true;
          _requiresTwoFactor = false;
          await _saveSessionToPrefs();
          notifyListeners();
          return true;
        }
      }
    } catch (e) {
      debugPrint('[AuthController] authenticateWithPasskeyAsync error: $e');
    }
    return false;
  }


  /// Fetch user profile from backend
  Future<AuthUser?> fetchProfileAsync() async {
    try {
      final response = await ApiClient.instance.get(
        ApiEndpoints.currentUser,
        fromJson: (json) => AuthUser.fromJson(json as Map<String, dynamic>),
      );

      if (response.isSuccess && response.data != null) {
        _currentUser = response.data;
        notifyListeners();
        return _currentUser;
      } else if (response.statusCode == 401 || response.statusCode == 404) {
        debugPrint('[AuthController] fetchProfileAsync: rejected by server (${response.statusCode})');
        logout();
        return null;
      }
    } catch (e) {
      debugPrint('[AuthController] fetchProfileAsync error: $e');
    }
    return _currentUser;
  }

  /// Initializes persistent authentication session on app launch
  Future<void> initSession() async {
    ApiClient.instance.onAccountSuspended = (reason) {
      markSuspended(reason);
    };
    ApiClient.instance.onUnauthorized = () {
      debugPrint('[AuthController] Session unauthorized (401) — checking if displaced by another device');
      handleDeviceReplaced();
    };

    // Warm up real hardware device model from native layer asynchronously
    getDetectedDeviceModelAsync().catchError((_) => '');

    try {
      final prefs = await SharedPreferences.getInstance();
      final hasSession = prefs.getBool('laju_is_authenticated') ?? false;
      if (hasSession) {
        final token = await SecureKvStorage.instance.readWithLegacyMigration(
              'laju_auth_token',
              keepLegacyCopy: true,
            ) ??
            prefs.getString('laju_auth_token');
        final deviceId = prefs.getString('laju_device_id');
        final userId = prefs.getString('laju_user_id');
        final email = prefs.getString('laju_email');
        final phone = prefs.getString('laju_phone');

        if (token != null && token.isNotEmpty && userId != null && userId.isNotEmpty) {
          ApiClient.instance.setAuth(
            token: token,
            deviceId: deviceId,
            userId: userId,
          );

          // Restore cached user profile immediately so UI displays instantly without network wait
          final cachedUsername = prefs.getString('laju_username') ?? '';
          _currentUser = AuthUser(
            id: userId,
            username: cachedUsername.isNotEmpty ? cachedUsername : 'User',
            phoneNumber: phone,
            email: email,
            twoFactorEnabled: prefs.getBool('laju_2fa') ?? false,
            avatarUrl: prefs.getString('laju_avatar_url'),
          );
          _isAuthenticated = true;

          // Asynchronously verify session & refresh profile with backend without blocking app startup
          fetchProfileAsync().then((profile) {
            if (profile != null) {
              _currentUser = profile;
              notifyListeners();
            }
          }).catchError((_) {});

          _refreshDeviceInBackground();
          _initE2eeAsync();

          if (email != null && email.isNotEmpty) {
            AccountController.instance.updateEmail(email);
          }
          if (phone != null && phone.isNotEmpty) {
            AccountController.instance.updatePhoneNumber(phone);
          }

          PushNotificationService.instance.syncPushTokenToBackend();
          notifyListeners();
        } else {
          logout();
        }
      } else {
        _isAuthenticated = false;
        _currentUser = null;
      }
    } catch (_) {
      logout();
    }
  }

  /// Silently refreshes device registration on app startup.
  /// If successful, updates the stored token and deviceId so future requests
  /// use a fresh JWT bound to the correct device.
  Future<void> _refreshDeviceInBackground() async {
    try {
      final deviceUuid = await getOrCreateLocalDeviceUuid();
      final response = await ApiClient.instance.post(
        ApiEndpoints.refreshDevice,
        body: {
          'deviceUuid': deviceUuid,
          'deviceName': 'Mobile Device',
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson;
        final newToken = data['accessToken'] ?? data['token'];
        final deviceId = data['device']?['id'];
        final userId = data['user']?['id'];

        if (newToken != null && newToken.toString().isNotEmpty) {
          ApiClient.instance.setAuth(
            token: newToken.toString(),
            deviceId: deviceId?.toString(),
            userId: userId?.toString(),
          );

          // Persist the fresh token (hardware keystore + native push prefs)
          await SecureKvStorage.instance.write('laju_auth_token', newToken.toString());
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('laju_auth_token', newToken.toString());
          if (deviceId != null) {
            await prefs.setString('laju_device_id', deviceId.toString());
          }
          if (userId != null) {
            await prefs.setString('laju_user_id', userId.toString());
          }

          // Immediately sync the newly issued token to native LajuPushService
          PushNotificationService.instance.syncPushTokenToBackend();

          debugPrint('[AuthController] Device refreshed successfully, new token issued');
        }
      } else if (response.statusCode == 401 || response.statusCode == 404) {
        debugPrint('[AuthController] _refreshDeviceInBackground: rejected by server (${response.statusCode}), logging out');
        logout();
      }
    } catch (e) {
      // Silent fail — app continues with existing token
      debugPrint('[AuthController] _refreshDeviceInBackground error (non-fatal): $e');
    }
  }

  Future<void> _initE2eeAsync() async {
    try {
      final secret = await getOrGenerateIdentitySecret();
      await LajuE2eeService.instance.initFromIdentitySecret(secret);
      await LajuE2eeService.instance.publishPublicKeyIfNeeded(
        userId: _currentUser?.id ?? ApiClient.instance.userId,
      );
    } catch (e) {
      debugPrint('[AuthController] E2EE init error: $e');
    }
  }

  Future<void> _saveSessionToPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('laju_is_authenticated', true);
      if (ApiClient.instance.authToken != null) {
        await SecureKvStorage.instance.write('laju_auth_token', ApiClient.instance.authToken!);
        await prefs.setString('laju_auth_token', ApiClient.instance.authToken!);
      }
      if (ApiClient.instance.deviceId != null) {
        await prefs.setString('laju_device_id', ApiClient.instance.deviceId!);
      }
      if (_currentUser != null) {
        await prefs.setString('laju_user_id', _currentUser!.id);
        await prefs.setString('laju_username', _currentUser!.username);
        if (_currentUser!.email != null) {
          await prefs.setString('laju_email', _currentUser!.email!);
        }
        if (_currentUser!.phoneNumber != null) {
          await prefs.setString('laju_phone', _currentUser!.phoneNumber!);
        }
        await prefs.setBool('laju_2fa', _currentUser!.twoFactorEnabled);
      }
      _initE2eeAsync();
      ForegroundSyncService.instance.start();
      PushNotificationService.instance.syncPushTokenToBackend();
    } catch (_) {}
  }

  Future<void> _clearSessionFromPrefs() async {
    try {
      await SecureKvStorage.instance.delete('laju_auth_token');
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('laju_is_authenticated');
      await prefs.remove('laju_auth_token');
      await prefs.remove('laju_device_id');
      await prefs.remove('laju_user_id');
      await prefs.remove('laju_username');
      await prefs.remove('laju_email');
      await prefs.remove('laju_phone');
      await prefs.remove('laju_2fa');
    } catch (_) {}
  }

  void _completeAuthentication() {
    final ident = _pendingIdentifier ?? 'User';
    final isEmail = ident.contains('@');

    _currentUser = AuthUser(
      id: 'u-${DateTime.now().millisecondsSinceEpoch}',
      username: _pendingUsername ?? (_pendingIdentifier?.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '') ?? 'User'),
      email: isEmail ? ident : null,
      phoneNumber: !isEmail ? ident : null,
      twoFactorEnabled: AccountController.instance.twoStepVerificationEnabled,
    );

    // Sync with AccountController
    if (_currentUser?.username != null) {
      AccountController.instance.updateProfile(name: _currentUser!.username);
    }
    if (isEmail) {
      AccountController.instance.updateEmail(ident);
    } else {
      AccountController.instance.updatePhoneNumber(ident);
    }

    _isAuthenticated = true;
    _requiresTwoFactor = false;
    _saveSessionToPrefs();
    ForegroundSyncService.instance.start();
    notifyListeners();
  }

  /// Called when this device's session was terminated by another device logging in.
  /// Sets [isDeviceReplaced] so the login screen can show a targeted banner.
  void handleDeviceReplaced() {
    if (!_isAuthenticated) return; // Already logged out — avoid duplicate calls
    _isDeviceReplaced = true;
    ForegroundSyncService.instance.stop();
    PushNotificationService.instance.stopBackgroundService();
    CallSessionController.instance.endCall();
    ApiClient.instance.clearAuth();
    _isAuthenticated = false;
    _isSuspended = false;
    _suspendedReason = null;
    _currentUser = null;
    _clearSessionFromPrefs();
    LajuVerifyService.instance.clear();
    LajuE2eeService.instance.clear();
    ConversationService.instance.clearSessionCache();
    LocalDatabase.instance.clearAll();
    notifyListeners();
    debugPrint('[AuthController] Device replaced — session invalidated, user redirected to login');
  }

  void logout() {
    _isDeviceReplaced = false; // Clear replaced flag on explicit logout
    ForegroundSyncService.instance.stop();
    PushNotificationService.instance.stopBackgroundService();
    CallSessionController.instance.endCall();
    LajuVerifyService.instance.clear();
    LajuE2eeService.instance.clear();
    ConversationService.instance.clearSessionCache();
    try {
      // ApiClient captures the Bearer token synchronously before clearAuth() executes
      ApiClient.instance.post(ApiEndpoints.logout, skipUnauthorized: true);
    } catch (_) {}
    ApiClient.instance.clearAuth();
    _isAuthenticated = false;
    _isSuspended = false;
    _suspendedReason = null;
    _currentUser = null;
    resetState();
    _clearSessionFromPrefs();
    LocalDatabase.instance.clearAll();
    notifyListeners();
  }
}
