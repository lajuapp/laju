import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import '../../../../core/core.dart';
import '../../domain/models/message_model.dart';
import '../../domain/models/group_plan_model.dart';
import '../../domain/models/scheduled_message_model.dart';
import '../../domain/services/group_plan_service.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/chat_input_bar.dart';
import '../widgets/pinned_messages_banner.dart';
import '../widgets/create_group_plan_sheet.dart';
import '../widgets/schedule_message_sheet.dart';
import '../../../location/presentation/screens/share_location_screen.dart';
import '../../../calls/presentation/screens/active_group_call_screen.dart';
import '../widgets/attachment_bottom_sheet.dart';
import '../../../conversations/presentation/screens/group_profile_screen.dart';

import '../../../conversations/domain/group_controller.dart';
import '../../../conversations/domain/conversation_service.dart';
import '../../../settings/presentation/screens/wallpaper_settings_screen.dart';
import '../../../../core/services/voice_note_service.dart';
import 'disappearing_messages_screen.dart';
import 'image_preview_send_screen.dart';
import 'document_preview_send_screen.dart';
import 'group_plans_hub_screen.dart';
import '../widgets/sticker_picker_sheet.dart';
import '../../domain/models/sticker_model.dart';
import 'chat_media_gallery_screen.dart';

class GroupChatScreen extends StatefulWidget {
  final String groupId;
  final String? groupName;
  final String? avatarUrl;

  const GroupChatScreen({
    super.key,
    this.groupId = 'grp-1',
    this.groupName,
    this.avatarUrl,
  });

  @override
  State<GroupChatScreen> createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen> {
  final ScrollController _scrollController = ScrollController();
  MessageModel? _replyingTo;
  MessageModel? _editingMessage;
  List<MessageModel> _messages = [];
  Timer? _pollTimer;
  StreamSubscription<MessageModel>? _rtMsgSub;
  StreamSubscription<Map<String, String>>? _rtDelSub;
  StreamSubscription<Map<String, String>>? _rtReadSub;
  StreamSubscription<String>? _rtPurgedSub;
  StreamSubscription<String>? _rtGroupDeletedSub;
  StreamSubscription<Map<String, dynamic>>? _rtWsEventSub;
  List<ScheduledMessageModel> _scheduledMessages = [];
  bool _showScrollToBottom = false;

  DateTime? _lastClearedAt;

  bool _isSearching = false;
  final TextEditingController _inGroupSearchController = TextEditingController();
  String _inGroupSearchQuery = '';
  bool _initialScrollDone = false;
  bool _initialLoaded = false;
  final DateTime _screenOpenedAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    ConversationService.instance.currentActiveConversationId = widget.groupId;
    final mem = ConversationService.instance.getMemoryMessages(widget.groupId);
    if (mem != null) {
      _messages = List<MessageModel>.from(mem);
    }

    _rtWsEventSub = ChatWebSocketService.instance.eventStream.listen((ev) {
      if (!mounted) return;
      if (ev['type'] == 'SCHEDULED_MESSAGE_SENT') {
        final convId = ev['conversationId']?.toString() ?? '';
        final realId = ConversationService.instance.resolveConversationId(widget.groupId);
        if (convId == widget.groupId || convId == realId) {
          _loadScheduledMessages();
          _syncMessages(incremental: true);
        }
      }
    });

    // Listen to 0ms instant real-time message stream from WebSocket
    _rtMsgSub = ConversationService.instance.realtimeMessageStream.listen((msg) {
      if (!mounted) return;
      final realId = ConversationService.instance.resolveConversationId(widget.groupId);
      if (msg.conversationId == widget.groupId || msg.conversationId == realId) {
        ConversationService.instance.markConversationAsRead(widget.groupId);
        _mergeAndSetMessages([msg]);
      }
    });

    _rtDelSub = ConversationService.instance.realtimeMessageDeletedStream.listen((event) {
      if (!mounted) return;
      final cId = event['conversationId'];
      final mId = event['messageId'];
      if (cId == widget.groupId && mId != null) {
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

    _rtPurgedSub = ConversationService.instance.realtimePurgedStream.listen((cId) {
      if (!mounted) return;
      if (cId == widget.groupId) {
        setState(() {
          _messages.clear();
        });
      }
    });

    _rtReadSub = ConversationService.instance.realtimeMessageReadStream.listen((event) {
      if (!mounted) return;
      final cId = event['conversationId'] ?? '';
      final mId = event['messageId'] ?? '';
      if (mId.isNotEmpty && (cId.isEmpty || cId == widget.groupId)) {
        final idx = _messages.indexWhere((m) => m.id == mId);
        if (idx != -1 && _messages[idx].status != MessageDeliveryStatus.read) {
          setState(() {
            _messages[idx] = _messages[idx].copyWith(status: MessageDeliveryStatus.read);
          });
        }
      }
    });

    _rtGroupDeletedSub = ConversationService.instance.realtimeGroupDeletedStream.listen((cId) {
      if (!mounted) return;
      if (cId == widget.groupId) {
        Navigator.of(context).popUntil((route) => route.isFirst);
        LajuToast.info(context, 'Grup ini telah dihapus oleh pemilik');
      }
    });

    ChatWebSocketService.instance.isConnectedNotifier.addListener(_onWsConnectionChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      runAfterRouteTransition(context, _onRouteTransitionCompleted);
    });
  }

  void _onRouteTransitionCompleted() {
    if (!mounted) return;
    ChatWebSocketService.instance.connect();
    PushNotificationService.setActiveConversation(widget.groupId);
    PushNotificationService.cancelMessageNotification(widget.groupId);
    ConversationService.instance.markConversationAsRead(widget.groupId);
    _loadMessages();
    _loadScheduledMessages();
    GroupPlanService.instance.loadPins(widget.groupId);
    GroupPlanService.instance.loadPlans(widget.groupId);
    GroupController.instance.fetchGroupFromBackend(widget.groupId);
    _startPolling();
  }

  void _onWsConnectionChanged() {
    if (!mounted) return;
    _startPolling();
    if (ChatWebSocketService.instance.isConnected) {
      _syncMessages(incremental: true);
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    // ListView is reversed: offset 0.0 is the bottom (newest messages)
    final show = _scrollController.offset > 280;
    if (show != _showScrollToBottom) {
      setState(() {
        _showScrollToBottom = show;
      });
    }
  }

  void _scrollToBottom({bool immediate = false}) {
    if (!_scrollController.hasClients) return;
    if (_scrollController.offset <= 1.0) return;
    if (immediate) {
      _scrollController.jumpTo(0.0);
    } else {
      _scrollController.animateTo(
        0.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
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

  @override
  void dispose() {
    ConversationService.instance.sendTypingStatus(widget.groupId, false);
    ConversationService.instance.setTyping(widget.groupId, false);
    ConversationService.instance.markConversationAsRead(widget.groupId);
    if (ConversationService.instance.currentActiveConversationId == widget.groupId) {
      ConversationService.instance.currentActiveConversationId = null;
    }
    _pollTimer?.cancel();
    _rtMsgSub?.cancel();
    _rtDelSub?.cancel();
    _rtReadSub?.cancel();
    _rtPurgedSub?.cancel();
    _rtGroupDeletedSub?.cancel();
    _rtWsEventSub?.cancel();
    ChatWebSocketService.instance.isConnectedNotifier.removeListener(_onWsConnectionChanged);

    _inGroupSearchController.dispose();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _loadMessages() async {
    // Step 1: Load from SQLite cache instantly (offline-ready)
    final cached = await ConversationService.instance.getMessagesFromCache(widget.groupId);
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

  void _markIncomingAsRead(List<MessageModel> msgs) {
    ConversationService.instance.markConversationAsRead(widget.groupId);
    final unreadIds = <String>[];
    for (final m in msgs) {
      if (!m.isOutgoing && m.status != MessageDeliveryStatus.read) {
        unreadIds.add(m.id);
      }
    }
    if (unreadIds.isNotEmpty) {
      ConversationService.instance.markMessagesReadBatch(widget.groupId, unreadIds);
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
      final useIncremental = incremental && !isInitialLoad;
      final msgs = await ConversationService.instance.fetchMessages(
        widget.groupId,
        incremental: useIncremental,
      );
      if (!mounted) return;

      final prefs = await SharedPreferences.getInstance();
      final clearedStr = prefs.getString('laju_chat_cleared_at_${widget.groupId}');
      if (clearedStr != null) {
        _lastClearedAt = DateTime.tryParse(clearedStr);
      }

      if (msgs.isEmpty) {
        if (!useIncremental && _messages.isNotEmpty) {
          setState(() {
            _messages.clear();
          });
          ConversationService.instance.updateMemoryMessages(widget.groupId, []);
        }
      } else {
        _mergeAndSetMessages(msgs, isInitialLoad: isInitialLoad || !_initialLoaded);
      }
    } catch (_) {}
  }

  void _mergeAndSetMessages(List<MessageModel> incoming, {bool isInitialLoad = false}) {
    if (!mounted) return;
    if (incoming.isEmpty) {
      if (_messages.isNotEmpty) {
        setState(() {
          _messages.clear();
        });
      }
      return;
    }

    // Filter current base messages to exclude anything timestamped before the most recent clear/purge
    List<MessageModel> currentBase = _messages;
    if (_lastClearedAt != null) {
      currentBase = _messages.where((m) => m.timestamp.isAfter(_lastClearedAt!)).toList();
    }

    final existingIds = currentBase.map((m) => m.id).toSet();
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

    final combined = List<MessageModel>.from(currentBase)..addAll(incoming);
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
      ConversationService.instance.updateMemoryMessages(widget.groupId, merged);
      _markIncomingAsRead(merged);
      if (!_initialScrollDone) {
        _initialScrollDone = true;
        _scrollToBottom(immediate: true);
      } else {
        Future.delayed(const Duration(milliseconds: 50), _scrollToBottom);
      }
    } else {
      ConversationService.instance.updateMemoryMessages(widget.groupId, merged);
      if (!_initialScrollDone && merged.isNotEmpty) {
        _initialScrollDone = true;
        _scrollToBottom(immediate: true);
      }
    }

    if (hasNewIncoming) {
      LajuSoundService.playInChatIncomingChime();
    }
  }

  void _sendMessage(String text) async {
    ConversationService.instance.sendTypingStatus(widget.groupId, false);
    LajuSoundService.playOutgoingTone();
    final localId = 'g-${DateTime.now().millisecondsSinceEpoch}';
    final replyingToMsg = _replyingTo;
    final localMsg = MessageModel(
      id: localId,
      clientMessageId: localId,
      conversationId: widget.groupId,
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

    final sent = await ConversationService.instance.sendMessage(
      conversationId: widget.groupId,
      text: text,
      clientMessageId: localId,
      replyTo: replyingToMsg,
    );

    if (mounted) {
      setState(() {
        final idx = _messages.indexWhere((m) => m.id == localId || m.clientMessageId == localId);
        if (idx != -1) {
          if (sent != null) {
            _messages[idx] = sent;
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
      conversationId: widget.groupId,
      senderName: 'You',
      content: 'Voice Message (${result.formattedDuration})',
      timestamp: DateTime.now(),
      isOutgoing: true,
      contentType: MessageContentType.voiceNote,
      attachmentName: 'Group Voice Note (${result.formattedDuration})',
      attachmentSize: result.formattedDuration,
      attachmentPath: result.filePath,
      status: MessageDeliveryStatus.sending,
    );

    setState(() {
      _messages.add(voiceMsg);
    });

    await LocalDatabase.instance.insertSentMessage(voiceMsg);

    final sent = await ConversationService.instance.sendMessage(
      conversationId: widget.groupId,
      text: 'Voice Message (${result.formattedDuration})',
      clientMessageId: voiceMsg.id,
      messageType: 'AUDIO',
      attachmentPath: result.filePath,
      attachmentName: voiceMsg.attachmentName,
      attachmentSize: result.formattedDuration,
    );

    if (mounted && sent != null) {
      setState(() {
        final idx = _messages.indexWhere((m) => m.id == voiceMsg.id);
        if (idx != -1) {
          _messages[idx] = _messages[idx].copyWith(
            id: sent.id,
            status: sent.status,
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
        LajuToast.info(context, 'Pesan grup berhasil diperbarui (diedit)');
      }
    }
  }

  List<GroupMemberOption> _getGroupMemberOptions() {
    final group = GroupController.instance.getGroup(widget.groupId);
    if (group == null) return const [];
    return group.members
        .where((m) => m.id.isNotEmpty && m.id != 'm-you')
        .map((m) => GroupMemberOption(userId: m.id, username: m.name))
        .toList();
  }

  void _jumpToMessage(String messageId) {
    final idx = _messages.indexWhere((m) => m.id == messageId);
    if (idx != -1 && _scrollController.hasClients) {
      // ListView is reversed: oldest (idx=0) is at maxScrollExtent, newest is at 0.0
      final ratio = _messages.length > 1 ? 1.0 - (idx / (_messages.length - 1)) : 0.0;
      final target = (_scrollController.position.maxScrollExtent * ratio).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _handleAddMessageToChecklist(String itemText) async {
    final existing = GroupPlanService.instance
        .plansNotifier(widget.groupId)
        .value
        .where((p) => p.type == GroupPlanType.checklist && p.status == GroupPlanStatus.active)
        .toList();

    if (existing.isEmpty) {
      await CreateGroupPlanSheet.show(
        context,
        conversationId: widget.groupId,
        type: GroupPlanType.checklist,
        members: _getGroupMemberOptions(),
        prefilledItemText: itemText,
      );
      return;
    }

    final isDark = ThemeModeController.instance.isDarkMode(context);
    final chosenPlanId = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        margin: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E293B) : Colors.white,
          borderRadius: BorderRadius.circular(20),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ctx.tr('groupPlanAddToChecklist'),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white : const Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 8),
                ...existing.map((p) => ListTile(
                      leading: const Icon(Icons.checklist_rounded, color: Color(0xFF10B981)),
                      title: Text(p.title, style: TextStyle(color: isDark ? Colors.white : const Color(0xFF111827))),
                      subtitle: Text('${p.checklistDoneCount}/${p.checklistTotalCount} ${ctx.tr('groupPlanCompletedCountSuffix')}'),
                      onTap: () => Navigator.pop(ctx, p.id),
                    )),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.add_circle_outline_rounded, color: AppColors.primary),
                  title: Text(ctx.tr('groupPlanCreateNewChecklist'), style: TextStyle(color: isDark ? Colors.white : const Color(0xFF111827))),
                  onTap: () => Navigator.pop(ctx, '__NEW__'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (!mounted || chosenPlanId == null) return;
    if (chosenPlanId == '__NEW__') {
      await CreateGroupPlanSheet.show(
        context,
        conversationId: widget.groupId,
        type: GroupPlanType.checklist,
        members: _getGroupMemberOptions(),
        prefilledItemText: itemText,
      );
    } else {
      final updated = await GroupPlanService.instance.addChecklistItem(
        widget.groupId,
        chosenPlanId,
        itemText,
      );
      if (mounted && updated != null) {
        LajuToast.success(context, '${context.tr('groupPlanAddedToChecklist')}: "${updated.title}"');
      }
    }
  }

  Future<void> _openQuickLiveLocationShare() async {
    final loc = await Navigator.push<LocationData>(
      context,
      MaterialPageRoute(builder: (_) => const ShareLocationScreen()),
    );
    if (loc == null || !mounted) return;
    final locId = 'loc-${DateTime.now().millisecondsSinceEpoch}';
    final locJson = loc.toJson();
    final locMsg = MessageModel(
      id: locId,
      clientMessageId: locId,
      conversationId: widget.groupId,
      senderName: 'You',
      content: locJson,
      attachmentName: loc.name,
      attachmentSize: loc.address,
      timestamp: DateTime.now(),
      isOutgoing: true,
      contentType: MessageContentType.location,
      status: MessageDeliveryStatus.sending,
    );
    setState(() => _messages.add(locMsg));
    await LocalDatabase.instance.insertSentMessage(locMsg);
    final sent = await ConversationService.instance.sendMessage(
      conversationId: widget.groupId,
      text: locJson,
      clientMessageId: locId,
      messageType: 'LOCATION',
      attachmentName: loc.name,
      attachmentSize: loc.address,
    );
    if (mounted && sent != null) {
      setState(() {
        final idx = _messages.indexWhere((m) => m.id == locId || m.clientMessageId == locId);
        if (idx != -1) _messages[idx] = sent;
      });
      if (loc.isLive) {
        LocationService.instance.startLiveLocationSharing(
          conversationId: widget.groupId,
          messageId: sent.id,
          expiresAt: loc.liveExpiresAt ?? DateTime.now().add(Duration(minutes: loc.liveDurationMinutes ?? 60)),
          initialLocation: loc,
        );
      }
      _syncMessages(incremental: true);
    }
  }

  void _openAttachmentMenu() async {
    final result = await AttachmentBottomSheet.show(context, isGroup: true);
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
              recipientName: widget.groupName ?? 'Grup',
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
          conversationId: widget.groupId,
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
          conversationId: widget.groupId,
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
              recipientName: widget.groupName ?? 'Grup',
            ),
          ),
        );
        if (previewResult == null) return; // User cancelled

        final caption = previewResult.caption;
        final imgId = 'img-${DateTime.now().millisecondsSinceEpoch}';
        final imgMsg = MessageModel(
          id: imgId,
          clientMessageId: imgId,
          conversationId: widget.groupId,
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

        final sent = await ConversationService.instance.sendMessage(
          conversationId: widget.groupId,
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
              recipientName: widget.groupName ?? 'Grup',
            ),
          ),
        );
        if (previewResult == null || !mounted) return; // User cancelled

        final caption = previewResult.caption;
        final audId = 'aud-${DateTime.now().millisecondsSinceEpoch}';
        final audMsg = MessageModel(
          id: audId,
          clientMessageId: audId,
          conversationId: widget.groupId,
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
          conversationId: widget.groupId,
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
            conversationId: widget.groupId,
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
            conversationId: widget.groupId,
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
            conversationId: widget.groupId,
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
            conversationId: widget.groupId,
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
                conversationId: widget.groupId,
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
      } else if (result.type == AttachmentType.poll ||
          result.type == AttachmentType.checklist ||
          result.type == AttachmentType.event ||
          result.type == AttachmentType.splitBill) {
        final planType = switch (result.type) {
          AttachmentType.poll => GroupPlanType.poll,
          AttachmentType.checklist => GroupPlanType.checklist,
          AttachmentType.event => GroupPlanType.event,
          _ => GroupPlanType.splitBill,
        };
        final created = await CreateGroupPlanSheet.show(
          context,
          conversationId: widget.groupId,
          type: planType,
          members: _getGroupMemberOptions(),
        );
        if (created != null && mounted) {
          _syncMessages(incremental: true);
          Future.delayed(const Duration(milliseconds: 120), _scrollToBottom);
        }
      }
    }
  }

  Future<void> _loadScheduledMessages() async {
    final items = await ConversationService.instance.fetchScheduledMessages(widget.groupId);
    if (mounted) {
      setState(() {
        _scheduledMessages = items;
      });
    }
  }

  Future<bool> _openScheduleMessageComposer({String initialText = ''}) async {
    final draft = await ScheduleMessageSheet.show(
      context,
      recipientName: widget.groupName ?? 'Grup',
      initialText: initialText,
    );
    if (draft == null || !mounted) return false;

    final replyContext = _replyingTo;
    LajuToast.info(context, 'Menjadwalkan pesan...');
    final created = await ConversationService.instance.scheduleMessage(
      conversationId: widget.groupId,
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
      LajuToast.success(context, 'Pesan grup berhasil dijadwalkan');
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
      conversationId: widget.groupId,
      recipientName: widget.groupName ?? 'Grup',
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
      conversationId: widget.groupId,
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
      conversationId: widget.groupId,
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


  void _confirmClearChat(BuildContext context, bool isDark) {
    showDialog(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(
            context.tr('clearGroupChatConfirmTitle'),
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
              color: isDark ? Colors.white : const Color(0xFF0F172A),
            ),
          ),
          content: Text(
            context.tr('clearGroupChatConfirmDesc'),
            style: TextStyle(
              fontSize: 13.5,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(
                context.tr('cancel'),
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
                await ConversationService.instance.clearChatForMe(widget.groupId);
                if (context.mounted) {
                  LajuToast.info(context, context.tr('clearGroupChatSuccess'));
                }
              },
              child: Text(context.tr('clearGroupChatForMe'), style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (GroupController.instance.isCurrentUserAdmin(widget.groupId))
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
                  await ConversationService.instance.clearChatForAll(widget.groupId);
                  if (context.mounted) {
                    LajuToast.info(context, context.tr('clearGroupChatSuccess'));
                  }
                },
                child: Text(context.tr('clearGroupChatForAll'), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
          ],
        );

      },
    );
  }

  void _confirmDestructiveWipe(BuildContext context, bool isDark) {
    final pinController = TextEditingController();
    bool obscurePin = true;
    bool isWiping = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (dCtx, setDialogState) {
            return AlertDialog(
              backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: const BorderSide(color: AppColors.danger, width: 1.5),
              ),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: AppColors.danger.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.warning_amber_rounded, color: AppColors.danger, size: 22),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Hancurkan Chat Grup?',
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'PERINGATAN: Tindakan ini akan menghapus SEMUA riwayat obrolan grup ini secara permanen dari server dan semua perangkat anggota. Pesan tidak dapat dipulihkan.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C),
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Masukkan PIN Darurat untuk melanjutkan:',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: pinController,
                    keyboardType: TextInputType.number,
                    obscureText: obscurePin,
                    maxLength: 6,
                    autofocus: true,
                    enabled: !isWiping,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    style: TextStyle(
                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                      fontWeight: FontWeight.bold,
                      letterSpacing: 4.0,
                    ),
                    decoration: InputDecoration(
                      hintText: 'PIN (4-6 Digit)',
                      hintStyle: TextStyle(
                        color: isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8),
                        letterSpacing: 0,
                      ),
                      prefixIcon: const Icon(Icons.pin_rounded, color: AppColors.danger),
                      suffixIcon: IconButton(
                        icon: Icon(
                          obscurePin ? Icons.visibility_off : Icons.visibility,
                          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                          size: 20,
                        ),
                        onPressed: () {
                          setDialogState(() => obscurePin = !obscurePin);
                        },
                      ),
                      counterText: '',
                      filled: true,
                      fillColor: isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppColors.danger, width: 1.5),
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isWiping ? null : () => Navigator.pop(dialogCtx),
                  child: Text(
                    context.tr('cancel'),
                    style: TextStyle(
                      color: isDark ? Colors.white70 : const Color(0xFF64748B),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.danger,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: isWiping
                      ? null
                      : () async {
                          final pin = pinController.text.trim();
                          if (pin.length < 4 || pin.length > 6) {
                            LajuToast.error(context, context.tr('enterValidPin'));
                            return;
                          }

                          setDialogState(() => isWiping = true);

                          try {
                            await ConversationService.instance.destructiveWipeGroup(widget.groupId, pin);
                            if (mounted) {
                              setState(() {
                                _messages.clear();
                              });
                            }
                            if (dialogCtx.mounted) {
                              Navigator.pop(dialogCtx);
                            }
                            if (context.mounted) {
                              LajuToast.success(context, 'Riwayat obrolan grup berhasil dihancurkan untuk semua orang');
                            }
                          } catch (e) {
                            setDialogState(() => isWiping = false);
                            final msg = e.toString().replaceAll('Exception: ', '');
                            if (context.mounted) {
                              LajuToast.error(context, msg);
                            }
                          }
                        },
                  child: isWiping
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                      : const Text(
                          'Hancurkan Semua',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _confirmDeleteGroup(BuildContext context, bool isDark) {
    final pinController = TextEditingController();
    bool obscurePin = true;
    bool isDeleting = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (dCtx, setDialogState) {
            return AlertDialog(
              backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: const BorderSide(color: AppColors.danger, width: 1.5),
              ),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: AppColors.danger.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.delete_forever_rounded, color: AppColors.danger, size: 22),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      context.tr('deleteGroupConfirmTitle'),
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr('deleteGroupConfirmDesc'),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C),
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    context.tr('deleteGroupPinPrompt'),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: pinController,
                    keyboardType: TextInputType.number,
                    obscureText: obscurePin,
                    maxLength: 6,
                    autofocus: true,
                    enabled: !isDeleting,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    style: TextStyle(
                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                      fontWeight: FontWeight.bold,
                      letterSpacing: 4.0,
                    ),
                    decoration: InputDecoration(
                      hintText: '••••••',
                      hintStyle: TextStyle(
                        color: isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8),
                        letterSpacing: 4,
                      ),
                      prefixIcon: const Icon(Icons.pin_rounded, color: AppColors.danger),
                      suffixIcon: IconButton(
                        icon: Icon(
                          obscurePin ? Icons.visibility_off : Icons.visibility,
                          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                          size: 20,
                        ),
                        onPressed: () {
                          setDialogState(() => obscurePin = !obscurePin);
                        },
                      ),
                      counterText: '',
                      filled: true,
                      fillColor: isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(
                          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AppColors.danger, width: 1.5),
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isDeleting ? null : () => Navigator.pop(dialogCtx),
                  child: Text(
                    context.tr('cancel'),
                    style: TextStyle(
                      color: isDark ? Colors.white70 : const Color(0xFF64748B),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.danger,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: isDeleting
                      ? null
                      : () async {
                          final pin = pinController.text.trim();
                          if (pin.length < 4 || pin.length > 6) {
                            LajuToast.error(context, context.tr('enterValidPin'));
                            return;
                          }

                          setDialogState(() => isDeleting = true);

                          try {
                            await ConversationService.instance.deleteGroup(widget.groupId, pin);
                            if (dialogCtx.mounted) {
                              Navigator.pop(dialogCtx);
                            }
                            if (context.mounted) {
                              Navigator.pop(context);
                              LajuToast.success(context, context.tr('deleteGroupSuccess'));
                            }
                          } catch (e) {
                            setDialogState(() => isDeleting = false);
                            final msg = e.toString().replaceAll('Exception: ', '');
                            if (context.mounted) {
                              LajuToast.error(context, msg);
                            }
                          }
                        },
                  child: isDeleting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                  : Text(
                      context.tr('deleteGroup'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                ),
              ],
            );
          },
        );

      },
    );
  }


  void _confirmLeaveGroup(BuildContext context, bool isDark) {
    showDialog(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(
            context.tr('exitGroupConfirmTitle'),
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
              color: isDark ? Colors.white : const Color(0xFF0F172A),
            ),
          ),
          content: Text(
            context.tr('exitGroupConfirmDesc'),
            style: const TextStyle(
              fontSize: 13.5,
              color: Color(0xFFEF4444),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(
                context.tr('cancel'),
                style: TextStyle(
                  color: isDark ? Colors.white70 : const Color(0xFF64748B),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.danger,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () async {
                Navigator.pop(dialogCtx);
                await ConversationService.instance.leaveGroup(widget.groupId);
                if (context.mounted) {
                  Navigator.pop(context);
                  LajuToast.info(context, context.tr('leftGroupSuccess'));
                }
              },
              child: Text(
                context.tr('exitGroup'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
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

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);

    return AnimatedBuilder(
      animation: Listenable.merge([
        GroupController.instance,
        GroupController.instance.groupMembershipNotifier,
      ]),
      builder: (context, _) {
        final group = GroupController.instance.getGroup(widget.groupId);
        final displayName = (group?.name != null && group!.name.isNotEmpty)
            ? group.name
            : ((widget.groupName != null && widget.groupName!.isNotEmpty)
                ? widget.groupName!
                : context.tr('groupChat'));
        final memberCount = GroupController.instance.getMemberCount(widget.groupId) ?? (group?.members.length ?? 0);
        final isUserAdmin = GroupController.instance.isCurrentUserAdmin(widget.groupId);
        final isMember = GroupController.instance.groupMembershipNotifier.value[widget.groupId] ?? true;
        final canSend = (group == null || group.canSendMessages || isUserAdmin) && isMember;

        return Scaffold(
          backgroundColor: isDark ? const Color(0xFF0B1015) : const Color(0xFFF3F4F6),
          appBar: _isSearching
              ? AppBar(
                  titleSpacing: 0,
                  backgroundColor: isDark ? AppColors.darkSurface : Colors.white,
                  leading: IconButton(
                    icon: Icon(Icons.arrow_back_rounded, color: isDark ? Colors.white : const Color(0xFF374151)),
                    onPressed: () {
                      setState(() {
                        _isSearching = false;
                        _inGroupSearchController.clear();
                        _inGroupSearchQuery = '';
                      });
                    },
                  ),
                  title: TextField(
                    controller: _inGroupSearchController,
                    autofocus: true,
                    style: TextStyle(
                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                      fontSize: 15,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Cari dalam grup...',
                      hintStyle: TextStyle(
                        color: isDark ? AppColors.darkTextSecondary : const Color(0xFF9CA3AF),
                        fontSize: 14,
                      ),
                      border: InputBorder.none,
                    ),
                    onChanged: (val) {
                      setState(() {
                        _inGroupSearchQuery = val.trim();
                      });
                    },
                  ),
                  actions: [
                    if (_inGroupSearchController.text.isNotEmpty)
                      IconButton(
                        icon: Icon(Icons.close_rounded, size: 20, color: isDark ? Colors.white70 : const Color(0xFF6B7280)),
                        onPressed: () {
                          _inGroupSearchController.clear();
                          setState(() => _inGroupSearchQuery = '');
                        },
                      ),
                  ],
                )
              : AppBar(
                  titleSpacing: 0,
                  backgroundColor: isDark ? AppColors.darkSurface : Colors.white,
                  title: GestureDetector(
                    onTap: () async {
                      final effectiveAvatar = (group?.avatarPath != null && group!.avatarPath!.isNotEmpty)
                          ? group!.avatarPath
                          : widget.avatarUrl;
                      final action = await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => GroupProfileScreen(
                            groupId: widget.groupId,
                            groupName: displayName,
                            groupDescription: group?.description ?? '',
                            avatarUrl: effectiveAvatar,
                          ),
                        ),
                      );
                      if (action == 'search' && mounted) {
                        setState(() => _isSearching = true);
                      }
                    },
                    child: Row(
                      children: [
                        ModernAvatar(
                          name: displayName,
                          imagePath: (group?.avatarPath != null && group!.avatarPath!.isNotEmpty)
                              ? group!.avatarPath
                              : widget.avatarUrl,
                          radius: 19,
                          isVerified: true,
                          heroTag: widget.groupId.isNotEmpty ? 'avatar_${widget.groupId}' : null,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                displayName,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: isDark ? Colors.white : const Color(0xFF111827),
                                ),
                              ),
                              ListenableBuilder(
                                listenable: Listenable.merge([
                                  ConversationService.instance.typingStatusNotifier,
                                  ConversationService.instance.typingUserNamesNotifier,
                                ]),
                                builder: (context, _) {
                                  final realId = ConversationService.instance.resolveConversationId(widget.groupId);
                                  final isTyping = ConversationService.instance.typingStatusNotifier.value[widget.groupId] == true ||
                                      ConversationService.instance.typingStatusNotifier.value[realId] == true;
                                  final typingNames = ConversationService.instance.typingUserNamesNotifier.value[widget.groupId] ??
                                      ConversationService.instance.typingUserNamesNotifier.value[realId];
                                  if (isTyping) {
                                    final typingLabel = (typingNames != null && typingNames.isNotEmpty)
                                        ? '$typingNames sedang mengetik...'
                                        : 'sedang mengetik...';
                                    return Text(
                                      typingLabel,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppColors.primary,
                                        fontWeight: FontWeight.w600,
                                        fontStyle: FontStyle.italic,
                                      ),
                                    );
                                  }
                                  return Text(
                                    memberCount > 0
                                        ? '$memberCount ${context.tr('members')}'
                                        : context.tr('groupChat'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isDark ? AppColors.darkTextSecondary : const Color(0xFF6B7280),
                                    ),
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
                      icon: Icon(Icons.call_rounded, color: isDark ? Colors.white : const Color(0xFF111827)),
                      onPressed: () {
                        final curUserId = ApiClient.instance.userId;
                        final otherMembers = group?.members
                                .where((m) => m.id != 'm-you' && (curUserId == null || m.id != curUserId))
                                .toList() ??
                            [];
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => ActiveGroupCallScreen(
                              groupName: displayName,
                              initialParticipants: otherMembers.map((m) => m.name).toList(),
                              initialParticipantIds: otherMembers.map((m) => m.id).toList(),
                              isVideo: false,
                              conversationId: widget.groupId,
                            ),
                          ),
                        );
                      },
                    ),
                    IconButton(
                      icon: Icon(Icons.videocam_rounded, color: isDark ? Colors.white : const Color(0xFF111827)),
                      onPressed: () {
                        final curUserId = ApiClient.instance.userId;
                        final otherMembers = group?.members
                                .where((m) => m.id != 'm-you' && (curUserId == null || m.id != curUserId))
                                .toList() ??
                            [];
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => ActiveGroupCallScreen(
                              groupName: displayName,
                              initialParticipants: otherMembers.map((m) => m.name).toList(),
                              initialParticipantIds: otherMembers.map((m) => m.id).toList(),
                              isVideo: true,
                              conversationId: widget.groupId,
                            ),
                          ),
                        );
                      },
                    ),
                    PopupMenuButton<String>(
                      color: isDark ? AppColors.darkSurfaceElevated : Colors.white,
                      icon: Icon(Icons.more_vert_rounded, color: isDark ? Colors.white : const Color(0xFF111827)),
                      onSelected: (value) async {
                        switch (value) {
                          case 'info':
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => GroupProfileScreen(
                                  groupId: widget.groupId,
                                  groupName: displayName,
                                  groupDescription: group?.description ?? '',
                                ),
                              ),
                            );
                            break;
                          case 'media':
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => ChatMediaGalleryScreen(
                                  chatTitle: displayName,
                                  conversationId: widget.groupId,
                                  messages: _messages,
                                ),
                              ),
                            );
                            break;
                          case 'plans':
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => GroupPlansHubScreen(
                                  groupId: widget.groupId,
                                  groupName: displayName,
                                  members: _getGroupMemberOptions(),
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
                                  chatId: widget.groupId,
                                  chatTitle: widget.groupName ?? 'Grup',
                                ),
                              ),
                            );
                            break;
                          case 'disappearing':
                            final curSecs = group?.disappearingSeconds;
                            final curTimerLabel = curSecs == 86400
                                ? '24 hours'
                                : (curSecs == 604800
                                    ? '7 days'
                                    : (curSecs == 7776000 ? '90 days' : 'Off'));
                            final res = await Navigator.push<String>(
                              context,
                              MaterialPageRoute(
                                builder: (context) => DisappearingMessagesScreen(initialTimer: curTimerLabel),
                              ),
                            );
                            if (res != null && mounted) {
                              int? seconds;
                              if (res == '24 hours') seconds = 86400;
                              else if (res == '7 days') seconds = 604800;
                              else if (res == '90 days') seconds = 7776000;
                              await GroupController.instance.setDisappearingSeconds(widget.groupId, seconds);
                            }
                            break;
                          case 'destructive_wipe':
                            _confirmDestructiveWipe(context, isDark);
                            break;
                          case 'delete_group':
                            _confirmDeleteGroup(context, isDark);
                            break;
                          case 'clear':
                            _confirmClearChat(context, isDark);
                            break;
                          case 'leave':
                            _confirmLeaveGroup(context, isDark);
                            break;
                        }
                      },

                      itemBuilder: (context) {
                        final currentGroup = GroupController.instance.getGroup(widget.groupId);
                        final curUserId = ApiClient.instance.userId;
                        final showDestructiveOption = currentGroup == null ||
                            (currentGroup.hasKillPin && currentGroup.canUserWipe(curUserId));

                        return [
                          _buildMenuItem('info', Icons.info_outline_rounded, context.tr('groupInfo'), isDark),
                          _buildMenuItem('plans', Icons.event_note_rounded, context.tr('groupPlansTitle'), isDark),
                          _buildMenuItem('media', Icons.perm_media_outlined, context.tr('mediaAndDocs'), isDark),
                          _buildMenuItem('search', Icons.search_rounded, context.tr('searchMessages'), isDark),
                          _buildMenuItem('wallpaper', Icons.wallpaper_rounded, context.tr('chatWallpaper'), isDark),
                          _buildMenuItem('disappearing', Icons.timer_outlined, context.tr('disappearingMessages'), isDark),
                          const PopupMenuDivider(height: 1),
                          if (showDestructiveOption) ...[
                            _buildMenuItem(
                              'destructive_wipe',
                              Icons.warning_amber_rounded,
                              context.tr('destructiveWipeGroup'),
                              isDark,
                              isDestructive: true,
                            ),
                            const PopupMenuDivider(height: 1),
                          ],
                          _buildMenuItem('clear', Icons.delete_sweep_outlined, context.tr('clearGroupChat'), isDark),
                          if (currentGroup?.isCurrentUserOwner == true) ...[
                            _buildMenuItem(
                              'delete_group',
                              Icons.delete_forever_rounded,
                              context.tr('deleteGroup'),
                              isDark,
                              isDestructive: true,
                            ),
                          ],
                          _buildMenuItem('leave', Icons.exit_to_app_rounded, context.tr('exitGroup'), isDark, isDestructive: true),
                        ];
                      },


                    ),
                  ],
                ),
          body: ListenableBuilder(
            listenable: ChatAppearanceController.instance,
            builder: (context, _) {
              final isDark = ThemeModeController.instance.isDarkMode(context);
              final groupWallpaperId = ChatAppearanceController.instance.getChatWallpaper(widget.groupId) ??
                  ChatAppearanceController.instance.selectedWallpaper;
              final activeWallpaper = ChatAppearanceController.instance.findWallpaper(groupWallpaperId);
              final screenSize = MediaQuery.sizeOf(context);

              // Clean neutral default background canvas when no wallpaper is selected
              final defaultCanvasColor = isDark ? const Color(0xFF0B141A) : const Color(0xFFEFEAE2);

              return Stack(
                clipBehavior: Clip.hardEdge,
                children: [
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
                  Column(
                    children: [
                      PinnedMessagesBanner(
                        conversationId: widget.groupId,
                        onJumpToMessage: _jumpToMessage,
                      ),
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
                                const Icon(Icons.groups_rounded, size: 24, color: AppColors.primary),
                                const SizedBox(height: 8),
                                Text(
                                  'Grup Terenkripsi',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: isDark ? Colors.white : const Color(0xFF111827),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Pesan dalam grup ini dienkripsi secara end-to-end. Hanya anggota grup yang dapat membaca pesan.',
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
                          final displayedMsgs = _isSearching && _inGroupSearchQuery.isNotEmpty
                              ? _messages
                                  .where((m) => m.content
                                      .toLowerCase()
                                      .contains(_inGroupSearchQuery.toLowerCase()))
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
                                      '"$_inGroupSearchQuery"',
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

                          final total = displayedMsgs.length;
                          final idToReversedIndex = <String, int>{
                            for (int i = 0; i < total; i++) displayedMsgs[i].id: total - 1 - i,
                          };

                          return ListView.builder(
                            key: const PageStorageKey('group_chat_messages_list'),
                            controller: _scrollController,
                            reverse: true,
                            cacheExtent: 450.0,
                            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                            itemCount: total,
                            findChildIndexCallback: (Key key) {
                              if (key is ValueKey<String>) {
                                return idToReversedIndex[key.value];
                              }
                              return null;
                            },
                            itemBuilder: (context, index) {
                              final msgIndex = total - 1 - index;
                              final msg = displayedMsgs[msgIndex];
                              final isFirstOrDiffDay = msgIndex == 0 ||
                                  !DateHelper.isSameDay(msg.timestamp, displayedMsgs[msgIndex - 1].timestamp);

                              final isSameSenderAsPrev = msgIndex > 0 &&
                                  !isFirstOrDiffDay &&
                                  displayedMsgs[msgIndex - 1].isOutgoing == msg.isOutgoing &&
                                  displayedMsgs[msgIndex - 1].senderName == msg.senderName;
                              final topMargin = isSameSenderAsPrev ? 1.0 : 4.0;

                              final bubble = ChatBubble(
                                message: msg,
                                isGroup: true,
                                topMargin: topMargin,
                                bottomMargin: 1.0,
                                onReactionSelected: (emoji) => _handleReaction(msg, emoji),
                                onReply: _handleReply,
                                onEdit: _handleEditMessage,
                                onPin: () async {
                                  final ok = await GroupPlanService.instance.pinMessage(
                                    widget.groupId,
                                    msg.id,
                                  );
                                  if (mounted && ok) {
                                    LajuToast.success(context, context.tr('groupPlanMessagePinned'));
                                  }
                                },
                                onAddToChecklist: _handleAddMessageToChecklist,
                                onShareLiveLocation: _openQuickLiveLocationShare,
                                onRecall: () async {
                                  final msgToRecall = msg;
                                  final ok = await ConversationService.instance.recallMessage(
                                    msgToRecall.id,
                                    widget.groupId,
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
                                  final msgToDelete = msg;
                                  setState(() => _messages.removeWhere((m) => m.id == msgToDelete.id));
                                  await ConversationService.instance.deleteMessageForMe(
                                    msgToDelete.id,
                                    widget.groupId,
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
              if (!isMember)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9),
                    border: Border(
                      top: BorderSide(
                        color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 20,
                        color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Anda bukan lagi anggota grup ini',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                )
              else if (canSend)
                ChatInputBar(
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
                  mentionCandidates: group?.members
                          .where((m) => m.id != 'm-you' && m.name.trim().isNotEmpty)
                          .map((m) => m.name.trim())
                          .toList() ??
                      const [],
                  allowMentionAll: GroupController.instance.isCurrentUserAdmin(widget.groupId),
                  onTypingChanged: (isTyping) {
                    ConversationService.instance.sendTypingStatus(widget.groupId, isTyping);
                  },
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  color: isDark ? AppColors.darkSurface : Colors.white,
                  child: Center(
                    child: Text(
                      context.tr('onlyAdminsCanSend'),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isDark ? AppColors.darkTextSecondary : const Color(0xFF6B7280),
                      ),
                    ),
                  ),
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
      },
    );
  }
}
