import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart' as crypto_pkg;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/core.dart';
import '../../auth/domain/auth_controller.dart';

class PasskeyItem {
  final String id;
  final String name;
  final String device;
  final DateTime createdAt;

  PasskeyItem({
    required this.id,
    required this.name,
    required this.device,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'device': device,
        'createdAt': createdAt.toIso8601String(),
      };

  factory PasskeyItem.fromJson(Map<String, dynamic> json) => PasskeyItem(
        id: json['id'] ?? '',
        name: json['name'] ?? '',
        device: json['device'] ?? '',
        createdAt: json['createdAt'] != null
            ? DateTime.tryParse(json['createdAt']) ?? DateTime.now()
            : DateTime.now(),
      );
}

class LajuContactItem {
  final String id;
  final String username;
  final String? displayName;
  final String? avatarUrl;
  final String? about;
  final String? phoneNumber;
  final int trustScore;
  final bool isVerified;
  final DateTime addedAt;

  const LajuContactItem({
    required this.id,
    required this.username,
    this.displayName,
    this.avatarUrl,
    this.about,
    this.phoneNumber,
    this.trustScore = 100,
    this.isVerified = true,
    required this.addedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'displayName': displayName,
        'avatarUrl': avatarUrl,
        'about': about,
        'phoneNumber': phoneNumber,
        'trustScore': trustScore,
        'isVerified': isVerified,
        'addedAt': addedAt.toIso8601String(),
      };

  factory LajuContactItem.fromJson(Map<String, dynamic> json) => LajuContactItem(
        id: json['id'] ?? '',
        username: json['username'] ?? '',
        displayName: json['displayName'],
        avatarUrl: json['avatarUrl'],
        about: json['about'],
        phoneNumber: json['phoneNumber'],
        trustScore: json['trustScore'] ?? 100,
        isVerified: json['isVerified'] ?? true,
        addedAt: json['addedAt'] != null
            ? DateTime.tryParse(json['addedAt']) ?? DateTime.now()
            : DateTime.now(),
      );
}

class AccountController extends ChangeNotifier {
  AccountController._();
  static final AccountController instance = AccountController._();

  // User Profile
  String _userName = 'User';
  String _phoneNumber = '';
  String _about = 'Available';
  String _avatarUrl = '';
  int _trustScore = 100;

  // Account Security
  String _email = '';
  bool _isEmailVerified = false;
  bool _securityNotificationsEnabled = true;
  bool _twoStepVerificationEnabled = true;
  String _twoStepPin = '';
  String _twoStepRecoveryEmail = '';

  // Passkeys
  final List<PasskeyItem> _passkeys = [];

  // Account Report
  String _accountReportStatus = 'none'; // 'none', 'requested', 'ready'
  DateTime? _accountReportRequestedDate;

  // Blocked Contacts (usernames/display names + mapped backend user IDs)
  final List<String> _blockedContacts = [];
  final Map<String, String> _blockedUserIdByName = {};
  int _qrVersion = 1;

  // Saved Contacts (Local + Synced LAJU Directory)
  final List<LajuContactItem> _savedContacts = [];

  int get qrVersion => _qrVersion;

  // Getters
  String get userName {
    if (_userName.isNotEmpty && _userName != 'User') return _userName;
    final authName = AuthController.instance.currentUser?.username;
    if (authName != null && authName.isNotEmpty) return authName;
    return _userName;
  }
  String get username => userName;
  String get phoneNumber => _phoneNumber;
  String get about => _about;
  String get avatarUrl {
    if (_avatarUrl.isNotEmpty) return _avatarUrl;
    final authAvatar = AuthController.instance.currentUser?.avatarUrl;
    if (authAvatar != null && authAvatar.isNotEmpty) return authAvatar;
    return '';
  }
  int get trustScore => _trustScore;
  String get email => _email;
  bool get isEmailVerified => _isEmailVerified;
  bool get securityNotificationsEnabled => _securityNotificationsEnabled;
  bool get twoStepVerificationEnabled => _twoStepVerificationEnabled;
  String get twoStepPin => _twoStepPin;
  String get twoStepRecoveryEmail => _twoStepRecoveryEmail;
  List<PasskeyItem> get passkeys => List.unmodifiable(_passkeys);
  String get accountReportStatus => _accountReportStatus;
  DateTime? get accountReportRequestedDate => _accountReportRequestedDate;
  List<String> get blockedContacts => List.unmodifiable(_blockedContacts);
  List<LajuContactItem> get savedContacts => List.unmodifiable(_savedContacts);

  String getDetectedDeviceModel() => AuthController.instance.getDetectedDeviceModel();

  /// Initializes profile and account settings from SharedPreferences
  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _userName = prefs.getString('laju_username') ?? _userName;
      _phoneNumber = prefs.getString('laju_phone') ?? _phoneNumber;
      _about = prefs.getString('laju_about') ?? _about;
      _avatarUrl = prefs.getString('laju_avatar_url') ?? '';
      _trustScore = prefs.getInt('laju_trust_score') ?? 100;
      _email = prefs.getString('laju_email') ?? _email;
      _isEmailVerified = prefs.getBool('laju_email_verified') ?? _isEmailVerified;
      _securityNotificationsEnabled = prefs.getBool('laju_security_notifications') ?? _securityNotificationsEnabled;
      _twoStepVerificationEnabled = prefs.getBool('laju_2fa') ?? true;
      _twoStepPin = prefs.getString('laju_2fa_pin') ?? _twoStepPin;
      if (_twoStepPin.isEmpty) {
        final appLockPin = prefs.getString('app_lock_pin');
        if (appLockPin != null && appLockPin.length == 6) {
          _twoStepPin = appLockPin;
          _twoStepVerificationEnabled = true;
        }
      }
      _twoStepRecoveryEmail = prefs.getString('laju_2fa_recovery_email') ?? _twoStepRecoveryEmail;
      final blocked = prefs.getStringList('laju_blocked_contacts');
      if (blocked != null) {
        _blockedContacts.clear();
        _blockedContacts.addAll(blocked);
      }
      final savedContactsRaw = prefs.getStringList('laju_saved_contacts_list');
      if (savedContactsRaw != null) {
        _savedContacts.clear();
        for (final item in savedContactsRaw) {
          try {
            _savedContacts.add(LajuContactItem.fromJson(jsonDecode(item) as Map<String, dynamic>));
          } catch (_) {}
        }
      }
      final passkeysRaw = prefs.getStringList('laju_passkeys_list');
      if (passkeysRaw != null) {
        _passkeys.clear();
        for (final item in passkeysRaw) {
          try {
            _passkeys.add(PasskeyItem.fromJson(jsonDecode(item) as Map<String, dynamic>));
          } catch (_) {}
        }
      }
      _accountReportStatus = prefs.getString('laju_account_report_status') ?? 'none';
      final reqDateStr = prefs.getString('laju_account_report_requested_date');
      if (reqDateStr != null) {
        _accountReportRequestedDate = DateTime.tryParse(reqDateStr);
        if (_accountReportStatus == 'requested' && _accountReportRequestedDate != null) {
          final diff = DateTime.now().difference(_accountReportRequestedDate!);
          if (diff.inDays >= 3) {
            _accountReportStatus = 'ready';
            await prefs.setString('laju_account_report_status', 'ready');
          }
        }
      }
      notifyListeners();
      syncProfileFromBackend();
      if (_avatarUrl.isNotEmpty) {
        _syncWithBackend();
      }
    } catch (e) {
      debugPrint('[AccountController] init error: $e');
    }
  }

  Future<void> updateTrustScore(int newScore) async {
    _trustScore = newScore.clamp(0, 100);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('laju_trust_score', _trustScore);
    } catch (_) {}
  }

  // Setters & Actions
  Future<void> updateProfile({String? name, String? about, String? avatarUrl}) async {
    if (name != null && name.trim().isNotEmpty) _userName = name.trim();
    if (about != null) _about = about.trim();
    if (avatarUrl != null) {
      if (avatarUrl.isNotEmpty && !avatarUrl.startsWith('http://') && !avatarUrl.startsWith('https://')) {
        // Save to internal permanent directory to prevent cache wipe
        _avatarUrl = await DeviceMediaService.savePermanentAvatar(avatarUrl);
      } else {
        _avatarUrl = avatarUrl;
      }
    }
    notifyListeners();
    _syncWithBackend();
    try {
      final prefs = await SharedPreferences.getInstance();
      if (name != null) await prefs.setString('laju_username', _userName);
      if (about != null) await prefs.setString('laju_about', _about);
      if (avatarUrl != null) await prefs.setString('laju_avatar_url', _avatarUrl);
    } catch (_) {}
  }

  Future<void> updatePhoneNumber(String newNumber) async {
    if (newNumber.trim().isNotEmpty) {
      _phoneNumber = newNumber.trim();
      notifyListeners();
      _syncWithBackend();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('laju_phone', _phoneNumber);
      } catch (_) {}
    }
  }

  Future<void> updateEmail(String newEmail) async {
    if (newEmail.trim().isNotEmpty) {
      _email = newEmail.trim();
      _isEmailVerified = true;
      notifyListeners();
      _syncWithBackend();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('laju_email', _email);
        await prefs.setBool('laju_email_verified', true);
      } catch (_) {}
    }
  }

  Future<void> setSecurityNotifications(bool enabled) async {
    _securityNotificationsEnabled = enabled;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('laju_security_notifications', enabled);
      if (ApiClient.instance.authToken != null) {
        await ApiClient.instance.patch(
          ApiEndpoints.currentUser,
          body: {'securityNotificationsEnabled': enabled},
        );
      }
    } catch (_) {}
  }

  Future<bool> setTwoStepVerification(bool enabled, {String? pin, String? email}) async {
    _twoStepVerificationEnabled = enabled;
    if (pin != null && pin.isNotEmpty) {
      _twoStepPin = pin;
      await AppLockController.instance.setPinCode(pin);
    }
    if (email != null) _twoStepRecoveryEmail = email;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('laju_2fa', enabled);
      if (pin != null && pin.isNotEmpty) {
        await prefs.setString('laju_2fa_pin', pin);
        await prefs.setString('app_lock_pin', pin);
      }
      if (email != null) await prefs.setString('laju_2fa_recovery_email', email);
    } catch (_) {}
    return _syncWithBackendAsync();
  }

  Future<void> syncProfileFromBackend() async {
    try {
      if (ApiClient.instance.authToken == null) return;
      final response = await ApiClient.instance.get(ApiEndpoints.currentUser);
      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson as Map<String, dynamic>;
        final prefs = await SharedPreferences.getInstance();
        final bAvatar = data['avatarUrl'] as String? ?? data['avatar'] as String?;
        if (bAvatar != null && bAvatar.isNotEmpty) {
          _avatarUrl = bAvatar;
          await prefs.setString('laju_avatar_url', _avatarUrl);
        }
        final bAbout = data['about'] as String? ?? data['status'] as String?;
        if (bAbout != null && bAbout.isNotEmpty && (_about.isEmpty || _about == 'Available')) {
          _about = bAbout;
          await prefs.setString('laju_about', _about);
        }
        if (data['email'] is String && (data['email'] as String).isNotEmpty) {
          _email = data['email'] as String;
          await prefs.setString('laju_email', _email);
        }
        if (data['phoneNumber'] is String && (data['phoneNumber'] as String).isNotEmpty) {
          _phoneNumber = data['phoneNumber'] as String;
          await prefs.setString('laju_phone', _phoneNumber);
        }
        if (data['twoFactorEnabled'] is bool) {
          _twoStepVerificationEnabled = data['twoFactorEnabled'] as bool;
          await prefs.setBool('laju_2fa', _twoStepVerificationEnabled);
        }
        if (data['securityNotificationsEnabled'] is bool) {
          _securityNotificationsEnabled = data['securityNotificationsEnabled'] as bool;
          await prefs.setBool('laju_security_notifications', _securityNotificationsEnabled);
        }
        if (data['qrVersion'] is num) {
          _qrVersion = (data['qrVersion'] as num).toInt();
          await prefs.setInt('laju_qr_version', _qrVersion);
        }
        notifyListeners();
      }
      await Future.wait([
        syncBlockedUsersFromBackend(),
        syncContactsFromBackend(),
        syncPasskeysFromBackend(),
      ]);
    } catch (_) {}
  }

  Future<int?> resetQrVersionOnBackend() async {
    try {
      final res = await ApiClient.instance.post(ApiEndpoints.userQrReset);
      if (res.isSuccess && res.rawJson is Map && res.rawJson['qrVersion'] is num) {
        _qrVersion = (res.rawJson['qrVersion'] as num).toInt();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt('laju_qr_version', _qrVersion);
        notifyListeners();
        return _qrVersion;
      }
    } catch (_) {}
    return null;
  }

  void _syncWithBackend() {
    _syncWithBackendAsync();
  }

  Future<bool> _syncWithBackendAsync() async {
    try {
      if (ApiClient.instance.authToken != null) {
        String? avatarPayload;
        if (_avatarUrl.isNotEmpty) {
          if (_avatarUrl.startsWith('http://') ||
              _avatarUrl.startsWith('https://') ||
              _avatarUrl.startsWith('/attachments/')) {
            avatarPayload = _avatarUrl;
          } else if (_avatarUrl.startsWith('data:')) {
            avatarPayload = _avatarUrl;
          } else {
            try {
              final file = File(_avatarUrl);
              if (await file.exists()) {
                final uploadRes = await ApiClient.instance.postMultipartFile(
                  ApiEndpoints.attachmentAvatar,
                  file: file,
                  fieldName: 'file',
                  filename: 'avatar_${DateTime.now().millisecondsSinceEpoch}.jpg',
                  mimeType: 'image/jpeg',
                );
                if (uploadRes.isSuccess && uploadRes.rawJson is Map && uploadRes.rawJson['url'] != null) {
                  avatarPayload = uploadRes.rawJson['url'].toString();
                  _avatarUrl = avatarPayload;
                }
              }
            } catch (e) {
              debugPrint('[AccountController] error uploading avatar file: $e');
            }
          }
        }

        final body = <String, dynamic>{
          'username': _userName,
          'twoFactorEnabled': _twoStepVerificationEnabled,
          'securityNotificationsEnabled': _securityNotificationsEnabled,
        };
        if (_email.trim().isNotEmpty) body['email'] = _email.trim();
        if (_phoneNumber.trim().isNotEmpty) body['phoneNumber'] = _phoneNumber.trim();
        if (_about.trim().isNotEmpty) body['status'] = _about.trim();
        if (_twoStepPin.trim().isNotEmpty) body['twoFactorPin'] = _twoStepPin.trim();
        if (avatarPayload != null && avatarPayload.isNotEmpty) body['avatarUrl'] = avatarPayload;

        final res = await ApiClient.instance.patch(
          ApiEndpoints.currentUser,
          body: body,
        );
        if (res.isSuccess) {
          debugPrint('[AccountController] profile successfully synced to backend');
          return true;
        } else {
          debugPrint('[AccountController] profile sync failed: ${res.statusCode} ${res.errorMessage}');
          return false;
        }
      }
    } catch (e) {
      debugPrint('[AccountController] _syncWithBackend error: $e');
    }
    return false;
  }

  Future<void> syncPasskeysFromBackend() async {
    try {
      if (ApiClient.instance.authToken == null) return;
      final res = await ApiClient.instance.get(ApiEndpoints.authPasskeys);
      if (res.isSuccess && res.rawJson is Map && res.rawJson['passkeys'] is List) {
        final raw = res.rawJson['passkeys'] as List;
        _passkeys
          ..clear()
          ..addAll(raw.whereType<Map>().map((m) => PasskeyItem(
                id: m['id']?.toString() ?? '',
                name: m['name']?.toString() ?? 'Passkey',
                device: '${m['deviceModel'] ?? 'Mobile Device'} (${m['algorithm'] ?? 'Ed25519'})',
                createdAt: DateTime.tryParse(m['createdAt']?.toString() ?? '') ?? DateTime.now(),
              )));
        notifyListeners();
        await _persistPasskeys();
      }
    } catch (_) {}
  }

  Future<bool> addPasskey(String name, String device) async {
    try {
      // Generate real Ed25519 cryptographic passkey pair
      final ed25519 = crypto_pkg.Ed25519();
      final keyPair = await ed25519.newKeyPair();
      final pubKey = await keyPair.extractPublicKey();
      final seedBytes = await keyPair.extractPrivateKeyBytes();
      final pubB64 = base64Encode(pubKey.bytes);
      final seedB64 = base64Encode(seedBytes);

      final res = await ApiClient.instance.post(
        ApiEndpoints.authPasskeysRegister,
        body: {
          'name': name,
          'publicKey': pubB64,
          'algorithm': 'Ed25519',
          'deviceModel': device,
        },
      );
      if (!res.isSuccess || res.rawJson is! Map || res.rawJson['passkey'] is! Map) {
        return false;
      }

      final pk = res.rawJson['passkey'] as Map;
      final passkeyId = pk['id']?.toString() ?? '';
      if (passkeyId.isEmpty) return false;

      // Store Ed25519 private key seed securely in hardware-backed keystore
      await SecureKvStorage.instance.write('laju_passkey_seed_$passkeyId', seedB64);
      await SecureKvStorage.instance.write('laju_active_passkey_id', passkeyId);

      _passkeys.insert(
        0,
        PasskeyItem(
          id: passkeyId,
          name: pk['name']?.toString() ?? name,
          device: '${pk['deviceModel'] ?? device} (Ed25519)',
          createdAt: DateTime.tryParse(pk['createdAt']?.toString() ?? '') ?? DateTime.now(),
        ),
      );
      notifyListeners();
      await _persistPasskeys();
      await AppLockController.instance.setBiometricEnabled(true);
      await AppLockController.instance.setAppLockEnabled(true);
      return true;
    } catch (e) {
      debugPrint('[AccountController] addPasskey error: $e');
      return false;
    }
  }

  Future<bool> removePasskey(String id) async {
    try {
      final res = await ApiClient.instance.delete(ApiEndpoints.authPasskeyById(id));
      if (!res.isSuccess && res.statusCode != 404) {
        return false;
      }
      await SecureKvStorage.instance.delete('laju_passkey_seed_$id');
      _passkeys.removeWhere((p) => p.id == id);
      notifyListeners();
      await _persistPasskeys();
      if (_passkeys.isEmpty) {
        await SecureKvStorage.instance.delete('laju_active_passkey_id');
        await AppLockController.instance.setBiometricEnabled(false);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _persistPasskeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _passkeys.map((p) => jsonEncode(p.toJson())).toList();
      await prefs.setStringList('laju_passkeys_list', list);
    } catch (_) {}
  }

  Future<void> requestAccountReport() async {
    _accountReportStatus = 'requested';
    _accountReportRequestedDate = DateTime.now();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('laju_account_report_status', _accountReportStatus);
      await prefs.setString('laju_account_report_requested_date', _accountReportRequestedDate!.toIso8601String());
    } catch (_) {}
  }

  Future<void> cancelAccountReport() async {
    _accountReportStatus = 'none';
    _accountReportRequestedDate = null;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('laju_account_report_status');
      await prefs.remove('laju_account_report_requested_date');
    } catch (_) {}
  }

  Future<void> setAccountReportReady() async {
    _accountReportStatus = 'ready';
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('laju_account_report_status', 'ready');
    } catch (_) {}
  }

  Future<void> syncBlockedUsersFromBackend() async {
    try {
      if (ApiClient.instance.authToken == null) return;
      final res = await ApiClient.instance.get(ApiEndpoints.userBlocked);
      if (res.isSuccess && res.rawJson is Map && res.rawJson['blocked'] is List) {
        final raw = res.rawJson['blocked'] as List;
        _blockedContacts.clear();
        _blockedUserIdByName.clear();
        for (final row in raw.whereType<Map>()) {
          final uname = row['username']?.toString().trim() ?? '';
          final uid = row['id']?.toString().trim() ?? '';
          if (uname.isNotEmpty) {
            _blockedContacts.add(uname);
            if (uid.isNotEmpty) {
              _blockedUserIdByName[uname.toLowerCase()] = uid;
              _blockedUserIdByName[uid.toLowerCase()] = uid;
            }
          }
        }
        notifyListeners();
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('laju_blocked_contacts', _blockedContacts);
      }
    } catch (_) {}
  }

  bool isContactBlocked(String identifier) {
    final clean = identifier.trim().toLowerCase().replaceFirst('@', '');
    if (clean.isEmpty) return false;
    if (_blockedUserIdByName.containsKey(clean)) return true;
    for (final b in _blockedContacts) {
      final cleanB = b.trim().toLowerCase().replaceFirst('@', '');
      if (cleanB == clean) return true;
    }
    return false;
  }

  Future<bool> addBlockedContact(String name, {String? userId}) async {
    final clean = name.trim();
    final targetKey = (userId != null && userId.trim().isNotEmpty) ? userId.trim() : clean;
    if (targetKey.isEmpty) return false;
    if (ApiClient.instance.authToken != null) {
      try {
        final res = await ApiClient.instance.post(
          ApiEndpoints.userBlocked,
          body: {'targetUserId': targetKey},
        );
        if (res.isSuccess && res.rawJson is Map) {
          final resolvedUid = res.rawJson['blockedUserId']?.toString() ?? targetKey;
          final resolvedName = res.rawJson['username']?.toString() ?? clean;
          if (!_blockedContacts.any((e) => e.toLowerCase() == resolvedName.toLowerCase())) {
            _blockedContacts.add(resolvedName);
          }
          _blockedUserIdByName[resolvedName.toLowerCase()] = resolvedUid;
          _blockedUserIdByName[resolvedUid.toLowerCase()] = resolvedUid;
          notifyListeners();
          final prefs = await SharedPreferences.getInstance();
          await prefs.setStringList('laju_blocked_contacts', _blockedContacts);
          return true;
        }
      } catch (_) {}
    }
    if (clean.isNotEmpty && !_blockedContacts.any((e) => e.toLowerCase() == clean.toLowerCase())) {
      _blockedContacts.add(clean);
      notifyListeners();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('laju_blocked_contacts', _blockedContacts);
      } catch (_) {}
    }
    return true;
  }

  Future<bool> removeBlockedContact(String nameOrId) async {
    final clean = nameOrId.trim().toLowerCase().replaceFirst('@', '');
    final mappedId = _blockedUserIdByName[clean] ?? nameOrId.trim();
    if (ApiClient.instance.authToken != null) {
      try {
        await ApiClient.instance.delete(ApiEndpoints.userBlockedById(mappedId));
      } catch (_) {}
    }
    _blockedContacts.removeWhere((item) {
      final itemClean = item.trim().toLowerCase().replaceFirst('@', '');
      return itemClean == clean || _blockedUserIdByName[itemClean]?.toLowerCase() == clean;
    });
    _blockedUserIdByName.remove(clean);
    _blockedUserIdByName.remove(mappedId.toLowerCase());
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('laju_blocked_contacts', _blockedContacts);
    } catch (_) {}
    return true;
  }

  Future<void> syncContactsFromBackend() async {
    try {
      if (ApiClient.instance.authToken == null) return;
      final res = await ApiClient.instance.get(ApiEndpoints.userContacts);
      if (res.isSuccess && res.rawJson is Map && res.rawJson['contacts'] is List) {
        final raw = res.rawJson['contacts'] as List;
        _savedContacts
          ..clear()
          ..addAll(raw.whereType<Map>().map((m) => LajuContactItem(
                id: m['id']?.toString() ?? '',
                username: m['username']?.toString() ?? '',
                displayName: m['displayName']?.toString(),
                phoneNumber: m['phoneNumber']?.toString(),
                avatarUrl: m['avatarUrl']?.toString(),
                addedAt: DateTime.tryParse(m['createdAt']?.toString() ?? '') ?? DateTime.now(),
              )));
        notifyListeners();
        await _persistSavedContacts();
      }
    } catch (_) {}
  }

  bool isContactSaved(String userIdOrUsername) {
    final query = userIdOrUsername.trim().toLowerCase().replaceFirst('@', '');
    return _savedContacts.any((c) =>
        c.id.toLowerCase() == query || c.username.toLowerCase() == query);
  }

  Future<void> addSavedContact(LajuContactItem contact) async {
    final existingIdx = _savedContacts.indexWhere(
        (c) => c.id == contact.id || c.username.toLowerCase() == contact.username.toLowerCase());
    if (existingIdx >= 0) {
      _savedContacts[existingIdx] = contact;
    } else {
      _savedContacts.insert(0, contact);
    }
    notifyListeners();
    await _persistSavedContacts();
    if (ApiClient.instance.authToken != null) {
      try {
        await ApiClient.instance.post(
          ApiEndpoints.userContacts,
          body: {
            'contactUserId': contact.id.isNotEmpty ? contact.id : contact.username,
            if (contact.displayName != null) 'displayName': contact.displayName,
            if (contact.phoneNumber != null) 'phoneNumber': contact.phoneNumber,
          },
        );
      } catch (_) {}
    }
  }

  Future<void> removeSavedContact(String contactIdOrUsername) async {
    final q = contactIdOrUsername.trim().toLowerCase().replaceFirst('@', '');
    _savedContacts.removeWhere(
        (c) => c.id.toLowerCase() == q || c.username.toLowerCase() == q);
    notifyListeners();
    await _persistSavedContacts();
    if (ApiClient.instance.authToken != null) {
      try {
        await ApiClient.instance.delete(ApiEndpoints.userContactById(contactIdOrUsername.trim()));
      } catch (_) {}
    }
  }

  Future<void> _persistSavedContacts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _savedContacts.map((c) => jsonEncode(c.toJson())).toList();
      await prefs.setStringList('laju_saved_contacts_list', list);
    } catch (_) {}
  }

  Future<void> resetAccount() async {
    _userName = 'User';
    _phoneNumber = '';
    _about = 'Available';
    _avatarUrl = '';
    _email = '';
    _isEmailVerified = false;
    _securityNotificationsEnabled = true;
    _twoStepVerificationEnabled = false;
    _twoStepPin = '';
    _twoStepRecoveryEmail = '';
    _passkeys.clear();
    _accountReportStatus = 'none';
    _accountReportRequestedDate = null;
    _blockedContacts.clear();
    _blockedUserIdByName.clear();
    _savedContacts.clear();
    _qrVersion = 1;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      const keysToClear = [
        'laju_username',
        'laju_phone',
        'laju_about',
        'laju_avatar_url',
        'laju_email',
        'laju_email_verified',
        'laju_security_notifications',
        'laju_2fa',
        'laju_2fa_pin',
        'laju_2fa_recovery_email',
        'app_lock_pin',
        'app_lock_enabled',
        'app_lock_biometric',
        'laju_passkeys_list',
        'laju_account_report_status',
        'laju_account_report_requested_date',
        'laju_blocked_contacts',
        'blocked_user_ids',
        'laju_saved_contacts_list',
        'laju_qr_version',
      ];
      for (final k in keysToClear) {
        await prefs.remove(k);
      }
      await SecureKvStorage.instance.delete('laju_active_passkey_id');
    } catch (_) {}
  }
}
