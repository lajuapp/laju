import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/core.dart';

class PrivacyController extends ChangeNotifier {
  PrivacyController._();
  static final PrivacyController instance = PrivacyController._();

  // Settings
  String _lastSeen = 'My contacts'; // 'Everyone', 'My contacts', 'My contacts except...', 'Nobody'
  String _profilePhoto = 'My contacts'; // 'Everyone', 'My contacts', 'My contacts except...', 'Nobody'
  String _about = 'Everyone'; // 'Everyone', 'My contacts', 'Nobody'
  String _groups = 'Everyone'; // 'Everyone', 'My contacts', 'Nobody'
  String _disappearingTimer = 'Off'; // 'Off', '24 hours', '7 days', '90 days'
  bool _readReceipts = true;
  List<String> _lastSeenExcludedIds = [];
  List<String> _profilePhotoExcludedIds = [];

  // Getters
  String get lastSeen => _lastSeen;
  String get profilePhoto => _profilePhoto;
  String get about => _about;
  String get groups => _groups;
  String get disappearingTimer => _disappearingTimer;
  String get defaultDisappearingTimer => _disappearingTimer;
  bool get readReceipts => _readReceipts;
  List<String> get lastSeenExcludedIds => List.unmodifiable(_lastSeenExcludedIds);
  List<String> get profilePhotoExcludedIds => List.unmodifiable(_profilePhotoExcludedIds);

  bool get isOnlineVisible => _lastSeen != 'Nobody';
  bool get isProfilePhotoVisible => _profilePhoto != 'Nobody';

  int? get disappearingSeconds {
    switch (_disappearingTimer) {
      case '24 hours':
        return 86400;
      case '7 days':
        return 604800;
      case '90 days':
        return 7776000;
      case 'Off':
      default:
        return null;
    }
  }

  static String _toBackendPolicy(String label) {
    switch (label.toLowerCase()) {
      case 'everyone':
        return 'everyone';
      case 'my contacts':
      case 'contacts':
        return 'contacts';
      case 'my contacts except...':
      case 'contacts_except':
        return 'contacts_except';
      case 'nobody':
        return 'nobody';
      default:
        return 'everyone';
    }
  }

  static String _fromBackendPolicy(String? policy) {
    switch ((policy ?? '').toLowerCase()) {
      case 'contacts':
        return 'My contacts';
      case 'contacts_except':
        return 'My contacts except...';
      case 'nobody':
        return 'Nobody';
      case 'everyone':
      default:
        return 'Everyone';
    }
  }

  static String _fromSeconds(int? seconds) {
    if (seconds == 86400) return '24 hours';
    if (seconds == 604800) return '7 days';
    if (seconds == 7776000) return '90 days';
    return 'Off';
  }

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastSeen = prefs.getString('privacy_last_seen') ?? 'My contacts';
      _profilePhoto = prefs.getString('privacy_profile_photo') ?? 'My contacts';
      _about = prefs.getString('privacy_about') ?? 'Everyone';
      _groups = prefs.getString('privacy_groups') ?? 'Everyone';
      _disappearingTimer = prefs.getString('privacy_disappearing_timer') ?? 'Off';
      _readReceipts = prefs.getBool('privacy_read_receipts') ?? true;
      _lastSeenExcludedIds = prefs.getStringList('privacy_last_seen_excluded') ?? [];
      _profilePhotoExcludedIds = prefs.getStringList('privacy_profile_photo_excluded') ?? [];
      notifyListeners();
      syncFromBackend();
    } catch (_) {}
  }

  Future<void> syncFromBackend() async {
    try {
      if (ApiClient.instance.authToken == null) return;
      final res = await ApiClient.instance.get(ApiEndpoints.userPrivacy);
      if (res.isSuccess && res.rawJson is Map) {
        final m = res.rawJson as Map;
        final prefs = await SharedPreferences.getInstance();
        if (m['privacyLastSeen'] is String) {
          _lastSeen = _fromBackendPolicy(m['privacyLastSeen'] as String);
          await prefs.setString('privacy_last_seen', _lastSeen);
        }
        if (m['privacyProfilePhoto'] is String) {
          _profilePhoto = _fromBackendPolicy(m['privacyProfilePhoto'] as String);
          await prefs.setString('privacy_profile_photo', _profilePhoto);
        }
        if (m['privacyAbout'] is String) {
          _about = _fromBackendPolicy(m['privacyAbout'] as String);
          await prefs.setString('privacy_about', _about);
        }
        if (m['privacyGroups'] is String) {
          _groups = _fromBackendPolicy(m['privacyGroups'] as String);
          await prefs.setString('privacy_groups', _groups);
        }
        if (m['privacyReadReceipts'] is bool) {
          _readReceipts = m['privacyReadReceipts'] as bool;
          await prefs.setBool('privacy_read_receipts', _readReceipts);
        }
        if (m.containsKey('privacyDisappearingSeconds')) {
          _disappearingTimer = _fromSeconds((m['privacyDisappearingSeconds'] as num?)?.toInt());
          await prefs.setString('privacy_disappearing_timer', _disappearingTimer);
        }
        if (m['privacyLastSeenExcludedIds'] is List) {
          _lastSeenExcludedIds = (m['privacyLastSeenExcludedIds'] as List).map((e) => e.toString()).toList();
          await prefs.setStringList('privacy_last_seen_excluded', _lastSeenExcludedIds);
        }
        if (m['privacyProfilePhotoExcludedIds'] is List) {
          _profilePhotoExcludedIds = (m['privacyProfilePhotoExcludedIds'] as List).map((e) => e.toString()).toList();
          await prefs.setStringList('privacy_profile_photo_excluded', _profilePhotoExcludedIds);
        }
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> _pushToBackend(Map<String, dynamic> body) async {
    try {
      if (ApiClient.instance.authToken == null) return;
      await ApiClient.instance.patch(ApiEndpoints.userPrivacy, body: body);
    } catch (_) {}
  }

  Future<void> setLastSeen(String val, {List<String>? excludedIds}) async {
    _lastSeen = val;
    if (excludedIds != null) _lastSeenExcludedIds = List<String>.from(excludedIds);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('privacy_last_seen', val);
      if (excludedIds != null) {
        await prefs.setStringList('privacy_last_seen_excluded', _lastSeenExcludedIds);
      }
    } catch (_) {}
    await _pushToBackend({
      'privacyLastSeen': _toBackendPolicy(val),
      if (excludedIds != null) 'privacyLastSeenExcludedIds': _lastSeenExcludedIds,
    });
  }

  Future<void> setProfilePhoto(String val, {List<String>? excludedIds}) async {
    _profilePhoto = val;
    if (excludedIds != null) _profilePhotoExcludedIds = List<String>.from(excludedIds);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('privacy_profile_photo', val);
      if (excludedIds != null) {
        await prefs.setStringList('privacy_profile_photo_excluded', _profilePhotoExcludedIds);
      }
    } catch (_) {}
    await _pushToBackend({
      'privacyProfilePhoto': _toBackendPolicy(val),
      if (excludedIds != null) 'privacyProfilePhotoExcludedIds': _profilePhotoExcludedIds,
    });
  }

  Future<void> setAbout(String val) async {
    _about = val;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('privacy_about', val);
    } catch (_) {}
    await _pushToBackend({'privacyAbout': _toBackendPolicy(val)});
  }

  Future<void> setGroups(String val) async {
    _groups = val;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('privacy_groups', val);
    } catch (_) {}
    await _pushToBackend({'privacyGroups': _toBackendPolicy(val)});
  }

  Future<void> setDisappearingTimer(String val) async {
    _disappearingTimer = val;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('privacy_disappearing_timer', val);
    } catch (_) {}
    await _pushToBackend({'privacyDisappearingSeconds': disappearingSeconds ?? 0});
  }

  Future<void> setDefaultDisappearingTimer(String val) => setDisappearingTimer(val);

  Future<void> setReadReceipts(bool val) async {
    _readReceipts = val;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('privacy_read_receipts', val);
    } catch (_) {}
    await _pushToBackend({'privacyReadReceipts': val});
  }
}
