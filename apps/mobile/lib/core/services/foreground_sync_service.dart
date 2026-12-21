import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import '../network/api_client.dart';
import '../network/chat_websocket_service.dart';
import '../widgets/app_notification_service.dart';
import '../../features/auth/domain/auth_controller.dart';
import '../../features/auth/presentation/widgets/transfer_approval_bottom_sheet.dart';
import '../../features/calls/domain/call_session_controller.dart';
import '../../features/conversations/domain/conversation_service.dart';
import '../../features/gateway/domain/laju_verify_service.dart';

/// Global background/foreground synchronization service that monitors
/// incoming messages, incoming calls, and device transfer authorizations.
class ForegroundSyncService with WidgetsBindingObserver {
  ForegroundSyncService._();
  static final ForegroundSyncService instance = ForegroundSyncService._();

  Timer? _poller;
  Timer? _reconnectSyncTimer;
  Timer? _backgroundWsPauseTimer;
  bool _isPolling = false;
  bool _isInitialized = false;
  bool _isInBackground = false;
  final math.Random _random = math.Random();

  bool get isInBackground => _isInBackground;

  void init() {
    if (_isInitialized) return;
    _isInitialized = true;
    WidgetsBinding.instance.addObserver(this);
    LajuVerifyService.instance.init();
    ChatWebSocketService.instance.isConnectedNotifier.addListener(_onWsConnectionChanged);
    start();
  }

  void _onWsConnectionChanged() {
    if (_isInBackground) return;
    final wsConnected = ChatWebSocketService.instance.isConnected;
    _schedulePoller();
    if (wsConnected) {
      // Jittered one-shot catch-up sync (300–1800ms) so thousands of reconnecting clients
      // do not hit GET /conversations simultaneously (anti-thundering-herd).
      _reconnectSyncTimer?.cancel();
      final jitterMs = 300 + _random.nextInt(1501);
      _reconnectSyncTimer = Timer(Duration(milliseconds: jitterMs), () {
        if (!_isInBackground) {
          tick();
        }
      });
    }
  }

  void _schedulePoller() {
    _poller?.cancel();
    _poller = null;
    // In background, zero Dart HTTP polling is needed: native Android LajuPushService SSE
    // receives all messages, incoming calls, OTPs, and transfer alerts in real time.
    if (_isInBackground) return;

    final wsConnected = ChatWebSocketService.instance.isConnected;
    // WebSocket-first in foreground:
    // - When WS is connected, run a light 60s drift/transfer safety check.
    // - When WS is disconnected, fallback poll every 15s.
    final interval = wsConnected ? const Duration(seconds: 60) : const Duration(seconds: 15);
    _poller = Timer.periodic(interval, (_) {
      if (!_isInBackground) {
        tick();
      }
    });
  }

  void start() {
    _backgroundWsPauseTimer?.cancel();
    _backgroundWsPauseTimer = null;
    _isInBackground = false;
    _schedulePoller();
    // Fire an immediate catch-up tick on startup / resume
    tick();
  }

  void stop() {
    _poller?.cancel();
    _poller = null;
    _reconnectSyncTimer?.cancel();
    _reconnectSyncTimer = null;
    _backgroundWsPauseTimer?.cancel();
    _backgroundWsPauseTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _backgroundWsPauseTimer?.cancel();
      _backgroundWsPauseTimer = null;
      _isInBackground = false;
      ChatWebSocketService.instance.resumeFromBackground();
      start();
      CallSessionController.instance.checkLaunchPayload();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _isInBackground = true;
      _schedulePoller();
      // Grace period (5s) before parking Flutter /ws/chat so brief app switches
      // (photo picker, permission dialog, copying OTP) never churn the socket.
      // Never park WS if a voice/video call is currently ringing or active!
      _backgroundWsPauseTimer?.cancel();
      _backgroundWsPauseTimer = Timer(const Duration(seconds: 5), () {
        if (!_isInBackground) return;
        final callCtrl = CallSessionController.instance;
        final hasLiveCall = callCtrl.isActive || callCtrl.status != CallStatus.idle;
        if (!hasLiveCall) {
          ChatWebSocketService.instance.pauseForBackground();
        }
      });
    }
  }

  Future<void> tick() async {
    if (_isPolling || ApiClient.instance.authToken == null) return;
    _isPolling = true;
    try {
      final wsConnected = ChatWebSocketService.instance.isConnected;
      final futures = <Future<dynamic>>[
        _checkDeviceTransferStatus(),
        LajuVerifyService.instance.fetchInbox(),
      ];
      // When WS is connected, incoming calls & new messages arrive over /ws/chat in real time.
      // Only fetch conversations / poll calls on fallback ticks or when WS is offline.
      if (!wsConnected) {
        futures.add(CallSessionController.instance.checkForIncomingCalls());
        futures.add(ConversationService.instance.fetchConversations());
      } else if (!_isInBackground) {
        // Light 30s reconciliation while foregrounded
        futures.add(ConversationService.instance.fetchConversations());
      }
      await Future.wait(futures);
    } catch (_) {
    } finally {
      _isPolling = false;
    }
  }

  Future<void> _checkDeviceTransferStatus() async {
    try {
      final res = await AuthController.instance.checkPendingTransferAsync();
      if (res == null) return;

      final isRevoked = res['isRevoked'] == true;
      if (isRevoked) {
        AuthController.instance.handleDeviceReplaced();
        return;
      }

      final pending = res['request'] ?? res['pendingTransfer'];
      if (pending is Map<String, dynamic>) {
        final reqId = pending['id']?.toString();
        final targetDeviceName =
            pending['targetDeviceName']?.toString() ?? 'Perangkat Baru';
        final targetPlatform =
            pending['targetPlatform']?.toString() ?? 'unknown';
        final expiresAtStr = pending['expiresAt']?.toString();
        final expiresAt =
            expiresAtStr != null ? DateTime.tryParse(expiresAtStr) : null;

        final ctx = AppNavigation.currentContext;
        if (ctx != null && ctx.mounted && reqId != null && !TransferApprovalBottomSheet.isOpen) {
          TransferApprovalBottomSheet.show(
            ctx,
            requestId: reqId,
            targetDeviceName: targetDeviceName,
            targetPlatform: targetPlatform,
            expiresAt: expiresAt,
          );
        }
      }
    } catch (_) {}
  }
}
