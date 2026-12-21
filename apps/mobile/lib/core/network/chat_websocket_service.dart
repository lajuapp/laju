import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../config/env_config.dart';
import 'api_client.dart';

/// Real-time WebSocket connection for Chat messaging, receipts, typing, and recalls.
class ChatWebSocketService {
  ChatWebSocketService._() {
    ApiClient.instance.onAuthChanged = (token) {
      connect();
    };
    ApiClient.instance.onAuthCleared = () {
      disconnect();
    };
  }
  static final ChatWebSocketService instance = ChatWebSocketService._();

  WebSocket? _ws;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  bool _isConnecting = false;
  bool _shouldReconnect = true;
  bool _isPausedForBackground = false;
  int _reconnectAttempts = 0;
  int _connectGeneration = 0;
  final math.Random _random = math.Random();

  final ValueNotifier<bool> isConnectedNotifier = ValueNotifier<bool>(false);
  bool get isConnected => isConnectedNotifier.value;

  final StreamController<Map<String, dynamic>> _eventStreamController =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get eventStream => _eventStreamController.stream;

  /// Callbacks
  Function(Map<String, dynamic> message)? onNewMessage;
  Function(String conversationId, String messageId)? onMessageDeleted;
  Function(String conversationId, String messageId, String ciphertext)? onMessageEdited;
  Function(String conversationId, String messageId)? onMessageRead;
  Function(String conversationId, String userId, String? username, bool isTyping)? onTyping;
  Function(String conversationId)? onConversationPurged;
  Function(String conversationId)? onGroupDeleted;
  Function(String conversationId, String messageId, String userId, String emoji, String action)? onMessageReaction;
  Function(Map<String, dynamic> payload)? onCallIncoming;
  Function(Map<String, dynamic> payload)? onCallEnded;
  Function(Map<String, dynamic> payload)? onStatusUpdate;
  Function(String conversationId, String scheduledId)? onScheduledMessageSent;
  Function(Map<String, dynamic> payload)? onLiveLocationUpdated;
  Function(Map<String, dynamic> payload)? onLiveLocationStopped;

  /// Connect to /ws/chat
  Future<void> connect({bool force = false}) async {
    if (_isPausedForBackground && !force) {
      return;
    }
    if (!force && (_isConnecting || (_ws != null && _ws!.readyState == WebSocket.open))) {
      return;
    }

    _reconnectTimer?.cancel();

    if (force && _ws != null) {
      final oldWs = _ws;
      _ws = null;
      _pingTimer?.cancel();
      try {
        oldWs?.close();
      } catch (_) {}
    }

    final token = ApiClient.instance.authToken;
    if (token == null || token.isEmpty) {
      debugPrint('[ChatWS] No auth token available, skipping WS connect');
      return;
    }

    final int gen = ++_connectGeneration;
    _isConnecting = true;
    _shouldReconnect = true;

    try {
      final wsBase = EnvConfig.instance.websocketUrl;
      final uri = Uri.parse('$wsBase/ws/chat');

      debugPrint('[ChatWS] Connecting to $uri (Bearer header auth)');
      final socket = await WebSocket.connect(
        uri.toString(),
        headers: {'Authorization': 'Bearer $token'},
        customClient: ApiClient.instance.createHttpClient(timeout: const Duration(seconds: 8)),
      ).timeout(const Duration(seconds: 8));

      // Guard against disconnect() or a newer connect(force: true) firing while awaiting connect
      if (gen != _connectGeneration || !_shouldReconnect) {
        try {
          socket.close();
        } catch (_) {}
        return;
      }

      _ws = socket;
      _isConnecting = false;
      _reconnectAttempts = 0;
      isConnectedNotifier.value = true;
      debugPrint('[ChatWS] Connected successfully to /ws/chat');

      _startPing();

      socket.listen(
        _handleMessage,
        onError: (err) {
          debugPrint('[ChatWS] Error: $err');
          _handleDisconnect(socket);
        },
        onDone: () {
          debugPrint('[ChatWS] Disconnected (done)');
          _handleDisconnect(socket);
        },
        cancelOnError: false,
      );
    } catch (e) {
      if (gen != _connectGeneration) return;
      _isConnecting = false;
      isConnectedNotifier.value = false;
      debugPrint('[ChatWS] Connection error: $e');
      if (_shouldReconnect) {
        _scheduleReconnect();
      }
    }
  }

  void _handleMessage(dynamic data) {
    try {
      final text = data is String ? data : utf8.decode(data as List<int>);
      final json = jsonDecode(text);
      if (json is! Map) return;
      final map = Map<String, dynamic>.from(json);

      final type = map['type'] as String? ?? map['event'] as String? ?? '';

      // Ignore PONG
      if (type == 'PONG') return;

      _eventStreamController.add(map);

      switch (type) {
        case 'NEW_MESSAGE':
        case 'MESSAGE_SYNC':
          final msgMap = (map['message'] is Map)
              ? Map<String, dynamic>.from(map['message'] as Map)
              : map;
          onNewMessage?.call(msgMap);
          break;

        case 'MESSAGE_READ':
          final convId = map['conversationId'] as String? ?? '';
          final msgId = map['messageId'] as String? ?? '';
          if (msgId.isNotEmpty) {
            onMessageRead?.call(convId, msgId);
          }
          break;

        case 'MESSAGE_DELETED':
          final convId = map['conversationId'] as String? ?? '';
          final msgId = map['messageId'] as String? ?? '';
          if (convId.isNotEmpty && msgId.isNotEmpty) {
            onMessageDeleted?.call(convId, msgId);
          }
          break;

        case 'TYPING':
          final convId = map['conversationId'] as String? ?? '';
          final uId = map['userId'] as String? ?? '';
          final uName = map['username'] as String?;
          final isTyping = map['isTyping'] == true;
          if (convId.isNotEmpty) {
            onTyping?.call(convId, uId, uName, isTyping);
          }
          break;

        case 'CONVERSATION_PURGED':
          final convId = map['conversationId'] as String? ?? '';
          if (convId.isNotEmpty) {
            onConversationPurged?.call(convId);
          }
          break;

        case 'GROUP_DELETED':
          final deletedConvId = map['conversationId'] as String? ?? '';
          if (deletedConvId.isNotEmpty) {
            onGroupDeleted?.call(deletedConvId);
          }
          break;


        case 'MESSAGE_REACTION':
          final convId = map['conversationId'] as String? ?? '';
          final msgId = map['messageId'] as String? ?? '';
          final uId = map['userId'] as String? ?? '';
          final emoji = map['emoji'] as String? ?? '';
          final action = map['action'] as String? ?? 'ADD';
          if (convId.isNotEmpty && msgId.isNotEmpty && emoji.isNotEmpty) {
            onMessageReaction?.call(convId, msgId, uId, emoji, action);
          }
          break;

        case 'CALL_INCOMING':
          onCallIncoming?.call(map);
          break;

        case 'CALL_ENDED':
        case 'CALL_REJECTED':
          onCallEnded?.call(map);
          break;

        case 'STATUS_UPDATE':
          onStatusUpdate?.call(map);
          break;

        case 'SCHEDULED_MESSAGE_SENT':
          final convId = map['conversationId'] as String? ?? '';
          final schedId = map['scheduledMessageId'] as String? ?? '';
          if (convId.isNotEmpty) {
            onScheduledMessageSent?.call(convId, schedId);
          }
          break;

        case 'MESSAGE_EDITED':
          final convId = map['conversationId'] as String? ?? '';
          final msgId = map['messageId'] as String? ?? '';
          final ciphertext = map['ciphertext'] as String? ?? '';
          if (convId.isNotEmpty && msgId.isNotEmpty) {
            onMessageEdited?.call(convId, msgId, ciphertext);
          }
          break;

        case 'LIVE_LOCATION_UPDATED':
          onLiveLocationUpdated?.call(map);
          break;

        case 'LIVE_LOCATION_STOPPED':
          onLiveLocationStopped?.call(map);
          break;
      }
    } catch (e) {
      debugPrint('[ChatWS] Error parsing message: $e');
    }
  }

  void _handleDisconnect([WebSocket? source]) {
    if (source != null && !identical(_ws, source)) {
      // Stale socket closing after a newer socket already replaced _ws; ignore.
      return;
    }
    _pingTimer?.cancel();
    _ws = null;
    isConnectedNotifier.value = false;
    if (_shouldReconnect) {
      _scheduleReconnect();
    }
  }

  /// Computes exponential backoff with random jitter to prevent thundering herd
  /// reconnect storms when the server restarts after high load / OOM:
  /// attempt 0: 2–4s, attempt 1: 4–8s, attempt 2: 8–16s, attempt 3+: 15–30s.
  Duration computeReconnectDelay(int attempt) {
    const int baseMs = 2000;
    const int maxMs = 30000;
    final int exp = math.min(attempt, 4);
    final int windowStart = math.min(baseMs * (1 << exp), maxMs ~/ 2);
    final int windowEnd = math.min(windowStart * 2, maxMs);
    final int span = math.max(1, windowEnd - windowStart);
    final int delayMs = windowStart + _random.nextInt(span + 1);
    return Duration(milliseconds: delayMs);
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final delay = computeReconnectDelay(_reconnectAttempts);
    _reconnectAttempts++;
    debugPrint('[ChatWS] Scheduling reconnect attempt #$_reconnectAttempts in ${delay.inMilliseconds}ms');
    _reconnectTimer = Timer(delay, () {
      if (_shouldReconnect && ApiClient.instance.authToken != null) {
        connect();
      }
    });
  }

  void _startPing() {
    _pingTimer?.cancel();
    // 25s foreground keepalive (under server 30s watchdog & 120s presence TTL) — halves radio wake-ups
    _pingTimer = Timer.periodic(const Duration(seconds: 25), (t) {
      if (_ws != null && _ws!.readyState == WebSocket.open) {
        try {
          _ws!.add(jsonEncode({'type': 'ping', 'timestamp': DateTime.now().millisecondsSinceEpoch}));
        } catch (_) {}
      } else {
        t.cancel();
      }
    });
  }

  /// Pauses the Flutter WebSocket while the app is idle in background so the device does not
  /// keep two redundant sockets open alongside native LajuPushService SSE (/devices/push-stream).
  void pauseForBackground() {
    if (_isPausedForBackground) return;
    _isPausedForBackground = true;
    ++_connectGeneration;
    _isConnecting = false;
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    final oldWs = _ws;
    _ws = null;
    if (oldWs != null) {
      try {
        oldWs.close(1000, 'App backgrounded');
      } catch (_) {}
    }
    isConnectedNotifier.value = false;
    debugPrint('[ChatWS] Paused for background (native LajuPushService SSE active)');
  }

  /// Resumes the Flutter WebSocket immediately when the user returns to the app.
  void resumeFromBackground() {
    if (!_isPausedForBackground && _ws != null && _ws!.readyState == WebSocket.open) {
      return;
    }
    _isPausedForBackground = false;
    _reconnectAttempts = 0;
    connect();
  }

  /// Inform backend of typing state via WebSocket
  void sendTyping(String conversationId, bool isTyping) {
    if (_ws != null && _ws!.readyState == WebSocket.open) {
      try {
        _ws!.add(jsonEncode({
          'type': 'typing',
          'conversationId': conversationId,
          'isTyping': isTyping,
        }));
      } catch (_) {}
    }
  }

  /// Recall message via WebSocket
  void sendRecall(String messageId) {
    if (_ws != null && _ws!.readyState == WebSocket.open) {
      try {
        _ws!.add(jsonEncode({
          'type': 'recall_message',
          'messageId': messageId,
        }));
      } catch (_) {}
    }
  }

  /// Disconnect explicitly (e.g. on user logout)
  void disconnect() {
    ++_connectGeneration;
    _isConnecting = false;
    _shouldReconnect = false;
    _isPausedForBackground = false;
    _reconnectAttempts = 0;
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    final oldWs = _ws;
    _ws = null;
    try {
      oldWs?.close();
    } catch (_) {}
    isConnectedNotifier.value = false;
  }
}
