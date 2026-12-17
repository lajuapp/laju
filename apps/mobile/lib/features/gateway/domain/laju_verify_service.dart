import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/core.dart';
import '../presentation/screens/laju_verify_screen.dart';
import '../presentation/widgets/external_auth_approval_sheet.dart';

class LajuVerifyItem {
  final String requestId;
  final String type; // LAJU_VERIFY_OTP | EXTERNAL_AUTH_CHALLENGE
  final String appId;
  final String appName;
  final String? appDomain;
  final String? appLogoUrl;
  final String purpose;
  final String? code;
  final List<String> numberOptions;
  final String? ip;
  final String? location;
  final String? device;
  String status; // QUEUED | DELIVERED | VERIFIED | APPROVED | REJECTED | EXPIRED
  final DateTime expiresAt;
  final DateTime createdAt;

  LajuVerifyItem({
    required this.requestId,
    required this.type,
    required this.appId,
    required this.appName,
    this.appDomain,
    this.appLogoUrl,
    required this.purpose,
    this.code,
    this.numberOptions = const [],
    this.ip,
    this.location,
    this.device,
    required this.status,
    required this.expiresAt,
    required this.createdAt,
  });

  bool get isExpired =>
      DateTime.now().isAfter(expiresAt) &&
      (status == 'QUEUED' || status == 'DELIVERED');

  bool get isActive =>
      !isExpired && (status == 'QUEUED' || status == 'DELIVERED');

  factory LajuVerifyItem.fromMap(Map<String, dynamic> map) {
    final expiresAtStr = map['expiresAt']?.toString();
    final expiresAtMs = map['expiresAtMs'];
    DateTime expiresAt;
    if (expiresAtStr != null && DateTime.tryParse(expiresAtStr) != null) {
      expiresAt = DateTime.parse(expiresAtStr);
    } else if (expiresAtMs is int) {
      expiresAt = DateTime.fromMillisecondsSinceEpoch(expiresAtMs);
    } else {
      expiresAt = DateTime.now().add(const Duration(minutes: 5));
    }

    final createdStr = map['createdAt']?.toString();
    final createdAt = (createdStr != null ? DateTime.tryParse(createdStr) : null) ?? DateTime.now();

    final rawOpts = map['numberOptions'];
    final opts = rawOpts is List ? rawOpts.map((e) => e.toString()).toList() : <String>[];

    return LajuVerifyItem(
      requestId: map['requestId']?.toString() ?? '',
      type: map['type']?.toString() ?? 'LAJU_VERIFY_OTP',
      appId: map['appId']?.toString() ?? '',
      appName: map['appName']?.toString() ?? 'External App',
      appDomain: map['appDomain']?.toString(),
      appLogoUrl: map['appLogoUrl']?.toString(),
      purpose: map['purpose']?.toString() ?? 'LOGIN',
      code: map['code']?.toString(),
      numberOptions: opts,
      ip: map['ip']?.toString(),
      location: map['location']?.toString(),
      device: map['device']?.toString(),
      status: map['status']?.toString() ?? 'QUEUED',
      expiresAt: expiresAt,
      createdAt: createdAt,
    );
  }
}

class ConnectedExternalApp {
  final String appId;
  final String name;
  final String? domain;
  final String? logoUrl;
  final String appStatus;
  final String linkStatus; // ACTIVE | BLOCKED | REVOKED
  final bool isPaired;
  final DateTime lastUsedAt;

  const ConnectedExternalApp({
    required this.appId,
    required this.name,
    this.domain,
    this.logoUrl,
    required this.appStatus,
    required this.linkStatus,
    required this.isPaired,
    required this.lastUsedAt,
  });

  factory ConnectedExternalApp.fromMap(Map<String, dynamic> map) {
    return ConnectedExternalApp(
      appId: map['appId']?.toString() ?? '',
      name: map['name']?.toString() ?? 'External App',
      domain: map['domain']?.toString(),
      logoUrl: map['logoUrl']?.toString(),
      appStatus: map['appStatus']?.toString() ?? 'ACTIVE',
      linkStatus: map['linkStatus']?.toString() ?? 'ACTIVE',
      isPaired: map['isPaired'] == true,
      lastUsedAt: DateTime.tryParse(map['lastUsedAt']?.toString() ?? '') ?? DateTime.now(),
    );
  }
}

class LajuVerifyService extends ChangeNotifier {
  LajuVerifyService._();
  static final LajuVerifyService instance = LajuVerifyService._();

  bool _initialized = false;
  StreamSubscription<Map<String, dynamic>>? _wsSub;
  final List<LajuVerifyItem> _items = [];
  final Set<String> _shownChallengeIds = {};

  List<LajuVerifyItem> get items => List.unmodifiable(_items);
  int get activeCount => _items.where((i) => i.isActive).length;

  void init() {
    if (_initialized) return;
    _initialized = true;
    _wsSub = ChatWebSocketService.instance.eventStream.listen(_handleWsEvent);
  }

  void disposeService() {
    _wsSub?.cancel();
    _wsSub = null;
    _initialized = false;
  }

  /// Clears in-memory OTP & challenge items on logout/account switch to prevent cross-account leakage.
  void clear() {
    _items.clear();
    _shownChallengeIds.clear();
    notifyListeners();
  }

  void _handleWsEvent(Map<String, dynamic> map) {
    final type = (map['type'] ?? map['event'] ?? '').toString();
    if (type == 'LAJU_VERIFY_OTP') {
      final item = LajuVerifyItem.fromMap(map);
      if (item.requestId.isEmpty) return;
      _upsertItem(item);
      ackDelivery(item.requestId);
      _showInAppOtpBanner(item);
    } else if (type == 'LAJU_VERIFY_OTP_USED') {
      final reqId = map['requestId']?.toString();
      if (reqId != null) {
        _markItemStatus(reqId, map['status']?.toString() ?? 'VERIFIED');
      }
    } else if (type == 'EXTERNAL_AUTH_CHALLENGE') {
      final item = LajuVerifyItem.fromMap(map);
      if (item.requestId.isEmpty) return;
      _upsertItem(item);
      ackDelivery(item.requestId);
      _presentChallengeSheetIfNeeded(item);
    }
  }

  void _upsertItem(LajuVerifyItem item) {
    final idx = _items.indexWhere((x) => x.requestId == item.requestId);
    if (idx >= 0) {
      _items[idx] = item;
    } else {
      _items.insert(0, item);
      if (_items.length > 30) {
        _items.removeRange(30, _items.length);
      }
    }
    notifyListeners();
  }

  void _markItemStatus(String requestId, String status) {
    final idx = _items.indexWhere((x) => x.requestId == requestId);
    if (idx >= 0) {
      _items[idx].status = status;
      notifyListeners();
    }
  }

  void _showInAppOtpBanner(LajuVerifyItem item) {
    final ctx = AppNavigation.currentContext;
    if (ctx == null || !ctx.mounted) return;
    AppNotificationService.instance.showNotification(
      title: 'LAJU Verify • ${item.appName}',
      message: '${ctx.tr('lajuVerifyNotifPrefix')} ${item.purpose}',
      icon: Icons.verified_user_rounded,
      iconColor: AppColors.primary,
      duration: const Duration(seconds: 6),
      onTap: () {
        AppNavigation.navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const LajuVerifyScreen()),
        );
      },
    );
  }

  void _presentChallengeSheetIfNeeded(LajuVerifyItem item) {
    if (!item.isActive || _shownChallengeIds.contains(item.requestId)) return;
    final ctx = AppNavigation.currentContext;
    if (ctx == null || !ctx.mounted || ExternalAuthApprovalSheet.isOpen) return;
    _shownChallengeIds.add(item.requestId);
    ExternalAuthApprovalSheet.show(ctx, item: item);
  }

  Future<void> fetchInbox() async {
    if (ApiClient.instance.authToken == null) return;
    try {
      final res = await ApiClient.instance.get(ApiEndpoints.gatewayVerifyInbox);
      if (res.isSuccess && res.rawJson is List) {
        final fetched = <LajuVerifyItem>[];
        for (final entry in res.rawJson) {
          if (entry is Map) {
            fetched.add(LajuVerifyItem.fromMap(Map<String, dynamic>.from(entry)));
          }
        }
        for (final item in fetched) {
          _upsertItem(item);
          if (item.status == 'QUEUED' && item.isActive) {
            ackDelivery(item.requestId);
          }
          if (item.type == 'EXTERNAL_AUTH_CHALLENGE' && item.isActive) {
            _presentChallengeSheetIfNeeded(item);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> ackDelivery(String requestId) async {
    try {
      await ApiClient.instance.post(ApiEndpoints.gatewayOtpAck(requestId));
      final idx = _items.indexWhere((x) => x.requestId == requestId);
      if (idx >= 0 && _items[idx].status == 'QUEUED') {
        _items[idx].status = 'DELIVERED';
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> previewConnectSession(String sessionToken) async {
    final res = await ApiClient.instance.get(ApiEndpoints.gatewayConnectPreview(sessionToken));
    if (res.isSuccess && res.rawJson is Map) {
      return Map<String, dynamic>.from(res.rawJson);
    }
    return null;
  }

  Future<bool> confirmConnectSession(String sessionToken) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.gatewayConnectConfirm,
      body: {'sessionToken': sessionToken},
    );
    return res.isSuccess;
  }

  Future<({bool success, String? error})> respondToChallenge({
    required String requestId,
    required String action,
    String? selectedNumber,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.gatewayChallengeRespond(requestId),
      body: {
        'action': action,
        'selectedNumber': ?selectedNumber,
      },
    );
    if (res.isSuccess) {
      _markItemStatus(requestId, action == 'APPROVE' ? 'APPROVED' : 'REJECTED');
      return (success: true, error: null);
    }
    return (success: false, error: res.errorMessage);
  }

  Future<List<ConnectedExternalApp>> fetchConnectedApps() async {
    final res = await ApiClient.instance.get(ApiEndpoints.gatewayConnectedApps);
    if (res.isSuccess && res.rawJson is List) {
      return (res.rawJson as List)
          .whereType<Map>()
          .map((e) => ConnectedExternalApp.fromMap(Map<String, dynamic>.from(e)))
          .toList();
    }
    return [];
  }

  Future<bool> blockApp(String appId) async {
    final res = await ApiClient.instance.post(ApiEndpoints.gatewayBlockApp(appId));
    return res.isSuccess;
  }

  Future<bool> unblockApp(String appId) async {
    final res = await ApiClient.instance.post(ApiEndpoints.gatewayUnblockApp(appId));
    return res.isSuccess;
  }

  Future<bool> revokeApp(String appId) async {
    final res = await ApiClient.instance.delete(ApiEndpoints.gatewayRevokeApp(appId));
    return res.isSuccess;
  }
}
