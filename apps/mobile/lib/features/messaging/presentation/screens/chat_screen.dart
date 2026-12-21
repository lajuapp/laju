import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import '../../../../core/core.dart';
import '../../domain/models/message_model.dart';
import '../../domain/models/scheduled_message_model.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/chat_input_bar.dart';
import '../widgets/schedule_message_sheet.dart';
import '../../../calls/presentation/screens/active_call_screen.dart';
import '../../../security/presentation/screens/key_verification_screen.dart';
import '../../../conversations/domain/conversation_service.dart';
import '../../../conversations/domain/models/conversation_model.dart';
import '../widgets/attachment_bottom_sheet.dart';
import 'disappearing_messages_screen.dart';
import '../../../conversations/presentation/screens/user_profile_screen.dart';
import '../../../settings/presentation/screens/wallpaper_settings_screen.dart';
import '../../../settings/domain/privacy_controller.dart';
import '../../../settings/domain/account_controller.dart';
import '../../../../core/services/voice_note_service.dart';
import 'image_preview_send_screen.dart';
import 'document_preview_send_screen.dart';
import '../widgets/sticker_picker_sheet.dart';
import '../../domain/models/sticker_model.dart';
import 'chat_media_gallery_screen.dart';

class ChatScreen extends StatefulWidget {
  final String conversationId;
  final String title;
  final bool isGroup;
  final String? safetyNumber;
  final String? avatarUrl;
  final String? contactUserId;
  final String? contactPhone;
  final String? contactAbout;
  final int? contactTrustScore;
  final MessageModel? initialReplyTo;
  final bool? isOnline;

  const ChatScreen({
    super.key,
    required this.conversationId,
    required this.title,
    this.isGroup = false,
    this.safetyNumber,
    this.avatarUrl,
    this.contactUserId,
    this.contactPhone,
    this.contactAbout,
    this.contactTrustScore,
    this.initialReplyTo,
    this.isOnline,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final ScrollController _scrollController = ScrollController();
  late List<MessageModel> _messages;
  MessageModel? _replyingTo;
  MessageModel? _editingMessage;
  Timer? _pollTimer;
  StreamSubscription<MessageModel>? _rtMsgSub;
  StreamSubscription<Map<String, String>>? _rtDelSub;
  StreamSubscription<Map<String, String>>? _rtReadSub;
  StreamSubscription<String>? _rtPurgedSub;
  StreamSubscription<Map<String, dynamic>>? _rtWsEventSub;
  List<ScheduledMessageModel> _scheduledMessages = [];
  bool _showScrollToBottom = false;
  bool _initialScrollDone = false;

  bool _isSearching = false;
  final TextEditingController _inChatSearchController = TextEditingController();
  String _inChatSearchQuery = '';
  late String _conversationId;
  late String _derivedSafetyNumber;
  String? _chatDisappearingTimer;
  bool _initialLoaded = false;
  final DateTime _screenOpenedAt = DateTime.now();

  bool get _isCurrentPeerOnline {
    final live = ConversationService.instance.peerOnlineStatusNotifier.value[_conversationId] ??
        ConversationService.instance.peerOnlineStatusNotifier.value[widget.conversationId];
    if (live != null) return live;
    final convs = ConversationService.instance.conversations;
    final match = convs.where((c) => c.id == _conversationId || c.id == widget.conversationId);
    if (match.isNotEmpty) return match.first.isOnline;
    return widget.isOnline ?? false;
  }

  @override
  void initState() {
    super.initState();
    _conversationId = widget.conversationId;
    if (widget.initialReplyTo != null) {
      _replyingTo = widget.initialReplyTo;
    }
    _scrollController.addListener(_onScroll);
    ChatWebSocketService.instance.connect();
    ConversationService.instance.currentActiveConversationId = _conversationId;
    PushNotificationService.setActiveConversation(_conversationId);
    PushNotificationService.cancelMessageNotification(_conversationId);
    ConversationService.instance.markConversationAsRead(_conversationId);
    final mem = ConversationService.instance.getMemoryMessages(_conversationId);
    _messages = mem != null ? List<MessageModel>.from(mem) : [];
    _resolveBackendConversation();
    _loadMessagesFromApi();
    _loadScheduledMessages();
    _startPolling();

    _rtWsEventSub = ChatWebSocketService.instance.eventStream.listen((ev) {
      if (!mounted) return;
      if (ev['type'] == 'SCHEDULED_MESSAGE_SENT') {
        final convId = ev['conversationId']?.toString() ?? '';
        final realId = ConversationService.instance.resolveConversationId(_conversationId);
        if (convId == _conversationId || convId == realId) {
          _loadScheduledMessages();
          _syncMessages(incremental: true);
        }
      }
    });

    // Listen to 0ms instant real-time message stream from WebSocket
    _rtMsgSub = ConversationService.instance.realtimeMessageStream.listen((msg) {
      if (!mounted) return;
      final realId = ConversationService.instance.resolveConversationId(_conversationId);
      final isMatch = msg.conversationId == _conversationId ||
          msg.conversationId == realId ||
          (widget.contactUserId != null &&
              widget.contactUserId!.isNotEmpty &&
              (msg.senderUserId == widget.contactUserId ||
                  _conversationId == 'conv-${widget.contactUserId}'));
      if (isMatch) {
        if (_conversationId.startsWith('conv-') && msg.conversationId != _conversationId) {
          _conversationId = msg.conversationId;
          ConversationService.instance.currentActiveConversationId = msg.conversationId;
        }
        ConversationService.instance.markConversationAsRead(_conversationId);
        _mergeAndSetMessages([msg]);
      }
    });

    _rtDelSub = ConversationService.instance.realtimeMessageDeletedStream.listen((event) {
      if (!mounted) return;
      final cId = event['conversationId'];
      final mId = event['messageId'];
      final realId = ConversationService.instance.resolveConversationId(_conversationId);
      if ((cId == _conversationId || cId == realId) && mId != null) {
        final idx = _messages.indexWhere((m) => m.id == mId);
        if (idx != -1) {
          setState(() {
            _messages[idx] = _messages[idx].copyWith(
              isDeleted: true,
              content: '__DELETED_FOR_EVERYONE__',
            );
          });
        }
      }
    });

    _rtReadSub = ConversationService.instance.realtimeMessageReadStream.listen((event) {
      if (!mounted) return;
      final cId = event['conversationId'] ?? '';
      final mId = event['messageId'] ?? '';
      final realId = ConversationService.instance.resolveConversationId(_conversationId);
      if (mId.isNotEmpty && (cId.isEmpty || cId == _conversationId || cId == realId)) {
        final idx = _messages.indexWhere((m) => m.id == mId);
        if (idx != -1 && _messages[idx].status != MessageDeliveryStatus.read) {
          setState(() {
            _messages[idx] = _messages[idx].copyWith(status: MessageDeliveryStatus.read);
          });
        }
      }
    });

    _rtPurgedSub = ConversationService.instance.realtimePurgedStream.listen((cId) {
      if (!mounted) return;
      final realId = ConversationService.instance.resolveConversationId(_conversationId);
      if (cId == _conversationId || cId == realId) {
        setState(() {
          _messages.clear();
        });
      }
    });

    ChatWebSocketService.instance.isConnectedNotifier.addListener(_onWsConnectionChanged);

    final convs = ConversationService.instance.conversationsNotifier.value.where((c) => c.id == _conversationId).toList();
    if (convs.isNotEmpty && convs.first.disappearingSeconds != null) {
      final s = convs.first.disappearingSeconds!;
      if (s == 86400) {
        _chatDisappearingTimer = '24 hours';
      } else if (s == 604800) {
        _chatDisappearingTimer = '7 days';
      } else if (s == 7776000) {
        _chatDisappearingTimer = '90 days';
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToBottom(immediate: true);
    });

    _derivedSafetyNumber = (widget.safetyNumber != null && widget.safetyNumber != '4812 ••• 9901')
        ? widget.safetyNumber!
        : SafetyNumberHelper.deriveSafetyNumber(
            _conversationId,
            widget.contactUserId ?? widget.title,
          );
  }

  void _onWsConnectionChanged() {
    if (!mounted) return;
    _startPolling();
    if (ChatWebSocketService.instance.isConnected) {
      // One-shot incremental catch-up via cursor upon WebSocket reconnect
      _syncMessages(incremental: true);
    }
  }

  Future<void> _resolveBackendConversation() async {
    if (_conversationId.startsWith('conv-') && widget.contactUserId != null && widget.contactUserId!.isNotEmpty) {
      final backendId = await ConversationService.instance.createPersonalConversation(widget.contactUserId!);
      if (backendId != null && backendId.isNotEmpty && mounted) {
        setState(() {
          _conversationId = backendId;
        });
        ConversationService.instance.currentActiveConversationId = backendId;
        PushNotificationService.setActiveConversation(backendId);
        PushNotificationService.cancelMessageNotification(backendId);
        ConversationService.instance.markConversationAsRead(backendId);
        _loadMessagesFromApi();
      }
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.offset;
    final show = (maxScroll - currentScroll) > 280;
    if (show != _showScrollToBottom) {
      setState(() {
        _showScrollToBottom = show;
      });
    }
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    // WebSocket-first: disable HTTP polling while /ws/chat is connected.
    // Run 15s cursor-based fallback polling ONLY when WebSocket is disconnected.
    if (ChatWebSocketService.instance.isConnected) {
      return;
    }
    _pollTimer = Timer.periodic(const Duration(seconds: 15), (_) async {
      if (!ForegroundSyncService.instance.isInBackground &&
          !ChatWebSocketService.instance.isConnected) {
        await _syncMessages(incremental: true);
      }
    });
  }

  Future<void> _syncMessages({bool isInitialLoad = false, bool incremental = false}) async {
    if (!mounted) return;
    try {
      final apiMsgs = await ConversationService.instance.fetchMessages(
        _conversationId,
        incremental: incremental && !isInitialLoad,
      );
      if (mounted && apiMsgs.isNotEmpty) {
        _mergeAndSetMessages(apiMsgs, isInitialLoad: isInitialLoad || !_initialLoaded);
      }
    } catch (_) {}
  }

  void _mergeAndSetMessages(List<MessageModel> incoming, {bool isInitialLoad = false}) {
    if (!mounted || incoming.isEmpty) return;

    final existingIds = _messages.map((m) => m.id).toSet();
    bool hasNewIncoming = false;
    for (final inc in incoming) {
      if (!inc.isOutgoing && !existingIds.contains(inc.id)) {
        // Only trigger subtle chime for live incoming messages when chat was already open & loaded
        if (!isInitialLoad && _initialLoaded && inc.timestamp.isAfter(_screenOpenedAt.subtract(const Duration(seconds: 2)))) {
          hasNewIncoming = true;
        }
        break;
      }
    }

    // Check for recalled status updates in incoming messages
    bool hasRecalledUpdate = false;
    for (final inc in incoming) {
      if (inc.isRecalled) {
        final existingIdx = _messages.indexWhere((m) =>
            m.id == inc.id ||
            (m.clientMessageId != null &&
                inc.clientMessageId != null &&
                m.clientMessageId == inc.clientMessageId));
        if (existingIdx != -1 && !_messages[existingIdx].isRecalled) {
          hasRecalledUpdate = true;
          break;
        }
      }
    }

    final combined = List<MessageModel>.from(_messages)..addAll(incoming);
    final merged = MessageModel.deduplicate(combined);

    bool hasChanged = hasRecalledUpdate || (merged.length != _messages.length);
    if (!hasChanged) {
      for (int i = 0; i < merged.length; i++) {
        if (merged[i].id != _messages[i].id ||
            merged[i].status != _messages[i].status ||
            !listEquals(merged[i].reactions, _messages[i].reactions) ||
            merged[i].content != _messages[i].content ||
            merged[i].isDeleted != _messages[i].isDeleted ||
            merged[i].isRecalled != _messages[i].isRecalled) {
          hasChanged = true;
          break;
        }
      }
    }

    if (hasChanged) {
      setState(() {
        _messages = merged;
      });
      ConversationService.instance.updateMemoryMessages(_conversationId, merged);
      _markIncomingAsRead(merged);
      if (!_initialScrollDone) {
        _initialScrollDone = true;
        _scrollToBottom(immediate: true);
      } else {
        Future.delayed(const Duration(milliseconds: 50), _scrollToBottom);
      }
    } else {
      ConversationService.instance.updateMemoryMessages(_conversationId, merged);
      if (!_initialScrollDone && merged.isNotEmpty) {
        _initialScrollDone = true;
        _scrollToBottom(immediate: true);
      }
    }

    if (hasNewIncoming) {
      LajuSoundService.playInChatIncomingChime();
    }
  }

  void _markIncomingAsRead(List<MessageModel> msgs) {
    ConversationService.instance.markConversationAsRead(_conversationId);
    if (!PrivacyController.instance.readReceipts) {
      return;
    }
    final unreadIds = <String>[];
    for (final m in msgs) {
      if (!m.isOutgoing && m.status != MessageDeliveryStatus.read) {
        unreadIds.add(m.id);
      }
    }
    if (unreadIds.isNotEmpty) {
      ConversationService.instance.markMessagesReadBatch(_conversationId, unreadIds);
    }
  }

  @override
  void dispose() {
    ConversationService.instance.sendTypingStatus(_conversationId, false);
    ConversationService.instance.setTyping(_conversationId, false);
    ConversationService.instance.markConversationAsRead(_conversationId);
    if (ConversationService.instance.currentActiveConversationId == _conversationId) {
      ConversationService.instance.currentActiveConversationId = null;
    }
    _pollTimer?.cancel();
    _rtMsgSub?.cancel();
    _rtDelSub?.cancel();
    _rtReadSub?.cancel();
    _rtPurgedSub?.cancel();
    _rtWsEventSub?.cancel();
    ChatWebSocketService.instance.isConnectedNotifier.removeListener(_onWsConnectionChanged);
    _inChatSearchController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _loadMessagesFromApi() async {
    // Step 1: Load from SQLite cache instantly (offline-ready)
    final cached = await ConversationService.instance.getMessagesFromCache(_conversationId);
    if (mounted && cached.isNotEmpty) {
      _mergeAndSetMessages(cached, isInitialLoad: true);
      if (!_initialScrollDone) {
        _initialScrollDone = true;
        _scrollToBottom(immediate: true);
      }
    }

    // Step 2: Fetch fresh messages from API
    await _syncMessages(isInitialLoad: true);
    if (mounted) {
      _initialLoaded = true;
      if (!_initialScrollDone) {
        _initialScrollDone = true;
        _scrollToBottom(immediate: true);
      }
    }
  }

  void _sendMessage(String text) async {
    final accountCtrl = AccountController.instance;
    final isBlocked = accountCtrl.isContactBlocked(widget.title) ||
        (widget.contactUserId != null && accountCtrl.isContactBlocked(widget.contactUserId!)) ||
        (widget.contactPhone != null && accountCtrl.isContactBlocked(widget.contactPhone!));
    if (isBlocked) {
      if (mounted) {
        LajuToast.info(context, 'Kontak ini telah diblokir. Buka blokir untuk mengirim pesan.');
      }
      return;
    }

    ConversationService.instance.sendTypingStatus(_conversationId, false);
    LajuSoundService.playOutgoingTone();

    if (_conversationId.startsWith('conv-') && widget.contactUserId != null && widget.contactUserId!.isNotEmpty) {
      final backendId = await ConversationService.instance.createPersonalConversation(widget.contactUserId!);
      if (backendId != null && backendId.isNotEmpty) {
        _conversationId = backendId;
        ConversationService.instance.currentActiveConversationId = backendId;
      }
    }

    final localId = 'msg-${DateTime.now().millisecondsSinceEpoch}';
    final replyingToMsg = _replyingTo;
    final localMsg = MessageModel(
      id: localId,
      clientMessageId: localId,
      conversationId: _conversationId,
      senderName: 'You',
      content: text,
      timestamp: DateTime.now(),
      isOutgoing: true,
      status: MessageDeliveryStatus.sending,
      replyTo: replyingToMsg,
    );

    setState(() {
      _messages.add(localMsg);
      _replyingTo = null;
    });

    // Save optimistically to SQLite
    await LocalDatabase.instance.insertSentMessage(localMsg);

    Future.delayed(const Duration(milliseconds: 50), _scrollToBottom);

    // Send to backend
    final sentMsg = await ConversationService.instance.sendMessage(
      conversationId: _conversationId,
      text: text,
      clientMessageId: localId,
      replyTo: replyingToMsg,
    );

    if (mounted) {
      setState(() {
        final idx = _messages.indexWhere((m) => m.id == localId || m.clientMessageId == localId);
        if (idx != -1) {
          if (sentMsg != null) {
            _messages[idx] = sentMsg;
            if (sentMsg.conversationId.isNotEmpty && sentMsg.conversationId != _conversationId) {
              _conversationId = sentMsg.conversationId;
              ConversationService.instance.currentActiveConversationId = _conversationId;
            }
          } else {
            _messages[idx] = localMsg.copyWith(status: MessageDeliveryStatus.sent);
          }
        }
      });
      _syncMessages(incremental: true);
    }
  }

  void _handleSendVoiceNote(VoiceRecordResult result) async {
    final voiceMsg = MessageModel(
      id: 'voice-${DateTime.now().millisecondsSinceEpoch}',
      conversationId: _conversationId,
      senderName: 'You',
      content: 'Voice Message (${result.formattedDuration})',
      timestamp: DateTime.now(),
      isOutgoing: true,
      contentType: MessageContentType.voiceNote,
      attachmentName: 'Voice Note (${result.formattedDuration})',
      attachmentSize: result.formattedDuration,
      attachmentPath: result.filePath,
      status: MessageDeliveryStatus.sending,
    );

    setState(() {
      _messages.add(voiceMsg);
    });

    // Save optimistically to SQLite
    await LocalDatabase.instance.insertSentMessage(voiceMsg);

    Future.delayed(const Duration(milliseconds: 100), () {
      _scrollToBottom();
    });

    final sentMsg = await ConversationService.instance.sendMessage(
      conversationId: _conversationId,
      text: 'Voice Message (${result.formattedDuration})',
      clientMessageId: voiceMsg.id,
      messageType: 'AUDIO',
      attachmentPath: result.filePath,
      attachmentName: voiceMsg.attachmentName,
      attachmentSize: result.formattedDuration,
    );

    if (mounted && sentMsg != null) {
      setState(() {
        final idx = _messages.indexWhere((m) => m.id == voiceMsg.id);
        if (idx != -1) {
          _messages[idx] = _messages[idx].copyWith(
            id: sentMsg.id,
            status: sentMsg.status,
          );
        }
      });
    }
  }

  void _handleReaction(MessageModel message, String emoji) {
    final index = _messages.indexWhere((m) => m.id == message.id);
    if (index == -1) return;
    final existing = List<String>.from(_messages[index].reactions);
    final isAdding = !existing.contains(emoji);
    if (isAdding) {
      existing.add(emoji);
    } else {
      existing.remove(emoji);
    }
    setState(() {
      _messages[index] = _messages[index].copyWith(reactions: existing);
    });
    ConversationService.instance.toggleReaction(message.id, emoji, isAdding);
  }

  void _handleReply(MessageModel message) {
    setState(() {
      _replyingTo = message;
      _editingMessage = null;
    });
  }

  void _cancelReply() {
    setState(() => _replyingTo = null);
  }

  void _handleEditMessage(MessageModel message) {
    setState(() {
      _editingMessage = message;
      _replyingTo = null;
    });
  }

  void _cancelEdit() {
    setState(() => _editingMessage = null);
  }

  void _confirmEditMessage(String newText) async {
    if (_editingMessage == null) return;
    final targetMsg = _editingMessage!;
    final index = _messages.indexWhere((m) => m.id == targetMsg.id);
    if (index != -1) {
      setState(() {
        _messages[index] = _messages[index].copyWith(
          content: newText,
          isEdited: true,
        );
        _editingMessage = null;
      });
      await ConversationService.instance.editMessage(targetMsg.id, newText);
      if (mounted) {
        LajuToast.info(context, 'Pesan berhasil diperbarui (diedit)');
      }
    }
  }

  void _scrollToBottom({bool immediate = false}) {
    void doScroll() {
      if (!_scrollController.hasClients) return;
      final maxScroll = _scrollController.position.maxScrollExtent;
      if (immediate) {
        _scrollController.jumpTo(maxScroll);
      } else {
        _scrollController.animateTo(
          maxScroll,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    }

    if (immediate) {
      doScroll();
      Future.delayed(const Duration(milliseconds: 50), doScroll);
      Future.delayed(const Duration(milliseconds: 150), doScroll);
    } else {
      doScroll();
    }
  }

  Widget _buildDateDivider(DateTime date, bool isDark) {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        decoration: BoxDecoration(
          color: (isDark ? const Color(0xFF1E293B) : Colors.white).withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark ? Colors.white.withValues(alpha: 0.12) : Colors.black.withValues(alpha: 0.08),
            width: 0.8,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Text(
          DateHelper.formatChatDivider(date),
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            letterSpacing: 0.2,
          ),
        ),
      ),
    );
  }

  void _openAttachmentMenu() async {
    final result = await AttachmentBottomSheet.show(context);
    if (result != null) {
      final filePath = result.data is String ? result.data as String : null;
      if (result.type == AttachmentType.document) {
        if (filePath == null || !mounted) return;
        final previewResult = await Navigator.push<DocumentPreviewResult>(
          context,
          MaterialPageRoute(
            builder: (_) => DocumentPreviewSendScreen(
              filePath: filePath,
              fileName: result.title,
              fileSize: result.fileSize ?? '',
              recipientName: widget.title,
            ),
          ),
        );
        if (previewResult == null || !mounted) return; // User cancelled

        final caption = previewResult.caption;
        final isImg = ConversationService.isImageFile(previewResult.fileName) || ConversationService.isImageFile(filePath);
        final docId = '${isImg ? 'img' : 'doc'}-${DateTime.now().millisecondsSinceEpoch}';
        final docMsg = MessageModel(
          id: docId,
          clientMessageId: docId,
          conversationId: _conversationId,
          senderName: 'You',
          content: caption,
          attachmentName: previewResult.fileName,
          attachmentSize: previewResult.fileSize,
          attachmentPath: filePath,
          timestamp: DateTime.now(),
          isOutgoing: true,
          contentType: MessageContentType.attachment,
          status: MessageDeliveryStatus.sending,
        );
        setState(() {
          _messages.add(docMsg);
        });
        await LocalDatabase.instance.insertSentMessage(docMsg);
        Future.delayed(const Duration(milliseconds: 50), _scrollToBottom);

        final sent = await ConversationService.instance.sendMessage(
          conversationId: _conversationId,
          text: caption,
          clientMessageId: docId,
          messageType: isImg ? 'IMAGE' : 'DOCUMENT',
          attachmentPath: filePath,
          attachmentName: previewResult.fileName,
          attachmentSize: previewResult.fileSize,
        );
        if (mounted && sent != null) {
          setState(() {
            final idx = _messages.indexWhere((m) => m.id == docId || m.clientMessageId == docId);
            if (idx != -1) {
              _messages[idx] = sent.copyWith(attachmentPath: filePath);
            }
          });
          _syncMessages(incremental: true);
        }
      } else if (result.type == AttachmentType.camera || result.type == AttachmentType.gallery) {
        if (filePath == null) return;
        final previewResult = await Navigator.push<ImagePreviewResult>(
          context,
          MaterialPageRoute(
            builder: (_) => ImagePreviewSendScreen(
              imagePath: filePath,
              recipientName: widget.title,
            ),
          ),
        );
        if (previewResult == null) return; // User cancelled

        final caption = previewResult.caption;
        final imgId = 'img-${DateTime.now().millisecondsSinceEpoch}';
        final imgMsg = MessageModel(
          id: imgId,
          clientMessageId: imgId,
          conversationId: _conversationId,
          senderName: 'You',
          content: caption,
          attachmentName: result.title,
          attachmentSize: result.fileSize,
          attachmentPath: filePath,
          timestamp: DateTime.now(),
          isOutgoing: true,
          contentType: MessageContentType.attachment,
          status: MessageDeliveryStatus.sending,
        );
        setState(() {
          _messages.add(imgMsg);
        });
        await LocalDatabase.instance.insertSentMessage(imgMsg);
        Future.delayed(const Duration(milliseconds: 50), _scrollToBottom);

        final sent = await ConversationService.instance.sendMessage(
          conversationId: _conversationId,
          text: caption,
          clientMessageId: imgId,
          messageType: 'IMAGE',
          attachmentPath: filePath,
          attachmentName: result.title,
          attachmentSize: result.fileSize,
        );
        if (mounted && sent != null) {
          setState(() {
            final idx = _messages.indexWhere((m) => m.id == imgId || m.clientMessageId == imgId);
            if (idx != -1) {
              _messages[idx] = sent.copyWith(attachmentPath: filePath);
            }
          });
          _syncMessages(incremental: true);
        }
      } else if (result.type == AttachmentType.audio) {
        if (filePath == null || !mounted) return;
        final previewResult = await Navigator.push<DocumentPreviewResult>(
          context,
          MaterialPageRoute(
            builder: (_) => DocumentPreviewSendScreen(
              filePath: filePath,
              fileName: result.title,
              fileSize: result.fileSize ?? '',
              recipientName: widget.title,
            ),
          ),
        );
        if (previewResult == null || !mounted) return; // User cancelled

        final caption = previewResult.caption;
        final audId = 'aud-${DateTime.now().millisecondsSinceEpoch}';
        final audMsg = MessageModel(
          id: audId,
          clientMessageId: audId,
          conversationId: _conversationId,
          senderName: 'You',
          content: caption,
          attachmentName: previewResult.fileName,
          attachmentSize: previewResult.fileSize,
          attachmentPath: filePath,
          timestamp: DateTime.now(),
          isOutgoing: true,
          contentType: MessageContentType.attachment,
          status: MessageDeliveryStatus.sending,
        );
        setState(() {
          _messages.add(audMsg);
        });
        await LocalDatabase.instance.insertSentMessage(audMsg);
        Future.delayed(const Duration(milliseconds: 50), _scrollToBottom);

        final sent = await ConversationService.instance.sendMessage(
          conversationId: _conversationId,
          text: caption,
          clientMessageId: audId,
          messageType: 'AUDIO',
          attachmentPath: filePath,
          attachmentName: previewResult.fileName,
          attachmentSize: previewResult.fileSize,
        );
        if (mounted && sent != null) {
          setState(() {
            final idx = _messages.indexWhere((m) => m.id == audId || m.clientMessageId == audId);
            if (idx != -1) {
              _messages[idx] = sent.copyWith(attachmentPath: filePath);
            }
          });
          _syncMessages(incremental: true);
        }
      } else if (result.type == AttachmentType.contact) {
        final contact = result.data is LajuContactData ? result.data as LajuContactData : null;
        if (contact != null) {
          final conId = 'con-${DateTime.now().millisecondsSinceEpoch}';
          final conJson = jsonEncode(contact.toJson());
          final conMsg = MessageModel(
            id: conId,
            clientMessageId: conId,
            conversationId: _conversationId,
            senderName: 'You',
            content: conJson,
            attachmentName: contact.name,
            attachmentSize: contact.username,
            timestamp: DateTime.now(),
            isOutgoing: true,
            contentType: MessageContentType.contact,
            status: MessageDeliveryStatus.sending,
          );
          setState(() {
            _messages.add(conMsg);
          });
          await LocalDatabase.instance.insertSentMessage(conMsg);
          _scrollToBottom(immediate: false);

          final sent = await ConversationService.instance.sendMessage(
            conversationId: _conversationId,
            text: conJson,
            clientMessageId: conId,
            messageType: 'CONTACT',
            attachmentName: contact.name,
            attachmentSize: contact.username,
          );
          if (mounted && sent != null) {
            setState(() {
              final idx = _messages.indexWhere((m) => m.id == conId || m.clientMessageId == conId);
              if (idx != -1) {
                _messages[idx] = sent;
              }
            });
            _syncMessages(incremental: true);
          }
        } else {
          _sendMessage(result.title);
        }
      } else if (result.type == AttachmentType.location) {
        final loc = result.data is LocationData ? result.data as LocationData : null;
        if (loc != null) {
          final locId = 'loc-${DateTime.now().millisecondsSinceEpoch}';
          final locJson = loc.toJson();
          final locMsg = MessageModel(
            id: locId,
            clientMessageId: locId,
            conversationId: _conversationId,
            senderName: 'You',
            content: locJson,
            attachmentName: loc.name,
            attachmentSize: loc.address,
            timestamp: DateTime.now(),
            isOutgoing: true,
            contentType: MessageContentType.location,
            status: MessageDeliveryStatus.sending,
          );
          setState(() {
            _messages.add(locMsg);
          });
          await LocalDatabase.instance.insertSentMessage(locMsg);
          _scrollToBottom(immediate: false);

          final sent = await ConversationService.instance.sendMessage(
            conversationId: _conversationId,
            text: locJson,
            clientMessageId: locId,
            messageType: 'LOCATION',
            attachmentName: loc.name,
            attachmentSize: loc.address,
          );
          if (mounted && sent != null) {
            setState(() {
              final idx = _messages.indexWhere((m) => m.id == locId || m.clientMessageId == locId);
              if (idx != -1) {
                _messages[idx] = sent;
              }
            });
            if (loc.isLive) {
              LocationService.instance.startLiveLocationSharing(
                conversationId: _conversationId,
                messageId: sent.id,
                expiresAt: loc.liveExpiresAt ?? DateTime.now().add(Duration(minutes: loc.liveDurationMinutes ?? 60)),
                initialLocation: loc,
              );
            }
            _syncMessages(incremental: true);
          }
        }
      } else if (result.type == AttachmentType.sticker) {
        _openStickerPicker();
      } else if (result.type == AttachmentType.schedule) {
        await _openScheduleMessageComposer();
      }
    }
  }

  Future<void> _loadScheduledMessages() async {
    final items = await ConversationService.instance.fetchScheduledMessages(_conversationId);
    if (mounted) {
      setState(() {
        _scheduledMessages = items;
      });
    }
  }

  Future<bool> _openScheduleMessageComposer({String initialText = ''}) async {
    final draft = await ScheduleMessageSheet.show(
      context,
      recipientName: widget.title,
      initialText: initialText,
    );
    if (draft == null || !mounted) return false;

    final replyContext = _replyingTo;
    LajuToast.info(context, 'Menjadwalkan pesan...');
    final created = await ConversationService.instance.scheduleMessage(
      conversationId: _conversationId,
      scheduledAt: draft.scheduledAt,
      text: draft.text,
      messageType: draft.messageType,
      attachmentPath: draft.attachmentPath,
      attachmentName: draft.attachmentName,
      attachmentSize: draft.attachmentSize,
      replyTo: replyContext,
    );

    if (!mounted) return false;
    if (created != null) {
      if (replyContext != null) {
        setState(() => _replyingTo = null);
      }
      LajuToast.success(context, 'Pesan berhasil dijadwalkan');
      await _loadScheduledMessages();
      return true;
    } else {
      LajuToast.error(context, 'Gagal menjadwalkan pesan. Periksa koneksi Anda.');
      return false;
    }
  }

  void _openScheduledMessagesSheet() {
    ScheduledMessagesListSheet.show(
      context,
      conversationId: _conversationId,
      recipientName: widget.title,
      initialItems: _scheduledMessages,
      onChanged: () {
        _loadScheduledMessages();
        _syncMessages(incremental: true);
      },
      onCreateNew: () {
        _openScheduleMessageComposer();
      },
    );
  }

  void _openStickerPicker() {
    StickerPickerSheet.show(
      context: context,
      onStickerSelected: _sendSticker,
    );
  }

  void _sendSticker(StickerItem sticker) async {
    final stkId = 'stk-${DateTime.now().millisecondsSinceEpoch}';
    final replyToCopy = _replyingTo;
    final stickerMsg = MessageModel(
      id: stkId,
      clientMessageId: stkId,
      conversationId: _conversationId,
      senderName: 'You',
      content: sticker.name,
      attachmentName: sticker.id,
      attachmentPath: sticker.effectivePathOrUrl,
      timestamp: DateTime.now(),
      isOutgoing: true,
      contentType: MessageContentType.sticker,
      status: MessageDeliveryStatus.sending,
      replyTo: replyToCopy,
    );

    setState(() {
      _messages.add(stickerMsg);
      _replyingTo = null;
    });
    await LocalDatabase.instance.insertSentMessage(stickerMsg);
    Future.delayed(const Duration(milliseconds: 50), () => _scrollToBottom(immediate: true));

    final sent = await ConversationService.instance.sendMessage(
      conversationId: _conversationId,
      text: sticker.name,
      clientMessageId: stkId,
      messageType: 'STICKER',
      attachmentPath: sticker.effectivePathOrUrl,
      attachmentName: sticker.id,
      replyTo: replyToCopy,
    );

    if (mounted && sent != null) {
      setState(() {
        final idx = _messages.indexWhere((m) => m.id == stkId || m.clientMessageId == stkId);
        if (idx != -1) {
          _messages[idx] = sent.copyWith(attachmentPath: sticker.effectivePathOrUrl);
        }
      });
      _syncMessages(incremental: true);
    }
  }

  void _startCall(bool isVideo) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ActiveCallScreen(
          contactName: widget.title,
          calleeUserId: widget.contactUserId,
          contactPhone: widget.contactPhone,
          avatarUrl: widget.avatarUrl,
          isVideo: isVideo,
        ),
      ),
    );
  }



  void _confirmClearChat(BuildContext context, bool isDark) {
    showDialog(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(
            'Bersihkan Chat?',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
              color: isDark ? Colors.white : const Color(0xFF0F172A),
            ),
          ),
          content: Text(
            'Semua pesan dalam obrolan ini akan dihapus dari perangkat Anda.',
            style: TextStyle(
              fontSize: 13.5,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(
                'Batal',
                style: TextStyle(
                  color: isDark ? Colors.white70 : const Color(0xFF64748B),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: isDark ? Colors.white : AppColors.textPrimary,
                side: BorderSide(color: isDark ? Colors.white24 : Colors.grey.shade300),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () async {
                Navigator.pop(dialogCtx);
                setState(() {
                  _messages.clear();
                });
                await ConversationService.instance.clearChatForMe(_conversationId);
                if (context.mounted) {
                  LajuToast.info(context, 'Riwayat chat berhasil dibersihkan untuk Anda');
                }
              },
              child: const Text('Untuk Saya', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.danger,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () async {
                Navigator.pop(dialogCtx);
                setState(() {
                  _messages.clear();
                });
                await ConversationService.instance.clearChatForAll(_conversationId);
                if (context.mounted) {
                  LajuToast.info(context, 'Pesan chat dihapus untuk kedua pihak');
                }
              },
              child: const Text('Hapus Semua', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
          ],
        );
      },
    );
  }

  PopupMenuItem<String> _buildMenuItem(
    String value,
    IconData icon,
    String title,
    bool isDark, {
    bool isDestructive = false,
  }) {
    final color = isDestructive ? AppColors.danger : (isDark ? Colors.white : const Color(0xFF1F2937));
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(
            icon,
            size: 19,
            color: isDestructive ? AppColors.danger : (isDark ? Colors.white70 : const Color(0xFF6B7280)),
          ),
          const SizedBox(width: 12),
          Text(
            title,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  void _addCurrentPeerToContacts() async {
    final peerId = widget.contactUserId;
    if (peerId == null || peerId.isEmpty) return;
    final contact = LajuContactItem(
      id: peerId,
      username: widget.title.replaceAll('@', ''),
      displayName: widget.title,
      avatarUrl: widget.avatarUrl,
      about: widget.contactAbout,
      phoneNumber: widget.contactPhone,
      addedAt: DateTime.now(),
    );
    await AccountController.instance.addSavedContact(contact);
    if (mounted) {
      setState(() {});
      LajuToast.success(context, 'Berhasil menambahkan ke kontak personal');
    }
  }

  void _blockCurrentPeer() async {
    await AccountController.instance.addBlockedContact(widget.title);
    if (mounted) {
      LajuToast.info(context, '${widget.title} telah diblokir');
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF0B1015) : const Color(0xFFF3F4F6),
      appBar: _isSearching
          ? LajuGlassAppBar(
              titleSpacing: 0,
              leading: IconButton(
                icon: Icon(Icons.arrow_back_rounded, color: isDark ? Colors.white : const Color(0xFF374151)),
                onPressed: () {
                  setState(() {
                    _isSearching = false;
                    _inChatSearchController.clear();
                    _inChatSearchQuery = '';
                  });
                },
              ),
              title: TextField(
                controller: _inChatSearchController,
                autofocus: true,
                style: TextStyle(
                  color: isDark ? Colors.white : const Color(0xFF0F172A),
                  fontSize: 15,
                ),
                decoration: InputDecoration(
                  hintText: 'Cari dalam obrolan...',
                  hintStyle: TextStyle(
                    color: isDark ? AppColors.darkTextSecondary : const Color(0xFF9CA3AF),
                    fontSize: 14,
                  ),
                  border: InputBorder.none,
                ),
                onChanged: (val) {
                  setState(() {
                    _inChatSearchQuery = val.trim();
                  });
                },
              ),
              actions: [
                if (_inChatSearchController.text.isNotEmpty)
                  IconButton(
                    icon: Icon(Icons.close_rounded, size: 20, color: isDark ? Colors.white70 : const Color(0xFF6B7280)),
                    onPressed: () {
                      _inChatSearchController.clear();
                      setState(() => _inChatSearchQuery = '');
                    },
                  ),
              ],
            )
          : LajuGlassAppBar(
              titleSpacing: 0,
              title: GestureDetector(
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => UserProfileScreen(
                        contactName: widget.title,
                        userId: widget.contactUserId,
                        conversationId: _conversationId,
                        phone: widget.contactPhone,
                        status: widget.contactAbout,
                        trustScore: widget.contactTrustScore,
                        isOnline: _isCurrentPeerOnline,
                        isVerified: true,
                        safetyNumber: _derivedSafetyNumber,
                        avatarUrl: widget.avatarUrl,
                      ),
                    ),
                  ).then((val) {
                    if (val == 'search') {
                      setState(() => _isSearching = true);
                    }
                  });
                },
                child: Row(
                  children: [
                    AnimatedBuilder(
                      animation: Listenable.merge([
                        ConversationService.instance.conversationsNotifier,
                        ConversationService.instance.peerOnlineStatusNotifier,
                      ]),
                      builder: (context, _) {
                        return ModernAvatar(
                          name: widget.title,
                          imagePath: widget.avatarUrl,
                          radius: 19,
                          isOnline: _isCurrentPeerOnline && PrivacyController.instance.isOnlineVisible,
                          showOfflineDot: true,
                          isVerified: true,
                          heroTag: widget.conversationId.isNotEmpty ? 'avatar_${widget.conversationId}' : null,
                        );
                      },
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  widget.title,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: isDark ? Colors.white : const Color(0xFF0F172A),
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if ((_chatDisappearingTimer != null && _chatDisappearingTimer != 'Off') ||
                                  (PrivacyController.instance.disappearingTimer != 'Off')) ...[
                                const SizedBox(width: 5),
                                Icon(
                                  Icons.timer_outlined,
                                  size: 13.5,
                                  color: isDark ? AppColors.primaryLight : AppColors.primary,
                                ),
                              ],
                            ],
                          ),
                          ValueListenableBuilder<Map<String, bool>>(
                            valueListenable: ConversationService.instance.typingStatusNotifier,
                            builder: (context, typings, _) {
                              final realId = ConversationService.instance.resolveConversationId(_conversationId);
                              final isTyping = typings[_conversationId] == true ||
                                  typings[widget.conversationId] == true ||
                                  typings[realId] == true ||
                                  (widget.contactUserId != null && typings[widget.contactUserId!] == true);
                              if (isTyping) {
                                return const Text(
                                  'sedang mengetik...',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppColors.primary,
                                    fontWeight: FontWeight.w600,
                                    fontStyle: FontStyle.italic,
                                  ),
                                );
                              }
                              if (!PrivacyController.instance.isOnlineVisible) {
                                return Text(
                                  'Pesan Terlindungi',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: isDark ? Colors.white38 : const Color(0xFF94A3B8),
                                    fontWeight: FontWeight.w500,
                                  ),
                                );
                              }
                              return AnimatedBuilder(
                                animation: Listenable.merge([
                                  ConversationService.instance.conversationsNotifier,
                                  ConversationService.instance.peerOnlineStatusNotifier,
                                ]),
                                builder: (context, _) {
                                  final isPeerOnline = _isCurrentPeerOnline;
                                  final statusColor = isPeerOnline ? const Color(0xFF10B981) : const Color(0xFF94A3B8);
                                  final statusText = isPeerOnline ? 'Online' : 'Offline';

                                  return Row(
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: statusColor,
                                          shape: BoxShape.circle,
                                          boxShadow: isPeerOnline
                                              ? const [
                                                  BoxShadow(
                                                    color: Color(0xFF10B981),
                                                    blurRadius: 4,
                                                  ),
                                                ]
                                              : null,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        statusText,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: statusColor,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                IconButton(
                  icon: Icon(Icons.call_rounded, size: 21, color: isDark ? Colors.white : const Color(0xFF374151)),
                  onPressed: () => _startCall(false),
                  tooltip: 'Voice Call',
                ),
                IconButton(
                  icon: Icon(Icons.videocam_rounded, size: 23, color: isDark ? Colors.white : const Color(0xFF374151)),
                  onPressed: () => _startCall(true),
                  tooltip: 'Video Call',
                ),
                PopupMenuButton<String>(
                  color: isDark ? AppColors.darkSurfaceElevated : Colors.white,
                  icon: Icon(Icons.more_vert_rounded, color: isDark ? Colors.white : const Color(0xFF374151)),
                  onSelected: (value) async {
                    switch (value) {
                      case 'contact':
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => UserProfileScreen(
                              contactName: widget.title,
                              userId: widget.contactUserId,
                              conversationId: _conversationId,
                              phone: widget.contactPhone,
                              status: widget.contactAbout,
                              trustScore: widget.contactTrustScore,
                              isOnline: _isCurrentPeerOnline,
                              isVerified: true,
                              safetyNumber: _derivedSafetyNumber,
                              avatarUrl: widget.avatarUrl,
                            ),
                          ),
                        ).then((val) {
                          if (val == 'search') {
                            setState(() => _isSearching = true);
                          }
                        });
                        break;
                      case 'media':
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => ChatMediaGalleryScreen(
                              chatTitle: widget.title,
                              conversationId: _conversationId,
                              messages: _messages,
                            ),
                          ),
                        );
                        break;
                      case 'search':
                        setState(() => _isSearching = true);
                        break;
                      case 'wallpaper':
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => WallpaperSettingsScreen(
                              chatId: _conversationId,
                              chatTitle: widget.title,
                            ),
                          ),
                        );
                        break;
                      case 'disappearing':
                        final effectiveTimer = _chatDisappearingTimer ?? PrivacyController.instance.disappearingTimer;
                        final res = await Navigator.push<String>(
                          context,
                          MaterialPageRoute(
                            builder: (context) => DisappearingMessagesScreen(initialTimer: effectiveTimer),
                          ),
                        );
                        if (res != null && mounted) {
                          setState(() {
                            _chatDisappearingTimer = res;
                          });
                          int? seconds;
                          if (res == '24 hours') seconds = 86400;
                          else if (res == '7 days') seconds = 604800;
                          else if (res == '90 days') seconds = 7776000;
                          await ConversationService.instance.updateConversationDisappearingTimer(_conversationId, seconds);
                        }
                        break;
                      case 'verify':
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => KeyVerificationScreen(
                              contactName: widget.title,
                              peerUserId: widget.contactUserId,
                              safetyNumber: _derivedSafetyNumber,
                            ),
                          ),
                        );
                        break;
                      case 'clear':
                        _confirmClearChat(context, isDark);
                        break;
                    }
                  },
                  itemBuilder: (context) => [
                    _buildMenuItem('contact', Icons.person_outline_rounded, 'Lihat Kontak', isDark),
                    _buildMenuItem('media', Icons.perm_media_outlined, 'Media & Lampiran', isDark),
                    _buildMenuItem('search', Icons.search_rounded, 'Cari Pesan', isDark),
                    _buildMenuItem('wallpaper', Icons.wallpaper_rounded, 'Wallpaper Chat', isDark),
                    _buildMenuItem('disappearing', Icons.timer_outlined, 'Pesan Sementara', isDark),
                    _buildMenuItem('verify', Icons.verified_user_outlined, 'Kunci Keamanan', isDark),
                    const PopupMenuDivider(height: 1),
                    _buildMenuItem('clear', Icons.delete_sweep_outlined, 'Bersihkan Chat', isDark, isDestructive: true),
                  ],
                ),
              ],
            ),
      body: ListenableBuilder(
        listenable: ChatAppearanceController.instance,
        builder: (context, _) {
          final isDark = ThemeModeController.instance.isDarkMode(context);
          final chatWallpaperId = ChatAppearanceController.instance.getChatWallpaper(_conversationId);
          final activeWallpaper = ChatAppearanceController.instance.findWallpaper(chatWallpaperId);

          final screenSize = MediaQuery.sizeOf(context);

          // Clean neutral default background canvas when no wallpaper is selected
          final defaultCanvasColor = isDark ? const Color(0xFF0B141A) : const Color(0xFFEFEAE2);

          return Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              // Fixed Background Layer (Clean Canvas or Configured Wallpaper)
              Positioned(
                top: 0,
                left: 0,
                width: screenSize.width,
                height: screenSize.height,
                child: Container(
                  decoration: BoxDecoration(
                    color: activeWallpaper != null ? activeWallpaper.backgroundColor : defaultCanvasColor,
                    gradient: activeWallpaper != null && activeWallpaper.category == 'GRADIENT'
                        ? LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              activeWallpaper.backgroundColor,
                              activeWallpaper.backgroundColor.withValues(alpha: 0.75),
                              const Color(0xFF0F172A),
                            ],
                          )
                        : null,
                  ),
                ),
              ),

              // Remote Wallpaper Image from Backoffice if present
              if (activeWallpaper != null && activeWallpaper.hasRemoteImage)
                Positioned(
                  top: 0,
                  left: 0,
                  width: screenSize.width,
                  height: screenSize.height,
                  child: LajuCachedImage(
                    imageUrlOrPath: activeWallpaper.remoteImageUrl,
                    width: screenSize.width,
                    height: screenSize.height,
                    fit: BoxFit.cover,
                    alignment: Alignment.topCenter,
                    placeholder: const SizedBox(),
                    errorWidget: const SizedBox(),
                    fadeDuration: const Duration(milliseconds: 250),
                  ),
                ),

              // Messages & Input Bar
              Column(
                children: [
                  // Privacy Safety Banner for Non-Saved Contact
                  if (!widget.isGroup &&
                      widget.contactUserId != null &&
                      widget.contactUserId!.isNotEmpty &&
                      !AccountController.instance.isContactSaved(widget.contactUserId!))
                    Container(
                      margin: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1E293B) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? Colors.amber.withValues(alpha: 0.3) : Colors.amber.shade200,
                          width: 1,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.shield_outlined,
                                size: 18,
                                color: Colors.amber.shade700,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Pengguna ini belum terdaftar di kontak personal Anda.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: isDark ? Colors.white : const Color(0xFF1E293B),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton(
                                style: TextButton.styleFrom(
                                  foregroundColor: Colors.red.shade400,
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: _blockCurrentPeer,
                                child: const Text('Blokir', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primary,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                ),
                                icon: const Icon(Icons.person_add_rounded, size: 14),
                                label: const Text('Tambah Kontak', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                                onPressed: _addCurrentPeerToContacts,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                  // Message List
                  Expanded(
                    child: _messages.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 32),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                                decoration: BoxDecoration(
                                  color: (isDark ? const Color(0xFF0F172A) : Colors.white).withValues(alpha: 0.85),
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                    color: isDark ? Colors.white12 : Colors.black12,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.05),
                                      blurRadius: 10,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.lock_rounded, size: 22, color: AppColors.primary),
                                    const SizedBox(height: 8),
                                    Text(
                                      'End-to-End Encrypted',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                        color: isDark ? Colors.white : const Color(0xFF111827),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Pesan dan obrolan diamankan dengan enkripsi end-to-end. Tidak ada pihak luar yang dapat membaca atau mendengarkannya.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: isDark ? Colors.white70 : const Color(0xFF4B5563),
                                        height: 1.4,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        : Builder(
                            builder: (context) {
                              final displayedMsgs = _isSearching && _inChatSearchQuery.isNotEmpty
                                  ? _messages
                                      .where((m) => m.content
                                          .toLowerCase()
                                          .contains(_inChatSearchQuery.toLowerCase()))
                                      .toList()
                                  : _messages;

                              if (displayedMsgs.isEmpty && _isSearching) {
                                return Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.search_off_rounded, size: 48, color: isDark ? Colors.white38 : Colors.black26),
                                        const SizedBox(height: 12),
                                        Text(
                                          'Tidak ada pesan yang cocok',
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                            color: isDark ? Colors.white : const Color(0xFF1E293B),
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '"$_inChatSearchQuery"',
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: isDark ? AppColors.darkTextSecondary : const Color(0xFF64748B),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }

                              final idToIndex = <String, int>{
                                for (int i = 0; i < displayedMsgs.length; i++) displayedMsgs[i].id: i,
                              };

                              return ListView.builder(
                                key: const PageStorageKey('chat_messages_list'),
                                controller: _scrollController,
                                cacheExtent: 700.0,
                                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                                itemCount: displayedMsgs.length,
                                findChildIndexCallback: (Key key) {
                                  if (key is ValueKey<String>) {
                                    return idToIndex[key.value];
                                  }
                                  return null;
                                },
                                itemBuilder: (context, index) {
                                  final msg = displayedMsgs[index];
                                  final isFirstOrDiffDay = index == 0 ||
                                      !DateHelper.isSameDay(msg.timestamp, displayedMsgs[index - 1].timestamp);

                                  final isSameSenderAsPrev = index > 0 &&
                                      !isFirstOrDiffDay &&
                                      displayedMsgs[index - 1].isOutgoing == msg.isOutgoing;
                                  final topMargin = isSameSenderAsPrev ? 1.0 : 4.0;

                                  final bubble = ChatBubble(
                                    message: msg,
                                    isGroup: widget.isGroup,
                                    topMargin: topMargin,
                                    bottomMargin: 1.0,
                                    onReactionSelected: (emoji) => _handleReaction(msg, emoji),
                                    onReply: _handleReply,
                                    onEdit: _handleEditMessage,
                                    onRecall: () async {
                                      final msgToRecall = displayedMsgs[index];
                                      final ok = await ConversationService.instance.recallMessage(
                                        msgToRecall.id,
                                        _conversationId,
                                      );
                                      if (ok && mounted) {
                                        setState(() {
                                          final idx = _messages.indexWhere((m) => m.id == msgToRecall.id);
                                          if (idx != -1) {
                                            _messages[idx] = _messages[idx].copyWith(
                                              content: '__DELETED_FOR_EVERYONE__',
                                              isDeleted: true,
                                            );
                                          }
                                        });
                                        LajuToast.success(context, 'Pesan berhasil ditarik');
                                      }
                                    },
                                    onDelete: () async {
                                      final msgToDelete = displayedMsgs[index];
                                      setState(() => _messages.removeWhere((m) => m.id == msgToDelete.id));
                                      await ConversationService.instance.deleteMessageForMe(
                                        msgToDelete.id,
                                        _conversationId,
                                      );
                                    },
                                  );

                                  if (isFirstOrDiffDay) {
                                    return RepaintBoundary(
                                      key: ValueKey(msg.id),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          _buildDateDivider(msg.timestamp, isDark),
                                          bubble,
                                        ],
                                      ),
                                    );
                                  }
                                  return RepaintBoundary(
                                    key: ValueKey(msg.id),
                                    child: bubble,
                                  );
                                },
                              );
                            },
                          ),
                  ),

                  // Custom Input Bar or Blocked Contact Banner
                  ListenableBuilder(
                    listenable: AccountController.instance,
                    builder: (context, _) {
                      final accountCtrl = AccountController.instance;
                      final isBlocked = accountCtrl.isContactBlocked(widget.title) ||
                          (widget.contactUserId != null && accountCtrl.isContactBlocked(widget.contactUserId!)) ||
                          (widget.contactPhone != null && accountCtrl.isContactBlocked(widget.contactPhone!));
                      if (isBlocked) {
                        return Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                          decoration: BoxDecoration(
                            color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9),
                            border: Border(
                              top: BorderSide(
                                color: isDark ? Colors.white10 : Colors.black12,
                              ),
                            ),
                          ),
                          child: SafeArea(
                            top: false,
                            child: Row(
                              children: [
                                const Icon(Icons.block_rounded, color: Color(0xFFDC2626), size: 20),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'Kontak ini telah diblokir.',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: isDark ? Colors.white70 : const Color(0xFF4B5563),
                                    ),
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    foregroundColor: AppColors.primary,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  onPressed: () {
                                    if (widget.contactUserId != null) {
                                      accountCtrl.removeBlockedContact(widget.contactUserId!);
                                    }
                                    accountCtrl.removeBlockedContact(widget.title);
                                    LajuToast.info(context, 'Blokir telah dibuka');
                                  },
                                  child: const Text('Buka Blokir', style: TextStyle(fontWeight: FontWeight.w700)),
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      return ChatInputBar(
                        onSend: _sendMessage,
                        onAttach: _openAttachmentMenu,
                        onStickerTap: _openStickerPicker,
                        onSendVoiceNote: _handleSendVoiceNote,
                        replyingTo: _replyingTo,
                        onCancelReply: _cancelReply,
                        editingMessage: _editingMessage,
                        onCancelEdit: _cancelEdit,
                        onConfirmEdit: _confirmEditMessage,
                        onScheduleMessage: (text) => _openScheduleMessageComposer(initialText: text),
                        scheduledCount: _scheduledMessages.length,
                        onOpenScheduledMessages: _openScheduledMessagesSheet,
                        onTypingChanged: (isTyping) {
                          ConversationService.instance.sendTypingStatus(_conversationId, isTyping);
                        },
                      );
                    },
                  ),
                ],
              ),

              // Scroll-to-bottom Floating Action Button (WhatsApp style)
              if (_showScrollToBottom)
                Positioned(
                  right: 16,
                  bottom: 74,
                  child: Material(
                    color: isDark ? const Color(0xFF1E293B) : Colors.white,
                    elevation: 6,
                    shadowColor: Colors.black38,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: _scrollToBottom,
                      child: Container(
                        width: 40,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isDark ? Colors.white12 : Colors.black12,
                            width: 1,
                          ),
                        ),
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 26,
                          color: isDark ? AppColors.cyan : AppColors.primary,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
