import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/core.dart';
import '../domain/models/conversation_model.dart';
import 'group_controller.dart';
import '../../messaging/domain/models/message_model.dart';
import '../../messaging/domain/models/scheduled_message_model.dart';
import '../../messaging/presentation/screens/chat_screen.dart';
import '../../settings/domain/privacy_controller.dart';
import '../../settings/domain/data_storage_controller.dart';
import '../../settings/domain/account_controller.dart';

class UserDirectoryItem {
  final String id;
  final String username;
  final String? email;
  final String? phoneNumber;
  final String? status;
  final String? avatarUrl;

  const UserDirectoryItem({
    required this.id,
    required this.username,
    this.email,
    this.phoneNumber,
    this.status,
    this.avatarUrl,
  });

  factory UserDirectoryItem.fromJson(Map<String, dynamic> json) {
    return UserDirectoryItem(
      id: json['id'] ?? '',
      username: json['username'] ?? '',
      email: json['email'],
      phoneNumber: json['phoneNumber'],
      status: json['status'],
      avatarUrl: json['avatarUrl'] ?? json['avatar'],
    );
  }
}

class ConversationService {
  ConversationService._() {
    initWebSocket();
  }
  static final ConversationService instance = ConversationService._();

  static const int _maxSeenMessageIds = 2000;
  final Set<String> _seenMessageIds = {};
  final Set<String> _notifiedMessageIds = {};
  final Set<String> _markedReadMessageIds = {};
  final Map<String, int> _lastSequenceByConv = {};
  Future<List<ConversationModel>>? _inFlightFetchConversations;

  void _recordSeenMessageId(String messageId) {
    if (messageId.isEmpty) return;
    if (_seenMessageIds.contains(messageId)) return;
    if (_seenMessageIds.length >= _maxSeenMessageIds) {
      _seenMessageIds.remove(_seenMessageIds.first);
    }
    _seenMessageIds.add(messageId);
  }

  bool _claimMessageNotification(String messageId) {
    if (messageId.isEmpty) return true;
    if (_notifiedMessageIds.contains(messageId)) return false;
    if (_notifiedMessageIds.length >= 500) {
      _notifiedMessageIds.remove(_notifiedMessageIds.first);
    }
    _notifiedMessageIds.add(messageId);
    return true;
  }

  void _notifyIncomingForegroundMessage({
    required String messageId,
    required String conversationId,
    required String title,
    required String preview,
    required bool isGroup,
    String? avatarUrl,
  }) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return;
    }
    if (isConversationOpen(conversationId)) return;
    if (!_claimMessageNotification(messageId)) return;

    AppNotificationService.instance.showIncomingMessage(
      conversationId: conversationId,
      senderName: title,
      message: preview,
      isGroup: isGroup,
      avatarUrl: avatarUrl,
      onOpenChat: () {
        AppNavigation.navigatorKey.currentState?.push(
          MaterialPageRoute(
            builder: (_) => ChatScreen(
              conversationId: conversationId,
              title: title,
              isGroup: isGroup,
              avatarUrl: avatarUrl,
            ),
          ),
        );
      },
      onQuickReply: (replyText) {
        sendMessage(
          conversationId: conversationId,
          text: replyText,
        );
      },
    );
  }

  int? getLastSequence(String conversationId) {
    final realId = resolveConversationId(conversationId);
    final a = _lastSequenceByConv[conversationId];
    final b = _lastSequenceByConv[realId];
    if (a == null) return b;
    if (b == null) return a;
    return a > b ? a : b;
  }

  void _recordSequence(String conversationId, dynamic rawSeq) {
    if (rawSeq is num) {
      final seq = rawSeq.toInt();
      if (seq > 0) {
        final cur = _lastSequenceByConv[conversationId] ?? 0;
        if (seq > cur) {
          _lastSequenceByConv[conversationId] = seq;
        }
        final realId = resolveConversationId(conversationId);
        if (realId != conversationId) {
          final realCur = _lastSequenceByConv[realId] ?? 0;
          if (seq > realCur) {
            _lastSequenceByConv[realId] = seq;
          }
        }
      }
    }
  }

  /// Realtime stream of newly arrived messages
  final StreamController<MessageModel> _realtimeMessageStreamController =
      StreamController<MessageModel>.broadcast();
  Stream<MessageModel> get realtimeMessageStream => _realtimeMessageStreamController.stream;

  /// Realtime stream of read receipts ({conversationId, messageId})
  final StreamController<Map<String, String>> _realtimeMessageReadController =
      StreamController<Map<String, String>>.broadcast();
  Stream<Map<String, String>> get realtimeMessageReadStream =>
      _realtimeMessageReadController.stream;

  /// Realtime stream of recalled/deleted message IDs
  final StreamController<Map<String, String>> _realtimeMessageDeletedController =
      StreamController<Map<String, String>>.broadcast();
  Stream<Map<String, String>> get realtimeMessageDeletedStream =>
      _realtimeMessageDeletedController.stream;

  /// Realtime stream of purged/cleared conversation IDs
  final StreamController<String> _realtimePurgedController =
      StreamController<String>.broadcast();
  Stream<String> get realtimePurgedStream => _realtimePurgedController.stream;

  /// Realtime stream of deleted group conversation IDs
  final StreamController<String> _realtimeGroupDeletedController =
      StreamController<String>.broadcast();
  Stream<String> get realtimeGroupDeletedStream => _realtimeGroupDeletedController.stream;


  bool _isWsInitialized = false;

  void initWebSocket() {
    if (_isWsInitialized) return;
    _isWsInitialized = true;

    final ws = ChatWebSocketService.instance;
    ws.connect();

    ws.onNewMessage = (msgData) {
      final convId = (msgData['conversationId'] ?? '') as String;
      if (convId.isEmpty) return;
      _decryptRawMessageMap(msgData, convId).then((decryptedMap) {
        final parsed = parseMessageFromJson(decryptedMap, convId);
        _handleRealtimeNewMessage(convId, parsed);
      }).catchError((_) {
        final parsed = parseMessageFromJson(msgData, convId);
        _handleRealtimeNewMessage(convId, parsed);
      });
    };

    ws.onMessageDeleted = (convId, msgId) {
      _handleRealtimeMessageDeleted(convId, msgId);
    };

    ws.onMessageEdited = (convId, msgId, ciphertext) {
      _handleRealtimeMessageEdited(convId, msgId, ciphertext);
    };

    ws.onMessageRead = (convId, msgId) {
      _handleRealtimeMessageRead(convId, msgId);
    };

    ws.onLiveLocationUpdated = (payload) {
      LocationService.instance.applyRemoteLiveLocationUpdate(payload);
    };

    ws.onLiveLocationStopped = (payload) {
      LocationService.instance.applyRemoteLiveLocationStopped(payload);
    };

    ws.onTyping = (convId, userId, username, isTyping) {
      if (userId != ApiClient.instance.userId) {
        setTypingDetails(convId, isTyping, username != null ? [username] : null);
      }
    };

    ws.onConversationPurged = (convId) {
      clearChatForMe(convId);
      _realtimePurgedController.add(convId);
    };

    ws.onGroupDeleted = (convId) {
      _inMemoryMessages.remove(convId);
      LocalDatabase.instance.deleteConversation(convId);
      _realtimeGroupDeletedController.add(convId);
      fetchConversations();
    };



    ws.onMessageReaction = (convId, msgId, userId, emoji, action) {
      _handleRealtimeMessageReaction(convId, msgId, userId, emoji, action);
    };
  }

  /// Sort conversations so pinned chats stay at top, followed by newest messages descending.
  void _sortConversations(List<ConversationModel> list) {
    list.sort((a, b) {
      final aPin = a.isPinned == true;
      final bPin = b.isPinned == true;
      if (aPin && !bPin) return -1;
      if (!aPin && bPin) return 1;
      return b.lastMessageTime.compareTo(a.lastMessageTime);
    });
  }

  void _handleRealtimeNewMessage(String conversationId, MessageModel msg) {
    _recordSeenMessageId(msg.id);

    final current = _inMemoryMessages[conversationId] ?? [];
    final existingIdx = current.indexWhere((m) =>
        m.id == msg.id ||
        (m.clientMessageId != null &&
            msg.clientMessageId != null &&
            m.clientMessageId == msg.clientMessageId));
    final isNewMessage = existingIdx == -1;
    if (!isNewMessage) {
      current[existingIdx] = msg;
    } else {
      current.add(msg);
    }
    _inMemoryMessages[conversationId] = current;

    LocalDatabase.instance.upsertMessages(conversationId, [msg]).catchError((_) {});
    _realtimeMessageStreamController.add(msg);

    final list = inMemoryConversations ?? (conversationsNotifier.value.isNotEmpty ? List<ConversationModel>.from(conversationsNotifier.value) : null);
    if (list != null) {
      final realId = resolveConversationId(conversationId);
      final idx = list.indexWhere((c) => c.id == conversationId || c.id == realId);
      if (idx != -1) {
        final conv = list[idx];
        final isCurOpen = isConversationOpen(conv.id) || isConversationOpen(conversationId);
        int newUnread;
        if (isCurOpen || msg.isOutgoing) {
          newUnread = 0;
        } else if (isNewMessage) {
          newUnread = conv.unreadCount + 1;
        } else {
          newUnread = conv.unreadCount;
        }
        final updated = conv.copyWith(
          lastMessage: msg.displaySnippet,
          lastMessageTime: msg.timestamp,
          unreadCount: newUnread,
          isOutgoingLatest: msg.isOutgoing,
        );
        list[idx] = updated;
        _sortConversations(list);
        inMemoryConversations = list;
        conversationsNotifier.value = List.unmodifiable(list);
        LocalDatabase.instance.upsertConversations([updated]).catchError((_) {});

        // Realtime foreground notification (deduplicated with fetchConversations via _notifiedMessageIds)
        if (_isInitialSyncComplete &&
            isNewMessage &&
            !msg.isOutgoing &&
            !isCurOpen &&
            !conv.isMuted &&
            !msg.isDeleted &&
            msg.contentType != MessageContentType.callLog &&
            msg.contentType != MessageContentType.systemNotice &&
            !msg.content.contains('"call_log"') &&
            !msg.content.contains('"wallpaper_change"')) {
          _notifyIncomingForegroundMessage(
            messageId: msg.id,
            conversationId: conv.id,
            title: conv.title,
            preview: msg.displaySnippet,
            isGroup: conv.isGroup,
            avatarUrl: conv.avatarUrl,
          );
        }
      } else {
        fetchConversations();
      }
    } else {
      fetchConversations();
    }
  }

  void _updateConversationSnippet(String conversationId, MessageModel msg) {
    final list = inMemoryConversations ?? (conversationsNotifier.value.isNotEmpty ? List<ConversationModel>.from(conversationsNotifier.value) : null);
    if (list != null) {
      final realId = resolveConversationId(conversationId);
      final idx = list.indexWhere((c) => c.id == conversationId || c.id == realId);
      if (idx != -1) {
        final conv = list[idx];
        final updated = conv.copyWith(
          lastMessage: msg.displaySnippet,
          lastMessageTime: msg.timestamp,
          isOutgoingLatest: true,
          unreadCount: 0,
        );
        list[idx] = updated;
        _sortConversations(list);
        inMemoryConversations = list;
        conversationsNotifier.value = List.unmodifiable(list);
        LocalDatabase.instance.upsertConversations([updated]).catchError((_) {});
      } else {
        fetchConversations();
      }
    } else {
      fetchConversations();
    }
  }

  void _handleRealtimeMessageDeleted(String conversationId, String messageId) {
    final current = _inMemoryMessages[conversationId];
    if (current != null) {
      final idx = current.indexWhere((m) => m.id == messageId);
      if (idx != -1) {
        final old = current[idx];
        final updated = old.copyWith(
          isDeleted: true,
          content: '__DELETED_FOR_EVERYONE__',
          attachmentPath: null,
          attachmentName: null,
          attachmentSize: null,
        );
        current[idx] = updated;
        _inMemoryMessages[conversationId] = current;
        LocalDatabase.instance.upsertMessages(conversationId, [updated]).catchError((_) {});
      }
    }
    _realtimeMessageDeletedController.add({'conversationId': conversationId, 'messageId': messageId});
  }

  void _handleRealtimeMessageRead(String conversationId, String messageId) {
    void updateList(String cid) {
      final current = _inMemoryMessages[cid];
      if (current != null) {
        final idx = current.indexWhere((m) => m.id == messageId);
        if (idx != -1 && current[idx].status != MessageDeliveryStatus.read) {
          final updated = current[idx].copyWith(status: MessageDeliveryStatus.read);
          current[idx] = updated;
          _inMemoryMessages[cid] = current;
          LocalDatabase.instance.upsertMessages(cid, [updated]).catchError((_) {});
        }
      }
    }

    if (conversationId.isNotEmpty) {
      updateList(conversationId);
    } else {
      for (final cid in _inMemoryMessages.keys.toList()) {
        updateList(cid);
      }
    }
    _realtimeMessageReadController.add({
      'conversationId': conversationId,
      'messageId': messageId,
    });
  }

  Future<void> _handleRealtimeMessageEdited(
    String conversationId,
    String messageId,
    String rawCiphertext,
  ) async {
    String decryptedText = rawCiphertext;
    try {
      final decryptedMap = await _decryptRawMessageMap(
        {'id': messageId, 'ciphertext': rawCiphertext, 'nonce': 'edit'},
        conversationId,
      );
      decryptedText = (decryptedMap['ciphertext'] as String?) ?? rawCiphertext;
    } catch (_) {}

    void updateForConv(String cid) {
      final current = _inMemoryMessages[cid];
      if (current != null) {
        final idx = current.indexWhere((m) => m.id == messageId);
        if (idx != -1) {
          final updated = current[idx].copyWith(content: decryptedText, isEdited: true);
          current[idx] = updated;
          _inMemoryMessages[cid] = current;
          _realtimeMessageStreamController.add(updated);
          LocalDatabase.instance.upsertMessages(cid, [updated]).catchError((_) {});
        }
      }
    }

    updateForConv(conversationId);
    final mapped = _tempToRealConvMap[conversationId];
    if (mapped != null && mapped != conversationId) {
      updateForConv(mapped);
    }
  }

  void _handleRealtimeMessageReaction(
    String conversationId,
    String messageId,
    String userId,
    String emoji,
    String action,
  ) {
    void updateForConv(String cid) {
      final current = _inMemoryMessages[cid];
      if (current != null) {
        final idx = current.indexWhere((m) => m.id == messageId);
        if (idx != -1) {
          final msg = current[idx];
          final reactions = List<String>.from(msg.reactions);
          if (action == 'ADD') {
            if (!reactions.contains(emoji)) {
              reactions.add(emoji);
            }
          } else if (action == 'REMOVE') {
            reactions.remove(emoji);
          }
          final updated = msg.copyWith(reactions: reactions);
          current[idx] = updated;
          _inMemoryMessages[cid] = current;
          _realtimeMessageStreamController.add(updated);
          LocalDatabase.instance.upsertMessages(cid, [updated]).catchError((_) {});
        }
      }
    }

    updateForConv(conversationId);
    final mapped = _tempToRealConvMap[conversationId];
    if (mapped != null && mapped != conversationId) {
      updateForConv(mapped);
    }

    // Emit foreground reaction notification if enabled in Notifications Settings
    if (action == 'ADD' && userId != ApiClient.instance.userId && !isConversationOpen(conversationId)) {
      unawaited(() async {
        try {
          final conv = (inMemoryConversations ?? conversationsNotifier.value)
              .cast<ConversationModel?>()
              .firstWhere((c) => c?.id == conversationId, orElse: () => null);
          if (conv?.isMuted == true) return;
          final isGroup = conv?.isGroup == true;
          final prefs = await SharedPreferences.getInstance();
          final enabled = prefs.getBool(isGroup ? 'notif_group_reactions' : 'notif_msg_reactions') ?? true;
          if (!enabled) return;
          await AppNotificationService.instance.showIncomingMessage(
            conversationId: conversationId,
            senderName: conv?.title ?? 'LAJU',
            message: 'Bereaksi $emoji terhadap pesan',
            isGroup: isGroup,
            avatarUrl: conv?.avatarUrl,
          );
        } catch (_) {}
      }());
    }
  }

  /// Current conversation screen open by user to prevent banner popup for active chat
  String? _currentActiveConversationId;
  String? get currentActiveConversationId => _currentActiveConversationId;
  set currentActiveConversationId(String? val) {
    if (_currentActiveConversationId != val) {
      _currentActiveConversationId = val;
      PushNotificationService.setActiveConversation(val);
      if (val != null && val.isNotEmpty) {
        PushNotificationService.cancelMessageNotification(val);
      }
    }
  }

  /// Check whether a conversation is currently open and visible on screen
  bool isConversationOpen(String conversationId) {
    if (_currentActiveConversationId == null || _currentActiveConversationId!.isEmpty) {
      return false;
    }
    if (_currentActiveConversationId == conversationId) return true;
    final resolvedOpen = resolveConversationId(_currentActiveConversationId!);
    final resolvedTarget = resolveConversationId(conversationId);
    if (resolvedOpen == resolvedTarget ||
        resolvedOpen == conversationId ||
        _currentActiveConversationId == resolvedTarget) {
      return true;
    }

    // Check if open chat matches participant user ID in memory
    final list = inMemoryConversations ?? conversationsNotifier.value;
    for (final c in list) {
      final isMatch = (c.id == conversationId || c.id == resolvedTarget);
      if (isMatch) {
        if (c.participantUserId != null && c.participantUserId!.isNotEmpty) {
          if (_currentActiveConversationId == c.participantUserId ||
              _currentActiveConversationId == 'conv-${c.participantUserId}' ||
              resolvedOpen == c.participantUserId ||
              resolvedOpen == 'conv-${c.participantUserId}') {
            return true;
          }
        }
      }
      final isOpenMatch = (c.id == _currentActiveConversationId || c.id == resolvedOpen);
      if (isOpenMatch) {
        if (c.participantUserId != null && c.participantUserId!.isNotEmpty) {
          if (conversationId == c.participantUserId ||
              conversationId == 'conv-${c.participantUserId}' ||
              resolvedTarget == c.participantUserId ||
              resolvedTarget == 'conv-${c.participantUserId}') {
            return true;
          }
        }
      }
    }

    return false;
  }

  /// Mark all messages in a conversation as read: resets unread count to 0 locally & in cache
  Future<void> markConversationAsRead(String conversationId) async {
    if (conversationId.isEmpty) return;
    final realId = resolveConversationId(conversationId);

    final allIds = <String>{conversationId, realId};
    _tempToRealConvMap.forEach((tempId, rId) {
      if (rId == conversationId || rId == realId) {
        allIds.add(tempId);
      }
      if (tempId == conversationId || tempId == realId) {
        allIds.add(rId);
      }
    });

    // 1. Reset in-memory conversation list immediately
    final list = List<ConversationModel>.from(inMemoryConversations ?? conversationsNotifier.value);
    bool changed = false;
    for (int i = 0; i < list.length; i++) {
      final c = list[i];
      final isMatch = allIds.contains(c.id) ||
          (c.participantUserId != null &&
              (allIds.contains(c.participantUserId) || allIds.contains('conv-${c.participantUserId}')));
      if (isMatch) {
        allIds.add(c.id);
        if (c.participantUserId != null) {
          allIds.add(c.participantUserId!);
          allIds.add('conv-${c.participantUserId}');
        }
        if (c.unreadCount > 0) {
          list[i] = c.copyWith(unreadCount: 0);
          changed = true;
        }
      }
    }

    if (changed || inMemoryConversations == null) {
      inMemoryConversations = list;
      conversationsNotifier.value = List.unmodifiable(list);
    }

    // 2. Persist unread_count = 0 atomically in SQLite local database for all aliases
    await LocalDatabase.instance.resetUnreadCount(allIds);

    // 3. Immediately dismiss/cancel system notifications for this conversation from the status bar
    for (final id in allIds) {
      PushNotificationService.cancelMessageNotification(id);
    }
  }

  bool _isInitialSyncComplete = false;
  final Map<String, String> _tempToRealConvMap = {};
  String resolveConversationId(String id) => _tempToRealConvMap[id] ?? id;

  /// Detects MIME type from file extension
  static String detectMimeType(String path, {String? fileName}) {
    final target = (fileName != null && fileName.isNotEmpty) ? fileName : path;
    final ext = target.contains('.') ? target.split('.').last.toLowerCase() : '';
    switch (ext) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      case 'heic':
      case 'heif':
        return 'image/heic';
      case 'bmp':
        return 'image/bmp';
      case 'svg':
        return 'image/svg+xml';
      case 'mp3':
        return 'audio/mpeg';
      case 'm4a':
        return 'audio/m4a';
      case 'wav':
        return 'audio/wav';
      case 'ogg':
        return 'audio/ogg';
      case 'mp4':
        return 'video/mp4';
      case 'pdf':
        return 'application/pdf';
      default:
        return 'application/octet-stream';
    }
  }

  /// Checks whether a filename or path represents an image
  static bool isImageFile(String pathOrName) {
    if (pathOrName.isEmpty) return false;
    final clean = pathOrName.split('?').first.split('#').first;
    final ext = clean.contains('.') ? clean.split('.').last.toLowerCase() : '';
    return ext == 'jpg' ||
        ext == 'jpeg' ||
        ext == 'png' ||
        ext == 'webp' ||
        ext == 'gif' ||
        ext == 'heic' ||
        ext == 'heif' ||
        ext == 'bmp';
  }

  /// In-memory cache for TanStack Query-style instantaneous hydration
  List<ConversationModel>? inMemoryConversations;
  final ValueNotifier<List<ConversationModel>> conversationsNotifier = ValueNotifier<List<ConversationModel>>([]);
  List<ConversationModel> get conversations =>
      conversationsNotifier.value.isNotEmpty ? conversationsNotifier.value : (inMemoryConversations ?? []);
  static const int _maxCachedConversations = 12;
  static const int _maxMessagesPerConvInMemory = 100;
  final Map<String, List<MessageModel>> _inMemoryMessages = {};
  final Map<String, Map<String, String>> _conversationMemberKeys = {};

  /// Decrypts an E2EE v1 message envelope (and client-side encrypted SeaweedFS media if present).
  /// Leaves legacy plaintext messages untouched for full backward compatibility.
  Future<Map<String, dynamic>> _decryptRawMessageMap(
    Map<String, dynamic> raw,
    String conversationId,
  ) async {
    final cloned = Map<String, dynamic>.from(raw);
    final rawCipher = (cloned['ciphertext'] ?? '') as String;
    if (rawCipher.isEmpty) return cloned;

    String effectivePlain = rawCipher;
    if (LajuE2eeService.instance.isE2eeEnvelope(rawCipher)) {
      final realConvId = resolveConversationId(conversationId);
      effectivePlain = await LajuE2eeService.instance.decryptMessage(
        conversationId: realConvId,
        rawCiphertext: rawCipher,
      );
      if (effectivePlain == rawCipher && realConvId != conversationId) {
        effectivePlain = await LajuE2eeService.instance.decryptMessage(
          conversationId: conversationId,
          rawCiphertext: rawCipher,
        );
      }
      cloned['ciphertext'] = effectivePlain;
    }

    // If decrypted payload references client-side encrypted SeaweedFS media, decrypt to local cache
    if (effectivePlain.startsWith('{') &&
        effectivePlain.contains('"encKey"') &&
        effectivePlain.contains('"encNonce"')) {
      try {
        final parsed = jsonDecode(effectivePlain);
        if (parsed is Map<String, dynamic>) {
          final encKey = parsed['encKey']?.toString();
          final encNonce = parsed['encNonce']?.toString();
          final mediaUrl = (parsed['media'] ?? parsed['mediaUrl'] ?? parsed['videoUrl'])?.toString();
          if (encKey != null &&
              encKey.isNotEmpty &&
              encNonce != null &&
              encNonce.isNotEmpty &&
              mediaUrl != null &&
              mediaUrl.isNotEmpty) {
            final localPath = await LajuE2eeService.instance.downloadAndDecryptMedia(
              mediaUrl: mediaUrl,
              keyBase64: encKey,
              nonceBase64: encNonce,
              originalFileName: parsed['fileName']?.toString(),
            );
            if (localPath != null && localPath.isNotEmpty) {
              parsed['media'] = localPath;
              cloned['ciphertext'] = jsonEncode(parsed);
            }
          }
        }
      } catch (_) {}
    }

    return cloned;
  }

  /// Encrypts [plaintext] using X25519 + HKDF-SHA256 + AES-256-GCM for either
  /// a 1-on-1 DM or a multi-member Group conversation.
  Future<EncryptedPayloadResult> _encryptPayloadForConversation(
    String conversationId,
    String plaintext,
  ) async {
    final realConvId = resolveConversationId(conversationId);
    final convList = inMemoryConversations ?? conversationsNotifier.value;
    final convMatch = convList
        .where((c) => c.id == realConvId || c.id == conversationId)
        .toList();
    final isGroup = convMatch.isNotEmpty && convMatch.first.isGroup;

    if (!LajuE2eeService.instance.isReady) {
      return LajuE2eeService.instance.encryptDirect(
        conversationId: realConvId,
        peerPublicKeyBase64: '',
        plaintext: plaintext,
      );
    }

    if (isGroup) {
      var memberKeys = _conversationMemberKeys[realConvId] ?? _conversationMemberKeys[conversationId];
      if (memberKeys == null || memberKeys.isEmpty) {
        try {
          final detailRes = await ApiClient.instance.get(ApiEndpoints.conversationById(realConvId));
          if (detailRes.isSuccess && detailRes.rawJson is Map) {
            final members = detailRes.rawJson['members'];
            if (members is List) {
              final map = <String, String>{};
              for (final m in members) {
                if (m is Map && m['user'] is Map) {
                  final uid = (m['userId'] ?? m['user']['id'])?.toString();
                  final pk = m['user']['e2eePublicKey']?.toString();
                  if (uid != null && pk != null && pk.isNotEmpty) {
                    map[uid] = pk;
                    LajuE2eeService.instance.cachePeerPublicKey(uid, pk);
                  }
                }
              }
              if (map.isNotEmpty) {
                _conversationMemberKeys[realConvId] = map;
                memberKeys = map;
              }
            }
          }
        } catch (_) {}
      }
      if (memberKeys != null && memberKeys.isNotEmpty) {
        return LajuE2eeService.instance.encryptGroup(
          conversationId: realConvId,
          memberPublicKeys: memberKeys,
          plaintext: plaintext,
        );
      }
    } else {
      String? peerUserId = convMatch.isNotEmpty ? convMatch.first.participantUserId : null;
      if ((peerUserId == null || peerUserId.isEmpty) && conversationId.startsWith('conv-')) {
        peerUserId = conversationId.substring(5).trim();
      }
      if (peerUserId == null || peerUserId.isEmpty) {
        final memberKeys = _conversationMemberKeys[realConvId];
        if (memberKeys != null) {
          final myId = ApiClient.instance.userId;
          for (final uid in memberKeys.keys) {
            if (uid != myId) {
              peerUserId = uid;
              break;
            }
          }
        }
      }
      if (peerUserId != null && peerUserId.isNotEmpty) {
        final peerPub = await LajuE2eeService.instance.fetchPeerPublicKey(peerUserId);
        if (peerPub != null && peerPub.isNotEmpty) {
          return LajuE2eeService.instance.encryptDirect(
            conversationId: realConvId,
            peerPublicKeyBase64: peerPub,
            plaintext: plaintext,
          );
        }
      }
    }

    return LajuE2eeService.instance.encryptDirect(
      conversationId: realConvId,
      peerPublicKeyBase64: '',
      plaintext: plaintext,
    );
  }

  /// Clears all in-memory chat messages, sequences, and metadata on logout / account switch.
  void clearSessionCache() {
    _inMemoryMessages.clear();
    _conversationMemberKeys.clear();
    inMemoryConversations = null;
    conversationsNotifier.value = [];
    _seenMessageIds.clear();
    _notifiedMessageIds.clear();
    _markedReadMessageIds.clear();
    _lastSequenceByConv.clear();
    _tempToRealConvMap.clear();
    typingStatusNotifier.value = {};
    typingUserNamesNotifier.value = {};
    peerOnlineStatusNotifier.value = {};
  }

  List<MessageModel>? getMemoryMessages(String conversationId) {
    final list = _inMemoryMessages.remove(conversationId);
    if (list != null) {
      // Touch entry to preserve LRU recency
      _inMemoryMessages[conversationId] = list;
      if (list.isNotEmpty) {
        return List<MessageModel>.unmodifiable(list);
      }
    }
    return null;
  }

  void updateMemoryMessages(String conversationId, List<MessageModel> messages) {
    _inMemoryMessages.remove(conversationId);
    if (messages.isNotEmpty) {
      final trimmed = messages.length > _maxMessagesPerConvInMemory
          ? messages.sublist(messages.length - _maxMessagesPerConvInMemory)
          : List<MessageModel>.from(messages);
      _inMemoryMessages[conversationId] = trimmed;
    } else {
      _inMemoryMessages[conversationId] = [];
    }

    // Evict least-recently-used conversation buffers (never evict active chat)
    while (_inMemoryMessages.length > _maxCachedConversations) {
      final evictKey = _inMemoryMessages.keys.firstWhere(
        (k) => k != currentActiveConversationId && k != conversationId,
        orElse: () => _inMemoryMessages.keys.first,
      );
      _inMemoryMessages.remove(evictKey);
    }
  }

  /// Active typing indicators per conversation ID (true if remote participant is typing)
  final ValueNotifier<Map<String, bool>> typingStatusNotifier = ValueNotifier({});

  /// Active typing user names per conversation ID (e.g. 'Alice')
  final ValueNotifier<Map<String, String?>> typingUserNamesNotifier = ValueNotifier({});

  /// Real-time peer online status per conversation ID
  final ValueNotifier<Map<String, bool>> peerOnlineStatusNotifier = ValueNotifier({});

  /// Update remote typing indicator state (received from backend sync)
  void setTyping(String conversationId, bool isTyping) {
    setTypingDetails(conversationId, isTyping, null);
  }

  /// Update remote typing indicator state with user names
  void setTypingDetails(String conversationId, bool isTyping, [List<String>? typingUsers]) {
    final currentStatus = Map<String, bool>.from(typingStatusNotifier.value);
    final currentNames = Map<String, String?>.from(typingUserNamesNotifier.value);

    final idsToUpdate = <String>{conversationId};
    final resolved = resolveConversationId(conversationId);
    idsToUpdate.add(resolved);
    _tempToRealConvMap.forEach((tempId, realId) {
      if (realId == conversationId || realId == resolved) {
        idsToUpdate.add(tempId);
      }
    });

    for (final cid in idsToUpdate) {
      if (isTyping) {
        currentStatus[cid] = true;
        if (typingUsers != null && typingUsers.isNotEmpty) {
          currentNames[cid] = typingUsers.join(', ');
        } else {
          currentNames[cid] = null;
        }
      } else {
        currentStatus.remove(cid);
        currentNames.remove(cid);
      }
    }
    typingStatusNotifier.value = currentStatus;
    typingUserNamesNotifier.value = currentNames;
  }

  /// Update peer online status for a conversation
  void setPeerOnline(String conversationId, bool isOnline) {
    final current = Map<String, bool>.from(peerOnlineStatusNotifier.value);
    if (current[conversationId] != isOnline) {
      current[conversationId] = isOnline;
      peerOnlineStatusNotifier.value = current;
    }
  }

  /// Inform backend of current user's typing activity so the other party sees it
  Future<void> sendTypingStatus(String conversationId, bool isTyping) async {
    final effectiveConvId = resolveConversationId(conversationId);
    // Instant WebSocket typing broadcast (0ms delay)
    ChatWebSocketService.instance.sendTyping(effectiveConvId, isTyping);
    try {
      await ApiClient.instance.post(
        ApiEndpoints.conversationTyping(effectiveConvId),
        body: {'isTyping': isTyping},
      );
    } catch (_) {
      // Ignored non-critical broadcast
    }
  }

  /// Search users in the backend directory for new chats or group members
  Future<List<UserDirectoryItem>> searchUsers(String query) async {
    final cleanQ = query.trim();
    // Zero-Knowledge Privacy Policy: Do not query public directory with empty or short string
    if (cleanQ.isEmpty || cleanQ.length < 3) {
      return [];
    }
    try {
      final response = await ApiClient.instance.get(
        ApiEndpoints.users,
        queryParams: {'q': cleanQ},
      );

      if (response.isSuccess && response.rawJson is Map) {
        final usersList = response.rawJson['users'];
        if (usersList is List) {
          return usersList
              .map((u) => UserDirectoryItem.fromJson(u as Map<String, dynamic>))
              .toList();
        }
      }
    } catch (e) {
      debugPrint('[ConversationService] searchUsers error: $e');
    }
    return [];
  }

  /// Fetch user profile by ID or username from backend API
  Future<Map<String, dynamic>?> fetchUserProfile(String userIdOrUsername) async {
    if (userIdOrUsername.trim().isEmpty) return null;
    try {
      final response = await ApiClient.instance.get('${ApiEndpoints.users}/${userIdOrUsername.trim()}');
      if (response.isSuccess && response.rawJson is Map) {
        return Map<String, dynamic>.from(response.rawJson as Map);
      }
    } catch (e) {
      debugPrint('[ConversationService] fetchUserProfile error: $e');
    }
    return null;
  }

  /// Toggles mute status for a conversation, notifies listeners, persists to SQLite, and syncs to backend
  Future<void> toggleMute(String conversationId, bool isMuted) async {
    final list = inMemoryConversations ??
        (conversationsNotifier.value.isNotEmpty
            ? List<ConversationModel>.from(conversationsNotifier.value)
            : <ConversationModel>[]);
    final idx = list.indexWhere((c) => c.id == conversationId);
    if (idx != -1) {
      final updated = list[idx].copyWith(isMuted: isMuted);
      await updateConversationLocally(updated);
    } else {
      unawaited(syncConversationPreferences(conversationId, isMuted: isMuted));
    }
  }

  /// Syncs per-member conversation preferences (pin, archive, lock, mute, favorite, labels) to backend
  Future<void> syncConversationPreferences(
    String conversationId, {
    bool? isPinned,
    bool? isArchived,
    bool? isLocked,
    bool? isMuted,
    bool? isFavorite,
    List<String>? labels,
  }) async {
    if (conversationId.isEmpty || conversationId.startsWith('conv-')) return;
    try {
      await ApiClient.instance.patch(
        ApiEndpoints.conversationPreferences(conversationId),
        body: {
          if (isPinned != null) 'isPinned': isPinned,
          if (isArchived != null) 'isArchived': isArchived,
          if (isLocked != null) 'isLocked': isLocked,
          if (isMuted != null) 'isMuted': isMuted,
          if (isFavorite != null) 'isFavorite': isFavorite,
          if (labels != null) 'labels': labels,
        },
      );
    } catch (e) {
      debugPrint('[ConversationService] syncConversationPreferences error: $e');
    }
  }

  /// Updates local state of a conversation (pin, lock, archive, mute, favorite, labels) and persists to SQLite + backend
  Future<void> updateConversationLocally(ConversationModel updated, {bool syncBackend = true}) async {
    final list = inMemoryConversations ?? (conversationsNotifier.value.isNotEmpty ? List<ConversationModel>.from(conversationsNotifier.value) : <ConversationModel>[]);
    final idx = list.indexWhere((c) => c.id == updated.id);
    if (idx != -1) {
      list[idx] = updated;
    } else {
      list.add(updated);
    }
    _sortConversations(list);
    inMemoryConversations = list;
    await LocalDatabase.instance.upsertConversations([updated]);
    conversationsNotifier.value = List.unmodifiable(list);
    if (syncBackend && !updated.id.startsWith('conv-')) {
      unawaited(syncConversationPreferences(
        updated.id,
        isPinned: updated.isPinned,
        isArchived: updated.isArchived,
        isLocked: updated.isLocked,
        isMuted: updated.isMuted,
        isFavorite: updated.isFavorite,
        labels: updated.labels,
      ));
    }
  }

  /// Blocks a user via AccountController + backend API (unified single source of truth)
  Future<bool> blockUser(String userIdOrName, {String? displayName}) async {
    final ok = await AccountController.instance.addBlockedContact(
      displayName ?? userIdOrName,
      userId: userIdOrName,
    );
    return ok;
  }

  /// Unblocks a user via AccountController + backend API
  Future<bool> unblockUser(String userIdOrName) async {
    return AccountController.instance.removeBlockedContact(userIdOrName);
  }

  /// Checks if a user is blocked via unified AccountController
  Future<bool> isUserBlocked(String userIdOrName) async {
    return AccountController.instance.isContactBlocked(userIdOrName);
  }

  /// Return conversations from local SQLite cache (offline-safe, instant).
  Future<List<ConversationModel>> getConversationsFromCache() async {
    final cached = await LocalDatabase.instance.getConversations();
    if (cached.isNotEmpty) {
      _sortConversations(cached);
      inMemoryConversations = cached;
      conversationsNotifier.value = List.unmodifiable(cached);
    }
    return cached;
  }

  /// Fetch conversations for the current authenticated user (coalesces concurrent calls)
  Future<List<ConversationModel>> fetchConversations() {
    final existing = _inFlightFetchConversations;
    if (existing != null) {
      return existing;
    }
    final future = _fetchConversationsInternal();
    _inFlightFetchConversations = future;
    future.whenComplete(() {
      if (identical(_inFlightFetchConversations, future)) {
        _inFlightFetchConversations = null;
      }
    });
    return future;
  }

  Future<List<ConversationModel>> _fetchConversationsInternal() async {
    try {
      final response = await ApiClient.instance.get(ApiEndpoints.conversations);

      if (response.isSuccess && response.rawJson is List) {
        final list = response.rawJson as List;
        final currentUserId = ApiClient.instance.userId;

        // Load existing conversations from SQLite and memory to preserve user settings:
        // isPinned, isLocked, isArchived, isMuted, unreadCount
        final cachedMap = <String, ConversationModel>{};
        final dbConvs = await LocalDatabase.instance.getConversations();
        for (final c in dbConvs) {
          cachedMap[c.id] = c;
        }
        if (inMemoryConversations != null && inMemoryConversations!.isNotEmpty) {
          for (final c in inMemoryConversations!) {
            cachedMap[c.id] = c;
          }
        }

        // Check for new incoming messages across conversations and trigger notifications
        for (final item in list) {
          final convId = item['id'] as String?;
          if (convId == null) continue;

          // Register alias mapping & cache peers' X25519 E2EE public keys
          final members = item['members'];
          if (members is List) {
            final convKeyMap = <String, String>{};
            for (final m in members) {
              if (m is Map) {
                final uId = m['userId'] as String?;
                if (uId != null && uId != currentUserId) {
                  _tempToRealConvMap['conv-$uId'] = convId;
                  _tempToRealConvMap[uId] = convId;
                }
                if (uId != null && m['user'] is Map) {
                  final pk = m['user']['e2eePublicKey']?.toString();
                  if (pk != null && pk.isNotEmpty) {
                    LajuE2eeService.instance.cachePeerPublicKey(uId, pk);
                    convKeyMap[uId] = pk;
                  }
                }
              }
            }
            if (convKeyMap.isNotEmpty) {
              _conversationMemberKeys[convId] = convKeyMap;
            }
          }

          final serverPurgedAt = item['purgedAt'] as String?;
          if (serverPurgedAt != null) {
            final prefs = await SharedPreferences.getInstance();
            final localClearedStr = prefs.getString('laju_chat_cleared_at_$convId');
            final pDate = DateTime.tryParse(serverPurgedAt);
            final lDate = localClearedStr != null ? DateTime.tryParse(localClearedStr) : null;
            if (pDate != null && (lDate == null || pDate.isAfter(lDate))) {
              await LocalDatabase.instance.clearMessages(convId);
              _inMemoryMessages[convId] = [];
              await prefs.setString('laju_chat_cleared_at_$convId', serverPurgedAt);
            }
          }

          final msgs = item['messages'] as List?;
          if (msgs != null && msgs.isNotEmpty) {
            final latestRaw = msgs[0] as Map<String, dynamic>;
            final latest = await _decryptRawMessageMap(latestRaw, convId);
            msgs[0] = latest;
            final rawMsg = (latest['ciphertext'] ?? '') as String;
            if (rawMsg.contains('"type":"wallpaper_change"') || rawMsg.contains('"wallpaper_change"')) {
              try {
                final parsed = jsonDecode(rawMsg);
                if (parsed is Map && parsed['type'] == 'wallpaper_change') {
                  final wpId = parsed['wallpaperId'] as String? ?? 'none';
                  ChatAppearanceController.instance.syncRemoteChatWallpaper(convId, wpId);
                }
              } catch (_) {}
            }

            final latestMsgId = latest['id'] as String?;
            final senderId = latest['senderUserId'] as String?;

            if (latestMsgId != null) {
              final isSeen = _seenMessageIds.contains(latestMsgId);
              _recordSeenMessageId(latestMsgId);

              // Update in-memory message cache & SQLite without falsely incrementing unreadCount on historical messages
              final parsedMsg = parseMessageFromJson(latest, convId);
              final current = _inMemoryMessages[convId] ?? [];
              final existingIdx = current.indexWhere((m) => m.id == parsedMsg.id);
              if (existingIdx != -1) {
                current[existingIdx] = parsedMsg;
              } else {
                current.add(parsedMsg);
              }
              _inMemoryMessages[convId] = current;
              LocalDatabase.instance.upsertMessages(convId, [parsedMsg]).catchError((_) {});

              final old = cachedMap[convId];
              final isOutgoing = senderId == currentUserId;
              final msgTimestamp = parsedMsg.timestamp;
              final isGenuinelyNew = !isSeen &&
                  _isInitialSyncComplete &&
                  old != null &&
                  msgTimestamp.isAfter(old.lastMessageTime) &&
                  !isOutgoing;

              if (isGenuinelyNew) {
                _handleRealtimeNewMessage(convId, parsedMsg);
              }

              if (senderId != null && senderId != currentUserId) {
                if (_isInitialSyncComplete && isGenuinelyNew) {
                  final msgType = latest['messageType'] as String?;
                  DataStorageController.instance.recordMessageReceived(
                    bytes: rawMsg.isNotEmpty ? rawMsg.length : 64,
                    isMedia: msgType == 'ATTACHMENT' || rawMsg.contains('"media"'),
                  );
                }

                // If initial sync is complete and user is not currently in this chat, trigger notification!
                final isConvMuted = cachedMap[convId]?.isMuted ?? false;
                if (_isInitialSyncComplete && isGenuinelyNew && !isConversationOpen(convId) && !isConvMuted) {
                  final isGroup = item['type'] == 'GROUP';
                  String notifTitle = item['title'] ?? '';
                  String? avatarUrl;
                  final members = item['members'];
                  if (members is List) {
                    final otherMember = members.firstWhere(
                      (m) => m is Map && m['userId'] != currentUserId,
                      orElse: () => null,
                    );
                    if (otherMember != null && otherMember['user'] is Map) {
                      if (notifTitle.isEmpty || !isGroup) {
                        notifTitle = otherMember['user']['username'] ?? notifTitle;
                      }
                      avatarUrl = otherMember['user']['avatarUrl'];
                    }
                  }
                  if (notifTitle.isEmpty) notifTitle = isGroup ? 'Group Chat' : 'Pesan Baru';

                  final rawCipher = (latest['ciphertext'] ?? '') as String;
                  final rawMsgType = (latest['messageType'] as String?)?.toUpperCase();

                  // Never show incoming message popup for call logs or system control messages
                  if (rawMsgType == 'CONTROL' ||
                      rawCipher.contains('"type":"call_log"') ||
                      rawCipher.contains('"type": "call_log"') ||
                      rawCipher.contains('"call_log"')) {
                    continue;
                  }

                  String preview = rawCipher;
                  if (preview.startsWith('{') && (preview.contains('"media"') || preview.contains('"type"'))) {
                    try {
                      final parsed = jsonDecode(preview);
                      final msgType = parsed['type'] as String?;
                      final cap = (parsed['caption'] ?? '') as String;
                      if (msgType == 'call_log' || msgType == 'wallpaper_change') {
                        continue;
                      } else if (msgType == 'document') {
                        final fn = (parsed['fileName'] as String?) ?? 'Dokumen';
                        preview = cap.isNotEmpty ? cap : fn;
                      } else if (msgType == 'audio') {
                        preview = 'Pesan Suara';
                      } else if (msgType == 'sticker') {
                        preview = 'Stiker';
                      } else if (msgType == 'location') {
                        preview = (parsed['name'] as String?)?.isNotEmpty == true ? (parsed['name'] as String) : 'Berbagi Lokasi';
                      } else if (cap.isNotEmpty) {
                        preview = cap;
                      } else {
                        preview = 'Foto';
                      }
                    } catch (_) {
                      preview = 'Lampiran';
                    }
                  } else if (preview.startsWith('data:image')) {
                    preview = 'Foto';
                  } else if (preview.startsWith('data:audio')) {
                    preview = 'Pesan Suara';
                  } else if (preview.startsWith('data:') || preview.startsWith('Berkas Dokumen')) {
                    preview = 'Berkas Dokumen';
                  }

                  _notifyIncomingForegroundMessage(
                    messageId: parsedMsg.id,
                    conversationId: convId,
                    title: notifTitle,
                    preview: preview,
                    isGroup: isGroup,
                    avatarUrl: avatarUrl,
                  );
                }
              }
            }
          }
        }
        _isInitialSyncComplete = true;

        final conversations = list.map((item) {
          final isGroup = item['type'] == 'GROUP';
          String title = item['title'] ?? '';
          String? avatarUrl;
          String? participantUserId;
          String? participantPhone;
          String? participantAbout;
          int? participantTrustScore;

          final members = item['members'];
          if (members is List) {
            final otherMember = members.firstWhere(
              (m) => m is Map && m['userId'] != currentUserId,
              orElse: () => null,
            );
            if (otherMember != null) {
              participantUserId = otherMember['userId'] as String?;
              if (otherMember['user'] is Map) {
                final u = otherMember['user'];
                participantUserId ??= u['id'] as String?;
                participantPhone = u['phoneNumber'] as String?;
                participantAbout = u['about'] as String?;
                if (u['trustScore'] is num) {
                  participantTrustScore = (u['trustScore'] as num).toInt();
                }
                if (!isGroup) {
                  if (title.isEmpty) title = u['username'] ?? '';
                  avatarUrl = u['avatarUrl'] as String?;
                }
              }
            }
          }

          if (isGroup) {
            avatarUrl = item['avatarUrl'] as String? ??
                GroupController.instance.getGroup(item['id']?.toString() ?? '')?.avatarPath;
          }

          if (title.isEmpty) {
            title = isGroup ? 'Group Chat' : 'Direct Chat';
          }

          final firstMsgMap = (item['messages'] is List && (item['messages'] as List).isNotEmpty)
              ? item['messages'][0] as Map?
              : null;
          final isMsgRecalled = firstMsgMap != null &&
              (firstMsgMap['state'] == 'DELETED' || firstMsgMap['ciphertext'] == '__DELETED_FOR_EVERYONE__');

          final isOutgoingLatest = firstMsgMap != null && firstMsgMap['senderUserId'] == currentUserId;
          final recallText = isOutgoingLatest ? 'Anda menarik pesan ini' : 'Pesan ini telah ditarik';

          final lastMsgRaw = firstMsgMap != null
              ? (isMsgRecalled ? recallText : (firstMsgMap['ciphertext'] ?? 'Encrypted Message'))
              : (item['purgedAt'] != null ? 'Pesan telah dihancurkan' : 'No messages yet');
          String lastMsg = lastMsgRaw;
          if (!isMsgRecalled && lastMsg.startsWith('{') && (lastMsg.contains('"media"') || lastMsg.contains('"type"'))) {
            try {
              final parsed = jsonDecode(lastMsg);
              final msgType = parsed['type'] as String?;
              final cap = (parsed['caption'] ?? '') as String;
              if (msgType == 'call_log') {
                final isVideo = parsed['isVideo'] == true;
                final status = (parsed['status'] ?? 'COMPLETED') as String;
                final dur = (parsed['durationSeconds'] as num?)?.toInt() ?? 0;
                final durStr = dur > 0 ? ' (${dur ~/ 60}:${(dur % 60).toString().padLeft(2, '0')})' : '';
                if (status == 'MISSED') {
                  lastMsg = isVideo ? '📹 Panggilan video tak terjawab' : '📞 Panggilan tak terjawab';
                } else if (status == 'REJECTED') {
                  lastMsg = '❌ Panggilan ditolak';
                } else {
                  lastMsg = isVideo ? '📹 Panggilan video$durStr' : '📞 Panggilan suara$durStr';
                }
              } else if (msgType == 'wallpaper_change') {
                final wpName = (parsed['wallpaperName'] ?? '') as String;
                lastMsg = wpName == 'Default Polos'
                    ? 'Menyetel wallpaper ke default'
                    : 'Mengubah wallpaper ke "$wpName"';
              } else if (msgType == 'audio') {
                lastMsg = 'Pesan Suara';
              } else if (msgType == 'sticker') {
                lastMsg = 'Stiker';
              } else if (msgType == 'document') {
                final fn = (parsed['fileName'] as String?) ?? 'Dokumen';
                lastMsg = cap.isNotEmpty ? cap : fn;
              } else if (msgType == 'location') {
                lastMsg = 'Berbagi Lokasi';
              } else if (cap.isNotEmpty) {
                lastMsg = cap;
              } else {
                lastMsg = 'Foto';
              }
            } catch (_) {
              lastMsg = 'Foto';
            }
          } else if (lastMsg.startsWith('data:image')) {
            lastMsg = 'Foto';
          } else if (lastMsg.startsWith('data:audio')) {
            lastMsg = 'Pesan Suara';
          } else if (lastMsg.startsWith('data:')) {
            lastMsg = 'Berkas Dokumen';
          }

          if (lastMsg.length > 250) {
            lastMsg = '${lastMsg.substring(0, 250)}...';
          }

          final convId = item['id'] as String? ?? '';
          final safetyPreview = SafetyNumberHelper.getPreview(
            SafetyNumberHelper.deriveSafetyNumber(convId, participantUserId ?? currentUserId ?? 'peer'),
          );

          final old = cachedMap[convId];
          final isPinned = item.containsKey('isPinned') ? (item['isPinned'] == true) : (old?.isPinned ?? false);
          final isLocked = item.containsKey('isLocked') ? (item['isLocked'] == true) : (old?.isLocked ?? false);
          final isArchived = item.containsKey('isArchived') ? (item['isArchived'] == true) : (old?.isArchived ?? false);
          final isMuted = item.containsKey('isMuted') ? (item['isMuted'] == true) : (old?.isMuted ?? false);
          final isFavorite = item.containsKey('isFavorite') ? (item['isFavorite'] == true) : (old?.isFavorite ?? false);
          final labels = (item['labels'] is List)
              ? (item['labels'] as List).map((e) => e.toString()).toList()
              : (old?.labels ?? const <String>[]);
          final disappearingSeconds = (item['disappearingSeconds'] as num?)?.toInt() ?? old?.disappearingSeconds;
          final isCurOpen = isConversationOpen(convId);
          final unreadCount = (isCurOpen || isOutgoingLatest) ? 0 : (old?.unreadCount ?? 0);

          DateTime effectiveMsgTime;
          if (firstMsgMap != null && firstMsgMap['createdAt'] != null) {
            effectiveMsgTime = DateHelper.parseUtc(firstMsgMap['createdAt']);
          } else {
            effectiveMsgTime = DateHelper.parseUtc(item['updatedAt'] ?? item['createdAt']);
          }

          if (old != null && old.lastMessageTime.isAfter(effectiveMsgTime)) {
            effectiveMsgTime = old.lastMessageTime;
          }

          return ConversationModel(
            id: convId,
            title: title,
            lastMessage: lastMsg,
            lastMessageTime: effectiveMsgTime,
            unreadCount: unreadCount,
            isGroup: isGroup,
            isOnline: !isGroup && (item['isOnline'] == true),
            isKeyVerified: true,
            hasDisappearingMessages: disappearingSeconds != null && disappearingSeconds > 0,
            disappearingSeconds: disappearingSeconds,
            isPinned: isPinned,
            isLocked: isLocked,
            isArchived: isArchived,
            isMuted: isMuted,
            isFavorite: isFavorite,
            labels: labels,
            avatarUrl: avatarUrl ?? old?.avatarUrl,
            safetyNumberPreview: safetyPreview,
            participantUserId: participantUserId,
            participantPhone: participantPhone,
            participantAbout: participantAbout,
            participantTrustScore: participantTrustScore,
            isOutgoingLatest: isOutgoingLatest,
          );
        }).toList();

        _sortConversations(conversations);

        // Note: Background system notifications are owned exclusively by LajuPushService,
        // and foreground notifications are dispatched via _notifyIncomingForegroundMessage above
        // (avoiding duplicate phone-default + LAJU ringtones).

        // Prune groups in SQLite that are no longer in server list (e.g. left or kicked)
        // Reuse dbConvs loaded above instead of querying SQLite a second time.
        final serverConvIds = conversations.map((c) => c.id).toSet();
        for (final c in dbConvs) {
          if (c.isGroup && !serverConvIds.contains(c.id)) {
            await LocalDatabase.instance.deleteConversation(c.id);
            _inMemoryMessages.remove(c.id);
            GroupController.instance.removeGroup(c.id);
          }
        }

        // Persist to local cache and memory cache only if data has changed
        final hasChanged = !ConversationModel.areListsEqual(inMemoryConversations, conversations);
        if (hasChanged) {
          inMemoryConversations = conversations;
          conversationsNotifier.value = List.unmodifiable(conversations);
          LocalDatabase.instance.upsertConversations(conversations);
        }
        return conversations;
      }
    } catch (e) {
      debugPrint('[ConversationService] fetchConversations error: $e');
    }
    return [];
  }

  /// Fast foreground poll to check for any new messages
  Future<void> syncForegroundMessages() async {
    await fetchConversations();
  }

  /// Create a 1-on-1 personal conversation
  Future<String?> createPersonalConversation(String otherUserId) async {
    var cleanId = otherUserId.trim();
    if (cleanId.startsWith('conv-')) {
      cleanId = cleanId.substring(5).trim();
    }
    if (cleanId.isEmpty || cleanId.startsWith('grp-') || cleanId == 'm-you') {
      debugPrint('[ConversationService] createPersonalConversation diabaikan, format identifier tidak valid: $cleanId');
      return null;
    }

    if (_tempToRealConvMap.containsKey('conv-$cleanId')) {
      return _tempToRealConvMap['conv-$cleanId'];
    }

    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.conversations,
        body: {
          'type': 'PERSONAL',
          'participantUserIds': [cleanId],
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final convId = response.rawJson['id'] as String?;
        if (convId != null && convId.isNotEmpty) {
          _tempToRealConvMap['conv-$cleanId'] = convId;
          _tempToRealConvMap[cleanId] = convId;
          return convId;
        }
      }
    } catch (e) {
      debugPrint('[ConversationService] createPersonalConversation error: $e');
    }
    return null;
  }

  /// Create a new group conversation
  Future<String?> createGroupConversation({
    required String title,
    required List<String> participantUserIds,
    String? description,
    String? wallpaperId,
    String? killPin,
    List<String>? authorizedWipeUserIds,
    String? avatarUrl,
    int? disappearingSeconds,
    Map<String, dynamic>? permissions,
  }) async {
    final validParticipants = participantUserIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty && !id.startsWith('conv-') && !id.startsWith('grp-') && !id.startsWith('m-'))
        .toList();

    if (validParticipants.isEmpty) {
      debugPrint('[ConversationService] createGroupConversation diabaikan, tidak ada anggota valid');
      return null;
    }

    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.conversations,
        body: {
          'type': 'GROUP',
          'title': title,
          if (description != null && description.isNotEmpty) 'description': description,
          if (avatarUrl != null && avatarUrl.isNotEmpty) 'avatarUrl': avatarUrl,
          'participantUserIds': validParticipants,
          if (wallpaperId != null && wallpaperId.isNotEmpty) 'wallpaperId': wallpaperId,
          if (killPin != null && killPin.isNotEmpty) 'killPin': killPin,
          if (authorizedWipeUserIds != null && authorizedWipeUserIds.isNotEmpty)
            'authorizedWipeUserIds': authorizedWipeUserIds,
          if (disappearingSeconds != null && disappearingSeconds > 0)
            'disappearingSeconds': disappearingSeconds,
          if (permissions != null) 'permissions': permissions,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final convId = response.rawJson['id']?.toString();
        return convId;
      } else {
        debugPrint('[ConversationService] createGroupConversation failed: ${response.statusCode} ${response.errorMessage}');
      }
    } catch (e) {
      debugPrint('[ConversationService] createGroupConversation error: $e');
    }
    return null;
  }

  /// Permanently wipe all messages and data for this conversation for all members
  Future<bool> destructiveWipeGroup(String conversationId, String pin) async {
    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.conversationDestructiveWipe(conversationId),
        body: {'pin': pin.trim()},
      );

      if (response.isSuccess) {
        // Clear local database messages for this conversation
        await LocalDatabase.instance.clearMessages(conversationId);
        // Also update local conversation entry lastMessage
        final conv = await LocalDatabase.instance.getConversation(conversationId);
        if (conv != null) {
          final updated = conv.copyWith(
            lastMessage: 'Pesan telah dihancurkan',
            unreadCount: 0,
          );
          await LocalDatabase.instance.upsertConversations([updated]);
        }
        return true;
      } else {
        final msg = response.errorMessage ?? 'Gagal menghancurkan riwayat obrolan';
        debugPrint('[ConversationService] destructiveWipeGroup failed: ${response.statusCode} $msg');
        throw Exception(msg);
      }
    } catch (e) {
      debugPrint('[ConversationService] destructiveWipeGroup error: $e');
      rethrow;
    }
  }

  /// Permanently delete a group and evict all members
  Future<bool> deleteGroup(String conversationId, String pin) async {
    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.conversationDeleteGroup(conversationId),
        body: {'pin': pin.trim()},
      );

      if (response.isSuccess) {
        _inMemoryMessages.remove(conversationId);
        await LocalDatabase.instance.deleteConversation(conversationId);
        await LocalDatabase.instance.clearMessages(conversationId);
        _realtimeGroupDeletedController.add(conversationId);
        await fetchConversations();
        return true;

      } else {
        final msg = response.errorMessage ?? 'Gagal menghapus grup';
        debugPrint('[ConversationService] deleteGroup failed: ${response.statusCode} $msg');
        throw Exception(msg);
      }
    } catch (e) {
      debugPrint('[ConversationService] deleteGroup error: $e');
      rethrow;
    }
  }

  /// Update group info (title, description, permissions)

  Future<bool> updateGroup({
    required String conversationId,
    String? title,
    String? description,
    Map<String, dynamic>? permissions,
    String? avatarUrl,
  }) async {
    try {
      final response = await ApiClient.instance.patch(
        ApiEndpoints.conversationById(conversationId),
        body: {
          if (title != null) 'title': title,
          if (description != null) 'description': description,
          if (permissions != null) 'permissions': permissions,
          if (avatarUrl != null) 'avatarUrl': avatarUrl,
        },
      );
      return response.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] updateGroup error: $e');
      return false;
    }
  }

  /// Add member to group
  Future<bool> addMember(String conversationId, String userId, [String role = 'MEMBER']) async {
    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.conversationMembers(conversationId),
        body: {
          'userId': userId,
          'role': role,
        },
      );
      return response.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] addMember error: $e');
      return false;
    }
  }

  /// Change member role (ADMIN or MEMBER)
  Future<bool> changeMemberRole(String conversationId, String targetUserId, bool isAdmin) async {
    try {
      final response = await ApiClient.instance.patch(
        ApiEndpoints.conversationMemberRole(conversationId, targetUserId),
        body: {
          'role': isAdmin ? 'ADMIN' : 'MEMBER',
        },
      );
      return response.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] changeMemberRole error: $e');
      return false;
    }
  }

  /// Remove member from group
  Future<bool> removeMember(String conversationId, String targetUserId) async {
    try {
      final response = await ApiClient.instance.delete(
        ApiEndpoints.conversationMemberRole(conversationId, targetUserId),
      );
      return response.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] removeMember error: $e');
      return false;
    }
  }

  /// Leave a group conversation
  Future<bool> leaveGroup(String conversationId, {String? newOwnerUserId}) async {
    try {
      final realId = resolveConversationId(conversationId);
      final response = await ApiClient.instance.post(
        ApiEndpoints.conversationLeave(realId),
        body: newOwnerUserId != null ? {'newOwnerUserId': newOwnerUserId} : {},
      );
      if (response.isSuccess) {
        // Completely delete group and history from local storage and memory
        await LocalDatabase.instance.deleteConversation(conversationId);
        if (realId != conversationId) {
          await LocalDatabase.instance.deleteConversation(realId);
        }
        _inMemoryMessages.remove(conversationId);
        _inMemoryMessages.remove(realId);
        GroupController.instance.removeGroup(conversationId);
        GroupController.instance.removeGroup(realId);

        if (inMemoryConversations != null) {
          inMemoryConversations = inMemoryConversations!
              .where((c) => c.id != conversationId && c.id != realId)
              .toList();
          conversationsNotifier.value = List.from(inMemoryConversations!);
        } else {
          final cur = List<ConversationModel>.from(conversationsNotifier.value);
          cur.removeWhere((c) => c.id == conversationId || c.id == realId);
          conversationsNotifier.value = cur;
        }
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[ConversationService] leaveGroup error: $e');
      return false;
    }
  }

  /// Transfer ownership of a group to another member
  Future<bool> transferGroupOwnership(String conversationId, String newOwnerUserId) async {
    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.conversationTransferOwnership(conversationId),
        body: {'newOwnerUserId': newOwnerUserId},
      );
      return response.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] transferGroupOwnership error: $e');
      return false;
    }
  }

  /// Fetch full details of a conversation (including all members and roles)
  Future<Map<String, dynamic>?> getConversationDetails(String conversationId) async {
    try {
      final response = await ApiClient.instance.get(
        ApiEndpoints.conversationById(conversationId),
      );
      if (response.isSuccess && response.rawJson is Map) {
        return Map<String, dynamic>.from(response.rawJson);
      }
    } catch (e) {
      debugPrint('[ConversationService] getConversationDetails error: $e');
    }
    return null;
  }

  /// Return messages from local SQLite cache for a conversation (offline-safe, instant).
  Future<List<MessageModel>> getMessagesFromCache(String conversationId) async {
    final cached = await LocalDatabase.instance.getMessages(conversationId);
    final prefs = await SharedPreferences.getInstance();
    final clearedStr = prefs.getString('laju_chat_cleared_at_$conversationId');
    List<MessageModel> result = cached;
    if (clearedStr != null) {
      final clearedAt = DateTime.tryParse(clearedStr);
      if (clearedAt != null) {
        result = cached.where((m) => m.timestamp.isAfter(clearedAt)).toList();
      }
    }
    if (result.isNotEmpty) {
      updateMemoryMessages(conversationId, result);
    } else {
      updateMemoryMessages(conversationId, []);
    }
    return result;
  }

  /// Fetch message history for a conversation.
  /// When [incremental] is true, automatically passes the last known sequence `cursor`
  /// so the server only sends delta messages (0 rows when nothing changed) and merges
  /// them into local caches without overwriting existing history.
  Future<List<MessageModel>> fetchMessages(
    String conversationId, {
    int limit = 50,
    int? cursor,
    bool incremental = false,
  }) async {
    String effectiveConvId = _tempToRealConvMap[conversationId] ?? conversationId;
    if (effectiveConvId.startsWith('conv-')) {
      final targetUserId = effectiveConvId.substring(5).trim();
      final resolvedId = await createPersonalConversation(targetUserId);
      if (resolvedId != null && resolvedId.isNotEmpty) {
        effectiveConvId = resolvedId;
      }
    }

    final int? effectiveCursor = cursor ?? (incremental ? getLastSequence(effectiveConvId) : null);

    try {
      final queryParams = <String, String>{
        'limit': limit.toString(),
        if (effectiveCursor != null) 'cursor': effectiveCursor.toString(),
      };

      final response = await ApiClient.instance.get(
        ApiEndpoints.conversationMessages(effectiveConvId),
        queryParams: queryParams,
      );

      if (response.isSuccess && response.rawJson is Map) {
        if (response.rawJson.containsKey('isTyping')) {
          final isTyping = response.rawJson['isTyping'] == true;
          final typingUsersRaw = response.rawJson['typingUsers'] as List?;
          final typingUsers = typingUsersRaw != null ? typingUsersRaw.map((u) => u.toString()).toList() : <String>[];
          setTypingDetails(conversationId, isTyping, typingUsers);
          if (effectiveConvId != conversationId) {
            setTypingDetails(effectiveConvId, isTyping, typingUsers);
          }
        }

        if (response.rawJson.containsKey('peerOnline')) {
          final isPeerOnline = response.rawJson['peerOnline'] == true;
          setPeerOnline(conversationId, isPeerOnline);
          if (effectiveConvId != conversationId) {
            setPeerOnline(effectiveConvId, isPeerOnline);
          }
        }

        if (response.rawJson.containsKey('groupInfo') && response.rawJson['groupInfo'] is Map) {
          final gInfo = response.rawJson['groupInfo'] as Map;
          GroupController.instance.updateGroupFromRealtime(
            groupId: effectiveConvId,
            title: gInfo['title'] as String?,
            description: gInfo['description'] as String?,
            avatarUrl: gInfo['avatarUrl'] as String?,
            memberCount: (gInfo['memberCount'] as num?)?.toInt(),
            isMember: gInfo['isMember'] == true,
            role: gInfo['role'] as String?,
          );
        }

        if (response.rawJson['memberPublicKeys'] is Map) {
          final rawMap = Map<String, dynamic>.from(response.rawJson['memberPublicKeys'] as Map);
          LajuE2eeService.instance.cacheMemberPublicKeys(rawMap);
          final strMap = <String, String>{};
          rawMap.forEach((k, v) {
            if (v is String && v.isNotEmpty) strMap[k] = v;
          });
          if (strMap.isNotEmpty) {
            _conversationMemberKeys[effectiveConvId] = strMap;
          }
        }

        final messagesList = response.rawJson['messages'];
        if (messagesList is List) {
          final decryptedMaps = await Future.wait(
            messagesList.map((m) => _decryptRawMessageMap(Map<String, dynamic>.from(m as Map), effectiveConvId)),
          );
          final messages = decryptedMaps.map((m) {
            return parseMessageFromJson(m, conversationId);
          }).toList();

          final deduplicated = MessageModel.deduplicate(messages);
          final prefs = await SharedPreferences.getInstance();
          final serverPurgedAtStr = response.rawJson['purgedAt'] as String?;
          String? clearedStr = prefs.getString('laju_chat_cleared_at_$conversationId') ??
              prefs.getString('laju_chat_cleared_at_$effectiveConvId');

          if (serverPurgedAtStr != null) {
            final serverPurgedAt = DateTime.tryParse(serverPurgedAtStr);
            final localClearedAt = clearedStr != null ? DateTime.tryParse(clearedStr) : null;

            if (serverPurgedAt != null && (localClearedAt == null || serverPurgedAt.isAfter(localClearedAt))) {
              await LocalDatabase.instance.clearMessages(conversationId);
              if (effectiveConvId != conversationId) {
                await LocalDatabase.instance.clearMessages(effectiveConvId);
              }
              _inMemoryMessages[conversationId] = [];
              if (effectiveConvId != conversationId) {
                _inMemoryMessages[effectiveConvId] = [];
              }
              await prefs.setString('laju_chat_cleared_at_$conversationId', serverPurgedAtStr);
              if (effectiveConvId != conversationId) {
                await prefs.setString('laju_chat_cleared_at_$effectiveConvId', serverPurgedAtStr);
              }
              clearedStr = serverPurgedAtStr;

              final currentList = inMemoryConversations ?? conversationsNotifier.value;
              final idx = currentList.indexWhere((c) => c.id == conversationId || c.id == effectiveConvId);
              if (idx != -1) {
                final old = currentList[idx];
                final updated = old.copyWith(
                  lastMessage: 'Pesan telah dihancurkan',
                  unreadCount: 0,
                );
                currentList[idx] = updated;
                inMemoryConversations = List.from(currentList);
                conversationsNotifier.value = List.from(currentList);
                await LocalDatabase.instance.upsertConversations([updated]);
              }
            }
          }

          List<MessageModel> finalMessages = deduplicated;
          if (clearedStr != null) {
            final clearedAt = DateTime.tryParse(clearedStr);
            if (clearedAt != null) {
              finalMessages = deduplicated.where((m) => m.timestamp.isAfter(clearedAt)).toList();
            }
          }

          final deletedForMe = await LocalDatabase.instance.getDeletedForMeIds();
          final filtered = finalMessages.where((m) => !deletedForMe.contains(m.id)).toList();

          if (effectiveCursor != null) {
            // Delta cursor sync: merge new messages into memory/SQLite without wiping existing history
            if (filtered.isNotEmpty) {
              void mergeIntoMemory(String cid) {
                final existing = List<MessageModel>.from(_inMemoryMessages[cid] ?? const []);
                final byId = <String, int>{};
                for (int i = 0; i < existing.length; i++) {
                  byId[existing[i].id] = i;
                }
                for (final m in filtered) {
                  final idx = byId[m.id];
                  if (idx != null) {
                    existing[idx] = m;
                  } else {
                    existing.add(m);
                  }
                }
                existing.sort((a, b) => a.timestamp.compareTo(b.timestamp));
                _inMemoryMessages[cid] = existing;
              }

              mergeIntoMemory(conversationId);
              if (effectiveConvId != conversationId) {
                mergeIntoMemory(effectiveConvId);
              }
              LocalDatabase.instance.upsertMessages(conversationId, filtered);
              if (effectiveConvId != conversationId) {
                LocalDatabase.instance.upsertMessages(effectiveConvId, filtered);
              }
              for (final m in filtered) {
                if (m.isRecalled) {
                  LocalDatabase.instance.markMessageDeleted(m.id);
                }
              }
            }
            return filtered;
          }

          // Full initial sync: persist to local cache and memory cache
          updateMemoryMessages(conversationId, filtered);
          if (effectiveConvId != conversationId) {
            updateMemoryMessages(effectiveConvId, filtered);
          }
          if (filtered.isNotEmpty) {
            LocalDatabase.instance.upsertMessages(conversationId, filtered);
            if (effectiveConvId != conversationId) {
              LocalDatabase.instance.upsertMessages(effectiveConvId, filtered);
            }
            for (final m in filtered) {
              if (m.isRecalled) {
                LocalDatabase.instance.markMessageDeleted(m.id);
              }
            }
          } else if (serverPurgedAtStr != null) {
            await LocalDatabase.instance.clearMessages(conversationId);
            if (effectiveConvId != conversationId) {
              await LocalDatabase.instance.clearMessages(effectiveConvId);
            }
          }
          return filtered;
        }
      }
    } catch (e) {
      debugPrint('[ConversationService] fetchMessages error: $e');
    }
    return [];
  }

  /// Helper to convert backend JSON into MessageModel
  MessageModel parseMessageFromJson(Map<String, dynamic> m, String conversationId) {
    _recordSequence(conversationId, m['sequence']);
    final currentUserId = ApiClient.instance.userId;
    final isOutgoing = m['senderUserId'] == currentUserId;
    final reactionsRaw = m['reactions'] as List?;
    final reactionsList = reactionsRaw != null
        ? reactionsRaw
            .where((r) => r is Map && r['emoji'] != null)
            .map((r) => r['emoji'] as String)
            .toList()
        : <String>[];

    final rawCiphertext = (m['ciphertext'] ?? '') as String;
    final msgType = (m['messageType'] ?? 'TEXT') as String;

    MessageContentType contentType = MessageContentType.text;
    String contentText = rawCiphertext;
    String? mediaData;
    String? attName;
    String? attSize;
    MessageModel? parsedReplyTo;

    if (rawCiphertext.startsWith('{')) {
      try {
        final parsed = jsonDecode(rawCiphertext);
        if (parsed is Map) {
          if (parsed['replyTo'] is Map) {
            final r = parsed['replyTo'] as Map;
            parsedReplyTo = MessageModel(
              id: (r['id'] ?? '') as String,
              conversationId: conversationId,
              senderName: (r['senderName'] ?? 'Contact') as String,
              content: (r['content'] ?? '') as String,
              attachmentPath: r['attachmentPath'] as String?,
              attachmentName: r['attachmentName'] as String?,
              timestamp: DateTime.now(),
              isOutgoing: false,
              contentType: MessageContentType.values.firstWhere(
                (ct) => ct.name == r['contentType'],
                orElse: () => MessageContentType.text,
              ),
            );
          }

          if (parsed['type'] == 'image') {
            contentType = MessageContentType.attachment;
            mediaData = (parsed['media'] ?? parsed['mediaUrl']) as String?;
            attName = (parsed['fileName'] ?? 'Foto.jpg') as String;
            attSize = (parsed['fileSize'] ?? '') as String;
            contentText = (parsed['caption'] ?? '') as String;
          } else if (parsed['type'] == 'video') {
            contentType = MessageContentType.attachment;
            mediaData = (parsed['media'] ?? parsed['mediaUrl'] ?? parsed['videoUrl']) as String?;
            attName = (parsed['fileName'] ?? 'Video.mp4') as String;
            attSize = (parsed['fileSize'] ?? '') as String;
            contentText = (parsed['caption'] ?? '') as String;
          } else if (parsed['type'] == 'audio') {
            final fn = (parsed['fileName'] ?? 'Voice Note') as String;
            final isAudioFile = fn != 'Voice Note' &&
                (fn.toLowerCase().endsWith('.mp3') ||
                 fn.toLowerCase().endsWith('.wav') ||
                 fn.toLowerCase().endsWith('.m4a') ||
                 fn.toLowerCase().endsWith('.aac') ||
                 fn.toLowerCase().endsWith('.ogg') ||
                 fn.toLowerCase().endsWith('.flac'));
            contentType = isAudioFile ? MessageContentType.attachment : MessageContentType.voiceNote;
            mediaData = parsed['media'] as String?;
            attName = fn;
            attSize = (parsed['duration'] ?? '') as String;
            final cap = (parsed['caption'] ?? '') as String;
            contentText = isAudioFile
                ? cap
                : (attSize.isNotEmpty ? 'Pesan Suara ($attSize)' : 'Pesan Suara');
          } else if (parsed['type'] == 'document') {
            contentType = MessageContentType.attachment;
            mediaData = parsed['media'] as String?;
            attName = (parsed['fileName'] ?? 'Dokumen') as String;
            attSize = (parsed['fileSize'] ?? '') as String;
            contentText = (parsed['caption'] ?? '') as String;
            if (attSize.isEmpty && mediaData != null && mediaData.contains(',')) {
              final b64Part = mediaData.split(',').last;
              final approxBytes = (b64Part.length * 3) ~/ 4;
              if (approxBytes > 0) {
                attSize = approxBytes < 1024 * 1024
                    ? '${(approxBytes / 1024).toStringAsFixed(1)} KB'
                    : '${(approxBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
              }
            }

            if (isImageFile(attName) && mediaData != null && mediaData.startsWith('data:') && !mediaData.startsWith('data:image')) {
              final b64 = mediaData.split(',').last;
              final imgMime = detectMimeType(attName);
              mediaData = 'data:${imgMime.startsWith('image/') ? imgMime : 'image/jpeg'};base64,$b64';
            }
          } else if (parsed['type'] == 'location') {
            contentType = MessageContentType.location;
            attName = (parsed['name'] ?? 'Lokasi') as String;
            attSize = (parsed['address'] ?? '') as String;
            contentText = rawCiphertext;
          } else if (parsed['type'] == 'contact') {
            contentType = MessageContentType.contact;
            attName = (parsed['name'] ?? 'Kontak LAJU') as String;
            attSize = (parsed['username'] ?? '') as String;
            contentText = rawCiphertext;
            if (rawCiphertext.startsWith('{')) {
              try {
                final pContact = jsonDecode(rawCiphertext);
                if (pContact is Map) {
                  attName = (pContact['name'] ?? 'Kontak LAJU') as String;
                  attSize = (pContact['username'] ?? '') as String;
                }
              } catch (_) {}
            }
          } else if (parsed['type'] == 'sticker') {
            contentType = MessageContentType.sticker;
            attName = (parsed['stickerId'] ?? 'cat_thumbs_up') as String;
            mediaData = parsed['assetPath'] as String? ?? parsed['media'] as String?;
            contentText = (parsed['caption'] ?? '') as String;
          } else if (parsed['type'] == 'reply') {
            contentText = (parsed['text'] ?? '') as String;
          } else if (parsed['type'] == 'wallpaper_change') {
            contentType = MessageContentType.systemNotice;
            final wpId = parsed['wallpaperId'] as String? ?? 'none';
            final wpName = (parsed['wallpaperName'] ?? (wpId == 'none' ? 'Default Polos' : wpId)) as String;
            final senderName = isOutgoing ? 'Anda' : (m['senderUser']?['username'] ?? 'Kontak');
            contentText = wpId == 'none'
                ? '$senderName menyetel wallpaper obrolan ke default'
                : '$senderName mengubah wallpaper obrolan menjadi "$wpName"';
            ChatAppearanceController.instance.syncRemoteChatWallpaper(conversationId, wpId);
          }
        }
      } catch (_) {}
    }

    if (mediaData == null && contentType != MessageContentType.location && contentType != MessageContentType.sticker) {
      if (msgType == 'STICKER') {
        contentType = MessageContentType.sticker;
        attName = rawCiphertext;
      } else if (msgType == 'IMAGE' || rawCiphertext.startsWith('data:image')) {
        contentType = MessageContentType.attachment;
        mediaData = rawCiphertext;
        attName = 'Foto.jpg';
        contentText = '';
      } else if (msgType == 'AUDIO' || rawCiphertext.startsWith('data:audio')) {
        contentType = MessageContentType.voiceNote;
        mediaData = rawCiphertext;
        attName = 'Voice Note';
        contentText = 'Pesan Suara';
        attSize = '0:00';
      } else if (msgType == 'VIDEO' || rawCiphertext.contains('"type":"video"') || rawCiphertext.contains('"type": "video"')) {
        contentType = MessageContentType.attachment;
        if (rawCiphertext.startsWith('{')) {
          try {
            final parsed = jsonDecode(rawCiphertext);
            if (parsed is Map) {
              mediaData = (parsed['media'] ?? parsed['mediaUrl'] ?? parsed['videoUrl']) as String?;
              attName = (parsed['fileName'] ?? 'Video.mp4') as String;
              contentText = (parsed['caption'] ?? '') as String;
            }
          } catch (_) {}
        }
        if (mediaData == null && rawCiphertext.startsWith('http')) {
          mediaData = rawCiphertext;
          attName = 'Video.mp4';
        }
      } else if (rawCiphertext.contains('"type":"status_forward"') || rawCiphertext.contains('"type": "status_forward"')) {
        contentType = MessageContentType.attachment;
        contentText = rawCiphertext;
        try {
          final parsed = jsonDecode(rawCiphertext);
          if (parsed is Map) {
            mediaData = (parsed['mediaUrl'] ?? parsed['media'] ?? parsed['thumbnailUrl']) as String?;
            attName = parsed['statusType'] == 'video' ? 'status_video.mp4' : 'status_photo.jpg';
          }
        } catch (_) {}
      } else if (msgType == 'DOCUMENT' || rawCiphertext.startsWith('data:') || rawCiphertext.startsWith('Dokumen')) {
        contentType = MessageContentType.attachment;
        mediaData = rawCiphertext.startsWith('data:') ? rawCiphertext : null;
        attName = 'Dokumen';
      } else if (rawCiphertext.contains('"type":"call_log"') || rawCiphertext.contains('"type": "call_log"')) {
        contentType = MessageContentType.callLog;
        contentText = rawCiphertext;
      } else if (msgType == 'LOCATION' || rawCiphertext.contains('"type":"location"') || rawCiphertext.contains('"type": "location"')) {
        contentType = MessageContentType.location;
        contentText = rawCiphertext;
      } else if (msgType == 'CONTACT' || rawCiphertext.contains('"type":"contact"') || rawCiphertext.contains('"type": "contact"')) {
        contentType = MessageContentType.contact;
        contentText = rawCiphertext;
        if (rawCiphertext.startsWith('{')) {
          try {
            final parsed = jsonDecode(rawCiphertext);
            if (parsed is Map) {
              attName = (parsed['name'] ?? 'Kontak LAJU') as String;
              attSize = (parsed['username'] ?? '') as String;
            }
          } catch (_) {}
        }
      } else if (msgType == 'ATTACHMENT') {
        if (rawCiphertext.contains('"type":"contact"') || rawCiphertext.contains('"type": "contact"')) {
          contentType = MessageContentType.contact;
          contentText = rawCiphertext;
          if (rawCiphertext.startsWith('{')) {
            try {
              final parsed = jsonDecode(rawCiphertext);
              if (parsed is Map) {
                attName = (parsed['name'] ?? 'Kontak LAJU') as String;
                attSize = (parsed['username'] ?? '') as String;
              }
            } catch (_) {}
          }
        } else if (rawCiphertext.startsWith('{')) {
          try {
            final parsed = jsonDecode(rawCiphertext);
            if (parsed is Map) {
              mediaData = parsed['media'] as String?;
              attName = (parsed['fileName'] ?? 'Dokumen') as String;
              attSize = (parsed['fileSize'] ?? '') as String;
              contentText = (parsed['caption'] ?? '') as String;
            } else {
              contentText = '';
            }
          } catch (_) {
            contentText = '';
          }
        } else if (rawCiphertext.startsWith('data:')) {
          mediaData = rawCiphertext;
          attName = 'Dokumen';
          contentText = '';
        } else {
          contentText = rawCiphertext;
        }
      }
    }

    final isDeletedState = m['state'] == 'DELETED' || rawCiphertext == '__DELETED_FOR_EVERYONE__';

    MessageDeliveryStatus deliveryStatus = MessageDeliveryStatus.delivered;
    final mState = m['state'] as String?;
    final deliveries = m['deliveries'] as List?;
    if (mState == 'READ') {
      deliveryStatus = MessageDeliveryStatus.read;
    } else if (deliveries != null && deliveries.isNotEmpty) {
      final hasRead = deliveries.any((d) => d is Map && d['status'] == 'READ');
      if (hasRead) {
        deliveryStatus = MessageDeliveryStatus.read;
      }
    }

    return MessageModel(
      id: m['id'] ?? '',
      clientMessageId: m['clientMessageId'] as String?,
      conversationId: conversationId,
      senderName: isOutgoing ? 'You' : (m['senderUser']?['username'] ?? 'Contact'),
      senderUserId: m['senderUserId'] as String?,
      content: isDeletedState ? '__DELETED_FOR_EVERYONE__' : contentText,
      attachmentPath: isDeletedState ? null : mediaData,
      attachmentName: isDeletedState ? null : attName,
      attachmentSize: isDeletedState ? null : attSize,
      contentType: isDeletedState ? MessageContentType.text : contentType,
      timestamp: DateHelper.parseUtc(m['createdAt']),
      isOutgoing: isOutgoing,
      status: deliveryStatus,
      replyTo: isDeletedState ? null : parsedReplyTo,
      reactions: isDeletedState ? const [] : reactionsList,
      isDeleted: isDeletedState,
      expiresAt: m['expiresAt'] != null ? DateTime.tryParse(m['expiresAt'].toString()) : null,
    );
  }

  /// Send message to conversation (supports text, images, audio voice notes, documents, and replies)
  Future<MessageModel?> sendMessage({
    required String conversationId,
    required String text,
    String? clientMessageId,
    String? messageType, // 'TEXT', 'IMAGE', 'AUDIO', 'DOCUMENT', 'LOCATION'
    String? attachmentPath,
    String? attachmentName,
    String? attachmentSize,
    MessageModel? replyTo,
  }) async {
    final id = clientMessageId ?? 'msg-${DateTime.now().millisecondsSinceEpoch}';
    final type = messageType ?? 'TEXT';
    String payloadCiphertext = text;

    Map<String, dynamic>? replyToMap;
    if (replyTo != null) {
      replyToMap = {
        'id': replyTo.id,
        'senderName': replyTo.senderName,
        'content': replyTo.displaySnippet,
        'contentType': replyTo.contentType.name,
        if (replyTo.attachmentPath != null) 'attachmentPath': replyTo.attachmentPath,
        if (replyTo.attachmentName != null) 'attachmentName': replyTo.attachmentName,
      };
    }

    // Convert local media files to base64 data URI for instant cross-device transfer
    if (type == 'STICKER') {
      payloadCiphertext = jsonEncode({
        'type': 'sticker',
        'stickerId': attachmentName ?? text,
        'assetPath': attachmentPath,
        'caption': text.trim(),
        if (replyToMap != null) 'replyTo': replyToMap,
      });
    } else if (type == 'STATUS' || payloadCiphertext.contains('"type":"status_forward"') || payloadCiphertext.contains('"type": "status_forward"')) {
      // Status forward payload is already encoded JSON
      if (replyToMap != null) {
        try {
          final parsed = jsonDecode(payloadCiphertext);
          if (parsed is Map<String, dynamic>) {
            parsed['replyTo'] = replyToMap;
            payloadCiphertext = jsonEncode(parsed);
          }
        } catch (_) {}
      }
    } else if (attachmentPath != null && (type == 'IMAGE' || type == 'VIDEO' || type == 'AUDIO' || type == 'DOCUMENT')) {
      try {
        String effectivePath = attachmentPath;
        final detectedMime = detectMimeType(effectivePath, fileName: attachmentName);
        final isImg = type == 'IMAGE' || isImageFile(attachmentName ?? '') || isImageFile(effectivePath) || detectedMime.startsWith('image/');
        final isVid = type == 'VIDEO' || (attachmentName ?? '').toLowerCase().endsWith('.mp4') || effectivePath.toLowerCase().endsWith('.mp4') || detectedMime.startsWith('video/');

        if (type == 'IMAGE') {
          effectivePath = await DeviceMediaService.compressImage(attachmentPath);
        }
        final file = File(effectivePath);
        if (await file.exists()) {
          final mime = isImg
              ? (detectedMime.startsWith('image/') ? detectedMime : 'image/jpeg')
              : (isVid
                  ? (detectedMime.startsWith('video/') ? detectedMime : 'video/mp4')
                  : (type == 'AUDIO'
                      ? (detectedMime.startsWith('audio/') ? detectedMime : 'audio/m4a')
                      : (detectedMime.isNotEmpty ? detectedMime : 'application/octet-stream')));

          final fallbackName = isImg
              ? 'Foto.jpg'
              : (isVid ? 'Video.mp4' : (type == 'AUDIO' ? 'voice_note.m4a' : 'Dokumen'));
          final uploadName = (attachmentName != null && attachmentName.trim().isNotEmpty)
              ? attachmentName.trim()
              : fallbackName;

          final fileLen = await file.length();
          final computedSize = (attachmentSize != null && attachmentSize.trim().isNotEmpty)
              ? attachmentSize.trim()
              : (fileLen < 1024 * 1024
                  ? '${(fileLen / 1024).toStringAsFixed(1)} KB'
                  : '${(fileLen / (1024 * 1024)).toStringAsFixed(1)} MB');

          // Primary path: stream multipart directly to SeaweedFS via /attachments/media
          // so PostgreSQL, Redis Pub/Sub, and V8 heap only carry lightweight metadata.
          String? mediaRef;
          String? blobId;
          // Encrypt media client-side with AES-256-GCM before uploading to SeaweedFS
          // so storage servers never see plaintext photos/videos/audio/documents.
          File fileToUpload = file;
          File? tempEncryptedFile;
          String effectiveUploadName = uploadName;
          String effectiveUploadMime = mime;
          String? mediaEncKey;
          String? mediaEncNonce;

          if (LajuE2eeService.instance.isReady && fileLen <= 30 * 1024 * 1024) {
            try {
              final plainBytes = await file.readAsBytes();
              final encMedia = await LajuE2eeService.instance.encryptMediaBytes(plainBytes);
              final tmpDir = Directory.systemTemp;
              tempEncryptedFile = File(
                '${tmpDir.path}/laju_enc_${DateTime.now().microsecondsSinceEpoch}.enc',
              );
              await tempEncryptedFile.writeAsBytes(encMedia.encryptedBytes, flush: true);
              fileToUpload = tempEncryptedFile;
              effectiveUploadName = 'media_${DateTime.now().millisecondsSinceEpoch}.bin';
              effectiveUploadMime = 'application/octet-stream';
              mediaEncKey = encMedia.keyBase64;
              mediaEncNonce = encMedia.nonceBase64;
            } catch (e) {
              debugPrint('[E2EE] Media client-side encryption fallback: $e');
            }
          }

          late final ApiResponse uploadRes;
          try {
            uploadRes = await ApiClient.instance.postMultipartFile(
              ApiEndpoints.attachmentMedia,
              file: fileToUpload,
              fieldName: 'file',
              filename: effectiveUploadName,
              mimeType: effectiveUploadMime,
              fields: {
                'filename': effectiveUploadName,
                'mimeType': effectiveUploadMime,
              },
            );
          } finally {
            if (tempEncryptedFile != null) {
              tempEncryptedFile.delete().catchError((_) => tempEncryptedFile!);
            }
          }

          if (uploadRes.isSuccess && uploadRes.rawJson is Map) {
            final resMap = uploadRes.rawJson as Map;
            mediaRef = resMap['url']?.toString();
            blobId = resMap['blobId']?.toString();
          } else if (uploadRes.statusCode == 404 && fileLen <= 512 * 1024) {
            // Legacy fallback ONLY if server doesn't support /attachments/media yet and file <= 512 KB
            final bytes = await file.readAsBytes();
            mediaRef = 'data:$mime;base64,${base64Encode(bytes)}';
            mediaEncKey = null;
            mediaEncNonce = null;
          } else {
            debugPrint('[ConversationService] Multipart media upload failed (${uploadRes.statusCode}): ${uploadRes.errorMessage}');
            return null;
          }

          if (mediaRef == null || mediaRef.isEmpty) {
            return null;
          }

          final encFields = <String, dynamic>{
            if (mediaEncKey != null) 'encKey': mediaEncKey,
            if (mediaEncNonce != null) 'encNonce': mediaEncNonce,
          };

          if (isImg) {
            payloadCiphertext = jsonEncode({
              'type': 'image',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'fileName': attachmentName ?? 'Foto.jpg',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else if (isVid) {
            payloadCiphertext = jsonEncode({
              'type': 'video',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'fileName': attachmentName ?? 'Video.mp4',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else if (type == 'AUDIO') {
            payloadCiphertext = jsonEncode({
              'type': 'audio',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'duration': attachmentSize ?? '0:00',
              'fileName': attachmentName ?? 'Voice Note',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else {
            payloadCiphertext = jsonEncode({
              'type': 'document',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'fileName': attachmentName ?? 'Dokumen',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          }
        } else if (effectivePath.startsWith('http://') ||
            effectivePath.startsWith('https://') ||
            effectivePath.startsWith('/attachments/') ||
            effectivePath.startsWith('admin/media')) {
          if (isVid) {
            payloadCiphertext = jsonEncode({
              'type': 'video',
              'media': effectivePath,
              'fileName': attachmentName ?? 'Video.mp4',
              'fileSize': attachmentSize ?? '',
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else if (isImg) {
            payloadCiphertext = jsonEncode({
              'type': 'image',
              'media': effectivePath,
              'fileName': attachmentName ?? 'Foto.jpg',
              'fileSize': attachmentSize ?? '',
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          }
        }
      } catch (_) {}
    } else if (replyToMap != null) {
      if (type == 'LOCATION' || payloadCiphertext.startsWith('{')) {
        try {
          final parsed = jsonDecode(payloadCiphertext);
          if (parsed is Map) {
            parsed['replyTo'] = replyToMap;
            payloadCiphertext = jsonEncode(parsed);
          }
        } catch (_) {
          payloadCiphertext = jsonEncode({
            'type': 'reply',
            'text': text,
            'replyTo': replyToMap,
          });
        }
      } else {
        payloadCiphertext = jsonEncode({
          'type': 'reply',
          'text': text,
          'replyTo': replyToMap,
        });
      }
    }

    try {
      final backendMessageType = (type == 'IMAGE' || type == 'VIDEO' || type == 'STATUS' || type == 'AUDIO' || type == 'DOCUMENT' || type == 'ATTACHMENT' || type == 'STICKER' || type == 'CONTACT')
          ? 'ATTACHMENT'
          : (type == 'LOCATION' ? 'LOCATION' : 'TEXT');

      String effectiveConvId = _tempToRealConvMap[conversationId] ?? conversationId;
      if (effectiveConvId.startsWith('conv-')) {
        final targetUserId = effectiveConvId.substring(5).trim();
        final resolvedId = await createPersonalConversation(targetUserId);
        if (resolvedId != null && resolvedId.isNotEmpty) {
          effectiveConvId = resolvedId;
        }
      }

      final convList = inMemoryConversations ?? conversationsNotifier.value;
      final convMatch = convList.where((c) => c.id == effectiveConvId || c.id == conversationId).toList();
      final effectiveDisappearingSeconds = (convMatch.isNotEmpty && convMatch.first.disappearingSeconds != null)
          ? convMatch.first.disappearingSeconds
          : PrivacyController.instance.disappearingSeconds;

      // Encrypt message envelope with X25519 + HKDF-SHA256 + AES-256-GCM before transmitting
      final encryptedPayload = await _encryptPayloadForConversation(
        effectiveConvId,
        payloadCiphertext,
      );

      final response = await ApiClient.instance.post(
        ApiEndpoints.conversationMessages(effectiveConvId),
        body: {
          'clientMessageId': id,
          'ciphertext': encryptedPayload.ciphertext,
          'nonce': encryptedPayload.nonce,
          'messageType': backendMessageType,
          if (effectiveDisappearingSeconds != null && effectiveDisappearingSeconds > 0)
            'expiresInSeconds': effectiveDisappearingSeconds,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final m = response.rawJson;
        final confirmedId = m['id'] ?? id;
        final realConvId = (m['conversationId'] as String?) ?? effectiveConvId;
        _tempToRealConvMap[conversationId] = realConvId;
        _tempToRealConvMap[effectiveConvId] = realConvId;

        final confirmedMsg = MessageModel(
          id: confirmedId,
          clientMessageId: id,
          conversationId: realConvId,
          senderName: 'You',
          content: text.trim(),
          attachmentPath: attachmentPath,
          attachmentName: attachmentName,
          attachmentSize: attachmentSize,
          replyTo: replyTo,
          contentType: type == 'STICKER'
              ? MessageContentType.sticker
              : (type == 'AUDIO'
                  ? MessageContentType.voiceNote
                  : (type == 'IMAGE' || type == 'DOCUMENT' || type == 'VIDEO' || type == 'STATUS'
                      ? MessageContentType.attachment
                      : (type == 'LOCATION'
                          ? MessageContentType.location
                          : (type == 'CONTACT' ? MessageContentType.contact : MessageContentType.text)))),
          timestamp: DateTime.now(),
          isOutgoing: true,
          status: MessageDeliveryStatus.sent,
          isDisappearing: effectiveDisappearingSeconds != null && effectiveDisappearingSeconds > 0,
          remainingSeconds: effectiveDisappearingSeconds,
        );

        // Replace optimistic message in SQLite and update status
        await LocalDatabase.instance.replaceOptimisticMessage(id, confirmedMsg);

        // Update in-memory messages if present
        for (final cid in [conversationId, effectiveConvId, realConvId]) {
          final currentMemory = _inMemoryMessages[cid];
          if (currentMemory != null) {
            final updatedMemory = List<MessageModel>.from(currentMemory);
            final idx = updatedMemory.indexWhere((msg) => msg.id == id || msg.clientMessageId == id);
            if (idx != -1) {
              updatedMemory[idx] = confirmedMsg;
            } else {
              updatedMemory.add(confirmedMsg);
            }
            _inMemoryMessages[cid] = MessageModel.deduplicate(updatedMemory);
          }
        }

        // Record network usage
        final isMedia = type == 'IMAGE' || type == 'AUDIO' || type == 'DOCUMENT' || type == 'ATTACHMENT' || type == 'STICKER';
        DataStorageController.instance.recordMessageSent(
          bytes: payloadCiphertext.length,
          isMedia: isMedia,
        );

        // Update conversation snippet in memory, re-sort list, and notify UI listeners
        _updateConversationSnippet(realConvId, confirmedMsg);

        return confirmedMsg;
      }
    } catch (e) {
      debugPrint('[ConversationService] sendMessage error: $e');
      LocalDatabase.instance.updateMessageStatus(id, MessageDeliveryStatus.failed);
    }

    final failedMsg = MessageModel(
      id: id,
      clientMessageId: id,
      conversationId: conversationId,
      senderName: 'You',
      content: text,
      attachmentPath: attachmentPath,
      attachmentName: attachmentName,
      attachmentSize: attachmentSize,
      replyTo: replyTo,
      contentType: type == 'STICKER'
          ? MessageContentType.sticker
          : (type == 'AUDIO'
              ? MessageContentType.voiceNote
              : (type == 'IMAGE' || type == 'DOCUMENT'
                  ? MessageContentType.attachment
                  : (type == 'LOCATION'
                      ? MessageContentType.location
                      : (type == 'CONTACT' ? MessageContentType.contact : MessageContentType.text)))),
      timestamp: DateTime.now(),
      isOutgoing: true,
      status: MessageDeliveryStatus.failed,
    );
    _updateConversationSnippet(conversationId, failedMsg);
    return failedMsg;
  }

  static bool _isTempMessageId(String id) {
    return id.startsWith('msg-') ||
        id.startsWith('img-') ||
        id.startsWith('doc-') ||
        id.startsWith('aud-') ||
        id.startsWith('voice-') ||
        id.startsWith('loc-') ||
        id.startsWith('stk-');
  }

  /// Mark a single message as read on backend (Read Receipts / Blue Ticks)
  Future<void> markMessageRead(String messageId) async {
    if (!PrivacyController.instance.readReceipts) {
      return; // Privacy: Read receipts disabled by user
    }
    if (messageId.isEmpty || _isTempMessageId(messageId) || _markedReadMessageIds.contains(messageId)) {
      return;
    }
    if (_markedReadMessageIds.length >= _maxSeenMessageIds) {
      _markedReadMessageIds.remove(_markedReadMessageIds.first);
    }
    _markedReadMessageIds.add(messageId);
    try {
      await ApiClient.instance.post(ApiEndpoints.messageRead(messageId));
    } catch (_) {
      _markedReadMessageIds.remove(messageId);
    }
  }

  /// Mark multiple incoming messages as read in a single batched HTTP request
  /// (eliminates N+1 POST /messages/:id/read floods when opening a chat with many unread messages).
  Future<void> markMessagesReadBatch(String conversationId, List<String> messageIds) async {
    if (!PrivacyController.instance.readReceipts) {
      return;
    }
    final resolvedConvId = resolveConversationId(conversationId);
    if (resolvedConvId.isEmpty || resolvedConvId.startsWith('conv-')) {
      return;
    }

    final pending = <String>[];
    for (final id in messageIds) {
      if (id.isEmpty || _isTempMessageId(id) || _markedReadMessageIds.contains(id)) {
        continue;
      }
      if (_markedReadMessageIds.length >= _maxSeenMessageIds) {
        _markedReadMessageIds.remove(_markedReadMessageIds.first);
      }
      _markedReadMessageIds.add(id);
      pending.add(id);
      if (pending.length >= 100) break;
    }
    if (pending.isEmpty) return;

    try {
      final res = await ApiClient.instance.post(
        ApiEndpoints.messagesReadBatch,
        body: {
          'conversationId': resolvedConvId,
          'messageIds': pending,
        },
      );
      if (res.statusCode == 404) {
        // Legacy server fallback: mark only the latest 5 messages to avoid rate-limit storm
        final tail = pending.length > 5 ? pending.sublist(pending.length - 5) : pending;
        for (final id in tail) {
          await ApiClient.instance.post(ApiEndpoints.messageRead(id));
        }
      } else if (!res.isSuccess) {
        for (final id in pending) {
          _markedReadMessageIds.remove(id);
        }
      }
    } catch (_) {
      for (final id in pending) {
        _markedReadMessageIds.remove(id);
      }
    }
  }

  /// Update disappearing messages timer for a specific conversation (local + backend sync)
  Future<void> updateConversationDisappearingTimer(String conversationId, int? seconds) async {
    final list = List<ConversationModel>.from(inMemoryConversations ?? conversationsNotifier.value);
    final idx = list.indexWhere((c) => c.id == conversationId);
    if (idx != -1) {
      final updated = list[idx].copyWith(
        disappearingSeconds: seconds,
        hasDisappearingMessages: seconds != null && seconds > 0,
      );
      list[idx] = updated;
      inMemoryConversations = list;
      conversationsNotifier.value = List.unmodifiable(list);
      await LocalDatabase.instance.upsertConversations([updated]);
    }
    if (!conversationId.startsWith('conv-')) {
      try {
        await ApiClient.instance.patch(
          ApiEndpoints.conversationById(conversationId),
          body: {'disappearingSeconds': seconds ?? 0},
        );
      } catch (e) {
        debugPrint('[ConversationService] updateConversationDisappearingTimer sync error: $e');
      }
    }
  }

  /// Broadcast chat wallpaper change to all participants in conversation
  Future<void> sendWallpaperChange({
    required String conversationId,
    required String wallpaperId,
    String? wallpaperName,
  }) async {
    final wpName = wallpaperName ?? (wallpaperId == 'none' ? 'Default Polos' : wallpaperId);
    final payload = jsonEncode({
      'type': 'wallpaper_change',
      'wallpaperId': wallpaperId,
      'wallpaperName': wpName,
    });

    final msgId = 'wp-${DateTime.now().millisecondsSinceEpoch}';
    final sent = await sendMessage(
      conversationId: conversationId,
      text: payload,
      clientMessageId: msgId,
      messageType: 'TEXT',
    );

    final noticeText = wallpaperId == 'none'
        ? 'Anda menyetel wallpaper obrolan ke default'
        : 'Anda mengubah wallpaper obrolan menjadi "$wpName"';

    final systemMsg = (sent != null)
        ? sent.copyWith(
            contentType: MessageContentType.systemNotice,
            content: noticeText,
          )
        : MessageModel(
            id: msgId,
            clientMessageId: msgId,
            conversationId: conversationId,
            senderName: 'You',
            content: noticeText,
            timestamp: DateTime.now(),
            isOutgoing: true,
            contentType: MessageContentType.systemNotice,
            status: MessageDeliveryStatus.sent,
          );

    await LocalDatabase.instance.insertSentMessage(systemMsg);

    final mem = _inMemoryMessages[conversationId];
    if (mem != null) {
      mem.add(systemMsg);
      _inMemoryMessages[conversationId] = mem;
    }
  }

  /// Recall a message for everyone (only permitted if <= 30 minutes old)
  Future<bool> recallMessage(String messageId, [String? conversationId]) async {
    try {
      final response = await ApiClient.instance.delete(
        ApiEndpoints.messageById(messageId),
      );
      if (response.isSuccess) {
        await LocalDatabase.instance.markMessageDeleted(messageId);
        void updateMemList(String cid) {
          if (_inMemoryMessages.containsKey(cid)) {
            final list = _inMemoryMessages[cid]!;
            final idx = list.indexWhere((m) => m.id == messageId || (m.clientMessageId != null && m.clientMessageId == messageId));
            if (idx != -1) {
              list[idx] = list[idx].copyWith(
                content: '__DELETED_FOR_EVERYONE__',
                isDeleted: true,
                attachmentName: null,
                attachmentSize: null,
                attachmentPath: null,
              );
            }
          }
        }
        if (conversationId != null) {
          updateMemList(conversationId);
          final mapped = _tempToRealConvMap[conversationId];
          if (mapped != null) updateMemList(mapped);
          _tempToRealConvMap.forEach((k, v) {
            if (v == conversationId) updateMemList(k);
          });
        }
        return true;
      } else {
        final err = response.errorMessage ?? 'Gagal menarik pesan';
        debugPrint('[ConversationService] recallMessage failed: ${response.statusCode} $err');
        return false;
      }
    } catch (e) {
      debugPrint('[ConversationService] recallMessage error: $e');
      return false;
    }
  }

  /// Delete a message for current user only (persisted both locally and on backend)
  Future<void> deleteMessageForMe(String messageId, [String? conversationId]) async {
    await LocalDatabase.instance.deleteMessageForMe(messageId);
    if (conversationId != null && _inMemoryMessages.containsKey(conversationId)) {
      _inMemoryMessages[conversationId]!.removeWhere((m) => m.id == messageId);
    }
    if (!messageId.startsWith('msg-') && !messageId.startsWith('img-') && !messageId.startsWith('doc-')) {
      try {
        await ApiClient.instance.post(ApiEndpoints.messageDeleteForMe(messageId));
      } catch (_) {}
    }
  }

  /// Delete a message locally (delegates to deleteMessageForMe)
  Future<bool> deleteMessage(String messageId, [String? conversationId]) async {
    await deleteMessageForMe(messageId, conversationId);
    return true;
  }

  /// Edit an existing message (encrypting updated content with E2EE when conversation context is available)
  Future<bool> editMessage(String messageId, String newText, {String? conversationId}) async {
    try {
      String? targetConvId = conversationId;
      if (targetConvId == null) {
        for (final entry in _inMemoryMessages.entries) {
          if (entry.value.any((m) => m.id == messageId)) {
            targetConvId = entry.key;
            break;
          }
        }
      }
      String wireCiphertext = newText;
      if (targetConvId != null) {
        final enc = await _encryptPayloadForConversation(targetConvId, newText);
        wireCiphertext = enc.ciphertext;
      }

      final response = await ApiClient.instance.patch(
        ApiEndpoints.messageById(messageId),
        body: {'ciphertext': wireCiphertext},
      );
      await LocalDatabase.instance.updateMessageContent(messageId, newText);
      return response.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] editMessage error: $e');
      await LocalDatabase.instance.updateMessageContent(messageId, newText);
      return false;
    }
  }

  /// Delete an entire conversation
  Future<bool> deleteConversation(String conversationId) async {
    try {
      final response = await ApiClient.instance.delete(
        ApiEndpoints.conversationById(conversationId),
      );
      await LocalDatabase.instance.deleteConversation(conversationId);
      return response.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] deleteConversation error: $e');
      await LocalDatabase.instance.deleteConversation(conversationId);
      return false;
    }
  }

  /// Toggle a reaction on a message
  Future<bool> toggleReaction(String messageId, String emoji, bool isAdding) async {
    try {
      if (isAdding) {
        final response = await ApiClient.instance.post(
          ApiEndpoints.messageReactions(messageId),
          body: {'emoji': emoji},
        );
        return response.isSuccess;
      } else {
        final response = await ApiClient.instance.delete(
          ApiEndpoints.messageReactionDelete(messageId, Uri.encodeComponent(emoji)),
        );
        return response.isSuccess;
      }
    } catch (e) {
      debugPrint('[ConversationService] toggleReaction error: $e');
      return false;
    }
  }

  /// Clear all messages of a conversation locally on this device
  /// Clear conversation messages for current user only (persisted on server & local)
  Future<void> clearChatForMe(String conversationId) async {
    final effectiveConvId = _tempToRealConvMap[conversationId] ?? conversationId;

    // 1. Clear locally first for instant UI response
    _inMemoryMessages[conversationId] = [];
    if (effectiveConvId != conversationId) {
      _inMemoryMessages[effectiveConvId] = [];
    }
    await LocalDatabase.instance.clearMessages(conversationId);
    if (effectiveConvId != conversationId) {
      await LocalDatabase.instance.clearMessages(effectiveConvId);
    }

    final nowIso = DateTime.now().toIso8601String();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('laju_chat_cleared_at_$conversationId', nowIso);
    if (effectiveConvId != conversationId) {
      await prefs.setString('laju_chat_cleared_at_$effectiveConvId', nowIso);
    }

    final currentList = inMemoryConversations ?? conversationsNotifier.value;
    final idx = currentList.indexWhere((c) => c.id == conversationId || c.id == effectiveConvId);
    if (idx != -1) {
      final old = currentList[idx];
      final updated = old.copyWith(
        lastMessage: '',
        unreadCount: 0,
      );
      currentList[idx] = updated;
      inMemoryConversations = List.from(currentList);
      conversationsNotifier.value = List.from(currentList);
      await LocalDatabase.instance.upsertConversations([updated]);
    }

    _realtimePurgedController.add(conversationId);
    if (effectiveConvId != conversationId) {
      _realtimePurgedController.add(effectiveConvId);
    }

    // 2. Call backend to persist clearedAt in Postgres
    try {
      await ApiClient.instance.post(
        ApiEndpoints.conversationClearForMe(effectiveConvId),
      );
    } catch (e) {
      debugPrint('[ConversationService] clearChatForMe backend error: $e');
    }
  }

  /// Permanently clear conversation messages for all members (owner/admin)
  Future<void> clearChatForAll(String conversationId) async {
    final effectiveConvId = _tempToRealConvMap[conversationId] ?? conversationId;

    _inMemoryMessages[conversationId] = [];
    if (effectiveConvId != conversationId) {
      _inMemoryMessages[effectiveConvId] = [];
    }
    await LocalDatabase.instance.clearMessages(conversationId);
    if (effectiveConvId != conversationId) {
      await LocalDatabase.instance.clearMessages(effectiveConvId);
    }

    final nowIso = DateTime.now().toIso8601String();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('laju_chat_cleared_at_$conversationId', nowIso);
    if (effectiveConvId != conversationId) {
      await prefs.setString('laju_chat_cleared_at_$effectiveConvId', nowIso);
    }

    final currentList = inMemoryConversations ?? conversationsNotifier.value;
    final idx = currentList.indexWhere((c) => c.id == conversationId || c.id == effectiveConvId);
    if (idx != -1) {
      final old = currentList[idx];
      final updated = old.copyWith(
        lastMessage: '',
        unreadCount: 0,
      );
      currentList[idx] = updated;
      inMemoryConversations = List.from(currentList);
      conversationsNotifier.value = List.from(currentList);
      await LocalDatabase.instance.upsertConversations([updated]);
    }

    _realtimePurgedController.add(conversationId);
    if (effectiveConvId != conversationId) {
      _realtimePurgedController.add(effectiveConvId);
    }

    try {
      await ApiClient.instance.post(
        ApiEndpoints.conversationClearAll(effectiveConvId),
      );
    } catch (e) {
      debugPrint('[ConversationService] clearChatForAll backend error: $e');
    }
  }

  /// Builds & encrypts an outgoing message payload (including SeaweedFS upload & AES-256-GCM encryption
  /// for images, videos, documents, audio, stickers, locations, contacts, and replies).
  Future<({
    String effectiveConvId,
    String backendMessageType,
    EncryptedPayloadResult encryptedPayload,
    int? disappearingSeconds,
  })?> _prepareOutgoingEnvelope({
    required String conversationId,
    required String text,
    required String type,
    String? attachmentPath,
    String? attachmentName,
    String? attachmentSize,
    MessageModel? replyTo,
  }) async {
    String payloadCiphertext = text;

    Map<String, dynamic>? replyToMap;
    if (replyTo != null) {
      replyToMap = {
        'id': replyTo.id,
        'senderName': replyTo.senderName,
        'content': replyTo.displaySnippet,
        'contentType': replyTo.contentType.name,
        if (replyTo.attachmentPath != null) 'attachmentPath': replyTo.attachmentPath,
        if (replyTo.attachmentName != null) 'attachmentName': replyTo.attachmentName,
      };
    }

    if (type == 'STICKER') {
      payloadCiphertext = jsonEncode({
        'type': 'sticker',
        'stickerId': attachmentName ?? text,
        'assetPath': attachmentPath,
        'caption': text.trim(),
        if (replyToMap != null) 'replyTo': replyToMap,
      });
    } else if (type == 'STATUS' ||
        payloadCiphertext.contains('"type":"status_forward"') ||
        payloadCiphertext.contains('"type": "status_forward"')) {
      if (replyToMap != null) {
        try {
          final parsed = jsonDecode(payloadCiphertext);
          if (parsed is Map<String, dynamic>) {
            parsed['replyTo'] = replyToMap;
            payloadCiphertext = jsonEncode(parsed);
          }
        } catch (_) {}
      }
    } else if (attachmentPath != null &&
        (type == 'IMAGE' || type == 'VIDEO' || type == 'AUDIO' || type == 'DOCUMENT')) {
      try {
        String effectivePath = attachmentPath;
        final detectedMime = detectMimeType(effectivePath, fileName: attachmentName);
        final isImg = type == 'IMAGE' ||
            isImageFile(attachmentName ?? '') ||
            isImageFile(effectivePath) ||
            detectedMime.startsWith('image/');
        final isVid = type == 'VIDEO' ||
            (attachmentName ?? '').toLowerCase().endsWith('.mp4') ||
            effectivePath.toLowerCase().endsWith('.mp4') ||
            detectedMime.startsWith('video/');

        if (type == 'IMAGE') {
          effectivePath = await DeviceMediaService.compressImage(attachmentPath);
        }
        final file = File(effectivePath);
        if (await file.exists()) {
          final mime = isImg
              ? (detectedMime.startsWith('image/') ? detectedMime : 'image/jpeg')
              : (isVid
                  ? (detectedMime.startsWith('video/') ? detectedMime : 'video/mp4')
                  : (type == 'AUDIO'
                      ? (detectedMime.startsWith('audio/') ? detectedMime : 'audio/m4a')
                      : (detectedMime.isNotEmpty ? detectedMime : 'application/octet-stream')));

          final fallbackName = isImg
              ? 'Foto.jpg'
              : (isVid ? 'Video.mp4' : (type == 'AUDIO' ? 'voice_note.m4a' : 'Dokumen'));
          final uploadName = (attachmentName != null && attachmentName.trim().isNotEmpty)
              ? attachmentName.trim()
              : fallbackName;

          final fileLen = await file.length();
          final computedSize = (attachmentSize != null && attachmentSize.trim().isNotEmpty)
              ? attachmentSize.trim()
              : (fileLen < 1024 * 1024
                  ? '${(fileLen / 1024).toStringAsFixed(1)} KB'
                  : '${(fileLen / (1024 * 1024)).toStringAsFixed(1)} MB');

          String? mediaRef;
          String? blobId;
          File fileToUpload = file;
          File? tempEncryptedFile;
          String effectiveUploadName = uploadName;
          String effectiveUploadMime = mime;
          String? mediaEncKey;
          String? mediaEncNonce;

          if (LajuE2eeService.instance.isReady && fileLen <= 30 * 1024 * 1024) {
            try {
              final plainBytes = await file.readAsBytes();
              final encMedia = await LajuE2eeService.instance.encryptMediaBytes(plainBytes);
              final tmpDir = Directory.systemTemp;
              tempEncryptedFile = File(
                '${tmpDir.path}/laju_enc_${DateTime.now().microsecondsSinceEpoch}.enc',
              );
              await tempEncryptedFile.writeAsBytes(encMedia.encryptedBytes, flush: true);
              fileToUpload = tempEncryptedFile;
              effectiveUploadName = 'media_${DateTime.now().millisecondsSinceEpoch}.bin';
              effectiveUploadMime = 'application/octet-stream';
              mediaEncKey = encMedia.keyBase64;
              mediaEncNonce = encMedia.nonceBase64;
            } catch (e) {
              debugPrint('[E2EE] Media client-side encryption fallback: $e');
            }
          }

          late final ApiResponse uploadRes;
          try {
            uploadRes = await ApiClient.instance.postMultipartFile(
              ApiEndpoints.attachmentMedia,
              file: fileToUpload,
              fieldName: 'file',
              filename: effectiveUploadName,
              mimeType: effectiveUploadMime,
              fields: {
                'filename': effectiveUploadName,
                'mimeType': effectiveUploadMime,
              },
            );
          } finally {
            if (tempEncryptedFile != null) {
              tempEncryptedFile.delete().catchError((_) => tempEncryptedFile!);
            }
          }

          if (uploadRes.isSuccess && uploadRes.rawJson is Map) {
            final resMap = uploadRes.rawJson as Map;
            mediaRef = resMap['url']?.toString();
            blobId = resMap['blobId']?.toString();
          } else if (uploadRes.statusCode == 404 && fileLen <= 512 * 1024) {
            final bytes = await file.readAsBytes();
            mediaRef = 'data:$mime;base64,${base64Encode(bytes)}';
            mediaEncKey = null;
            mediaEncNonce = null;
          } else {
            debugPrint('[ConversationService] Multipart media upload failed (${uploadRes.statusCode}): ${uploadRes.errorMessage}');
            return null;
          }

          if (mediaRef == null || mediaRef.isEmpty) {
            return null;
          }

          final encFields = <String, dynamic>{
            if (mediaEncKey != null) 'encKey': mediaEncKey,
            if (mediaEncNonce != null) 'encNonce': mediaEncNonce,
          };

          if (isImg) {
            payloadCiphertext = jsonEncode({
              'type': 'image',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'fileName': attachmentName ?? 'Foto.jpg',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else if (isVid) {
            payloadCiphertext = jsonEncode({
              'type': 'video',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'fileName': attachmentName ?? 'Video.mp4',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else if (type == 'AUDIO') {
            payloadCiphertext = jsonEncode({
              'type': 'audio',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'duration': attachmentSize ?? '0:00',
              'fileName': attachmentName ?? 'Voice Note',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else {
            payloadCiphertext = jsonEncode({
              'type': 'document',
              'media': mediaRef,
              if (blobId != null) 'blobId': blobId,
              ...encFields,
              'mimeType': mime,
              'fileName': attachmentName ?? 'Dokumen',
              'fileSize': computedSize,
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          }
        } else if (effectivePath.startsWith('http://') ||
            effectivePath.startsWith('https://') ||
            effectivePath.startsWith('/attachments/') ||
            effectivePath.startsWith('admin/media')) {
          if (isVid) {
            payloadCiphertext = jsonEncode({
              'type': 'video',
              'media': effectivePath,
              'fileName': attachmentName ?? 'Video.mp4',
              'fileSize': attachmentSize ?? '',
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          } else if (isImg) {
            payloadCiphertext = jsonEncode({
              'type': 'image',
              'media': effectivePath,
              'fileName': attachmentName ?? 'Foto.jpg',
              'fileSize': attachmentSize ?? '',
              'caption': text.trim(),
              if (replyToMap != null) 'replyTo': replyToMap,
            });
          }
        }
      } catch (e) {
        debugPrint('[ConversationService] _prepareOutgoingEnvelope media error: $e');
        return null;
      }
    } else if (replyToMap != null) {
      if (type == 'LOCATION' || payloadCiphertext.startsWith('{')) {
        try {
          final parsed = jsonDecode(payloadCiphertext);
          if (parsed is Map) {
            parsed['replyTo'] = replyToMap;
            payloadCiphertext = jsonEncode(parsed);
          }
        } catch (_) {
          payloadCiphertext = jsonEncode({
            'type': 'reply',
            'text': text,
            'replyTo': replyToMap,
          });
        }
      } else {
        payloadCiphertext = jsonEncode({
          'type': 'reply',
          'text': text,
          'replyTo': replyToMap,
        });
      }
    }

    final backendMessageType = (type == 'IMAGE' ||
            type == 'VIDEO' ||
            type == 'STATUS' ||
            type == 'AUDIO' ||
            type == 'DOCUMENT' ||
            type == 'ATTACHMENT' ||
            type == 'STICKER' ||
            type == 'CONTACT')
        ? 'ATTACHMENT'
        : (type == 'LOCATION' ? 'LOCATION' : 'TEXT');

    String effectiveConvId = _tempToRealConvMap[conversationId] ?? conversationId;
    if (effectiveConvId.startsWith('conv-')) {
      final targetUserId = effectiveConvId.substring(5).trim();
      final resolvedId = await createPersonalConversation(targetUserId);
      if (resolvedId != null && resolvedId.isNotEmpty) {
        effectiveConvId = resolvedId;
      }
    }

    final convList = inMemoryConversations ?? conversationsNotifier.value;
    final convMatch = convList.where((c) => c.id == effectiveConvId || c.id == conversationId).toList();
    final effectiveDisappearingSeconds = (convMatch.isNotEmpty && convMatch.first.disappearingSeconds != null)
        ? convMatch.first.disappearingSeconds
        : PrivacyController.instance.disappearingSeconds;

    final encryptedPayload = await _encryptPayloadForConversation(
      effectiveConvId,
      payloadCiphertext,
    );

    return (
      effectiveConvId: effectiveConvId,
      backendMessageType: backendMessageType,
      encryptedPayload: encryptedPayload,
      disappearingSeconds: effectiveDisappearingSeconds,
    );
  }

  /// Schedule an E2EE message (supports text, images, videos, documents, audio, voice notes, locations, contacts, replies)
  Future<ScheduledMessageModel?> scheduleMessage({
    required String conversationId,
    required DateTime scheduledAt,
    required String text,
    String? clientMessageId,
    String? messageType,
    String? attachmentPath,
    String? attachmentName,
    String? attachmentSize,
    MessageModel? replyTo,
  }) async {
    final id = clientMessageId ?? 'sched-${DateTime.now().millisecondsSinceEpoch}';
    final type = messageType ?? 'TEXT';

    try {
      final prepared = await _prepareOutgoingEnvelope(
        conversationId: conversationId,
        text: text,
        type: type,
        attachmentPath: attachmentPath,
        attachmentName: attachmentName,
        attachmentSize: attachmentSize,
        replyTo: replyTo,
      );
      if (prepared == null) return null;

      final response = await ApiClient.instance.post(
        ApiEndpoints.conversationScheduledMessages(prepared.effectiveConvId),
        body: {
          'clientMessageId': id,
          'ciphertext': prepared.encryptedPayload.ciphertext,
          'nonce': prepared.encryptedPayload.nonce,
          'messageType': prepared.backendMessageType,
          'scheduledAt': scheduledAt.toUtc().toIso8601String(),
          if (prepared.disappearingSeconds != null && prepared.disappearingSeconds! > 0)
            'expiresInSeconds': prepared.disappearingSeconds,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final raw = Map<String, dynamic>.from(response.rawJson as Map);
        final realConvId = (raw['conversationId'] as String?) ?? prepared.effectiveConvId;
        _tempToRealConvMap[conversationId] = realConvId;
        _tempToRealConvMap[prepared.effectiveConvId] = realConvId;

        final preview = MessageModel(
          id: raw['id']?.toString() ?? id,
          clientMessageId: id,
          conversationId: realConvId,
          senderName: 'You',
          content: text.trim(),
          attachmentPath: attachmentPath,
          attachmentName: attachmentName,
          attachmentSize: attachmentSize,
          replyTo: replyTo,
          contentType: type == 'STICKER'
              ? MessageContentType.sticker
              : (type == 'AUDIO'
                  ? MessageContentType.voiceNote
                  : (type == 'IMAGE' || type == 'DOCUMENT' || type == 'VIDEO' || type == 'STATUS'
                      ? MessageContentType.attachment
                      : (type == 'LOCATION'
                          ? MessageContentType.location
                          : (type == 'CONTACT' ? MessageContentType.contact : MessageContentType.text)))),
          timestamp: scheduledAt,
          isOutgoing: true,
          status: MessageDeliveryStatus.sending,
        );

        return ScheduledMessageModel(
          id: raw['id']?.toString() ?? id,
          conversationId: realConvId,
          clientMessageId: raw['clientMessageId']?.toString() ?? id,
          scheduledAt: raw['scheduledAt'] != null
              ? DateHelper.parseUtc(raw['scheduledAt'].toString())
              : scheduledAt,
          status: raw['status']?.toString() ?? 'PENDING',
          createdAt: raw['createdAt'] != null
              ? DateHelper.parseUtc(raw['createdAt'].toString())
              : DateTime.now(),
          previewMessage: preview,
          messageType: raw['messageType']?.toString() ?? prepared.backendMessageType,
        );
      }
    } catch (e) {
      debugPrint('[ConversationService] scheduleMessage error: $e');
    }
    return null;
  }

  /// Fetch all pending scheduled messages for this conversation and decrypt them locally
  Future<List<ScheduledMessageModel>> fetchScheduledMessages(String conversationId) async {
    try {
      final effectiveConvId = _tempToRealConvMap[conversationId] ?? conversationId;
      final response = await ApiClient.instance.get(
        ApiEndpoints.conversationScheduledMessages(effectiveConvId),
      );
      if (!response.isSuccess || response.rawJson is! List) return [];

      final rawList = response.rawJson as List;
      final results = <ScheduledMessageModel>[];

      for (final item in rawList) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final realConvId = (map['conversationId'] as String?) ?? effectiveConvId;
        final decryptedMap = await _decryptRawMessageMap(map, realConvId);
        final parsedPreview = parseMessageFromJson(decryptedMap, realConvId);
        final schedAt = map['scheduledAt'] != null
            ? DateHelper.parseUtc(map['scheduledAt'].toString())
            : DateTime.now();
        final createdAt = map['createdAt'] != null
            ? DateHelper.parseUtc(map['createdAt'].toString())
            : DateTime.now();

        results.add(
          ScheduledMessageModel(
            id: map['id']?.toString() ?? '',
            conversationId: realConvId,
            clientMessageId: map['clientMessageId']?.toString() ?? '',
            scheduledAt: schedAt,
            status: map['status']?.toString() ?? 'PENDING',
            createdAt: createdAt,
            previewMessage: parsedPreview.copyWith(isOutgoing: true),
            messageType: map['messageType']?.toString(),
          ),
        );
      }
      return results;
    } catch (e) {
      debugPrint('[ConversationService] fetchScheduledMessages error: $e');
      return [];
    }
  }

  /// Update scheduled time (and optionally re-encrypted text) of a pending scheduled message
  Future<bool> updateScheduledMessage({
    required String scheduledId,
    required String conversationId,
    DateTime? scheduledAt,
    String? newText,
  }) async {
    try {
      final body = <String, dynamic>{};
      if (scheduledAt != null) {
        body['scheduledAt'] = scheduledAt.toUtc().toIso8601String();
      }
      if (newText != null && newText.trim().isNotEmpty) {
        final effectiveConvId = _tempToRealConvMap[conversationId] ?? conversationId;
        final encrypted = await _encryptPayloadForConversation(effectiveConvId, newText.trim());
        body['ciphertext'] = encrypted.ciphertext;
        body['nonce'] = encrypted.nonce;
      }
      final resp = await ApiClient.instance.patch(
        ApiEndpoints.scheduledMessageById(scheduledId),
        body: body,
      );
      return resp.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] updateScheduledMessage error: $e');
      return false;
    }
  }

  /// Cancel/delete a pending scheduled message
  Future<bool> cancelScheduledMessage(String scheduledId) async {
    try {
      final resp = await ApiClient.instance.delete(
        ApiEndpoints.scheduledMessageById(scheduledId),
      );
      return resp.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] cancelScheduledMessage error: $e');
      return false;
    }
  }

  /// Send a pending scheduled message immediately
  Future<bool> sendScheduledMessageNow(String scheduledId) async {
    try {
      final resp = await ApiClient.instance.post(
        ApiEndpoints.scheduledMessageSendNow(scheduledId),
      );
      return resp.isSuccess;
    } catch (e) {
      debugPrint('[ConversationService] sendScheduledMessageNow error: $e');
      return false;
    }
  }

  /// Backward-compatible alias
  Future<void> clearConversationMessages(String conversationId) => clearChatForMe(conversationId);
}

