import 'dart:convert';
import '../../../../core/localization/app_localization.dart';

enum MessageDeliveryStatus {
  sending,
  sent,
  delivered,
  read,
  failed,
}

enum MessageContentType {
  text,
  attachment,
  voiceNote,
  systemNotice,
  location,
  sticker,
  contact,
  callLog,
}

class LajuCallLogData {
  final String callId;
  final bool isVideo;
  final String status; // 'COMPLETED', 'MISSED', 'REJECTED', 'CANCELLED'
  final int durationSeconds;
  final String initiatorId;
  final String callerName;

  const LajuCallLogData({
    required this.callId,
    required this.isVideo,
    required this.status,
    required this.durationSeconds,
    required this.initiatorId,
    required this.callerName,
  });

  factory LajuCallLogData.fromJson(Map<String, dynamic> json) => LajuCallLogData(
    callId: json['callId']?.toString() ?? '',
    isVideo: json['isVideo'] == true,
    status: json['status']?.toString() ?? 'COMPLETED',
    durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
    initiatorId: json['initiatorId']?.toString() ?? '',
    callerName: json['callerName']?.toString() ?? 'Kontak',
  );

  Map<String, dynamic> toJson() => {
    'type': 'call_log',
    'callId': callId,
    'isVideo': isVideo,
    'status': status,
    'durationSeconds': durationSeconds,
    'initiatorId': initiatorId,
    'callerName': callerName,
  };
}

class LajuContactData {
  final String userId;
  final String name;
  final String username;
  final String? phoneNumber;
  final String? avatarUrl;
  final String? status;

  const LajuContactData({
    required this.userId,
    required this.name,
    required this.username,
    this.phoneNumber,
    this.avatarUrl,
    this.status,
  });

  Map<String, dynamic> toJson() => {
    'type': 'contact',
    'userId': userId,
    'name': name,
    'username': username,
    if (phoneNumber != null) 'phoneNumber': phoneNumber,
    if (avatarUrl != null) 'avatarUrl': avatarUrl,
    if (status != null) 'status': status,
  };

  factory LajuContactData.fromJson(Map<String, dynamic> json) => LajuContactData(
    userId: json['userId']?.toString() ?? '',
    name: json['name']?.toString() ?? 'Kontak LAJU',
    username: json['username']?.toString() ?? '',
    phoneNumber: json['phoneNumber']?.toString(),
    avatarUrl: json['avatarUrl']?.toString(),
    status: json['status']?.toString(),
  );
}

class MessageModel {
  final String id;
  final String? clientMessageId;
  final String conversationId;
  final String senderName;
  final String content;
  final DateTime timestamp;
  final bool isOutgoing;
  final MessageDeliveryStatus status;
  final MessageContentType contentType;
  final bool isDisappearing;
  final int? remainingSeconds;
  final DateTime? expiresAt;
  final String? attachmentName;
  final String? attachmentSize;
  final String? attachmentPath;

  final String? senderUserId;
  final MessageModel? replyTo;
  final List<String> reactions;
  final bool isEdited;
  final bool isDeleted;

  const MessageModel({
    required this.id,
    this.clientMessageId,
    required this.conversationId,
    required this.senderName,
    this.senderUserId,
    required this.content,
    required this.timestamp,
    required this.isOutgoing,
    this.status = MessageDeliveryStatus.sent,
    this.contentType = MessageContentType.text,
    this.isDisappearing = false,
    this.remainingSeconds,
    this.expiresAt,
    this.attachmentName,
    this.attachmentSize,
    this.attachmentPath,
    this.replyTo,
    this.reactions = const [],
    this.isEdited = false,
    this.isDeleted = false,
  });

  bool get isRecalled => isDeleted || content == '__DELETED_FOR_EVERYONE__';


  MessageModel copyWith({
    String? id,
    String? clientMessageId,
    String? conversationId,
    String? senderName,
    String? senderUserId,
    String? content,
    DateTime? timestamp,
    bool? isOutgoing,
    MessageDeliveryStatus? status,
    MessageContentType? contentType,
    bool? isDisappearing,
    int? remainingSeconds,
    DateTime? expiresAt,
    String? attachmentName,
    String? attachmentSize,
    String? attachmentPath,
    MessageModel? replyTo,
    List<String>? reactions,
    bool? isEdited,
    bool? isDeleted,
  }) {
    return MessageModel(
      id: id ?? this.id,
      clientMessageId: clientMessageId ?? this.clientMessageId,
      conversationId: conversationId ?? this.conversationId,
      senderName: senderName ?? this.senderName,
      senderUserId: senderUserId ?? this.senderUserId,
      content: content ?? this.content,
      timestamp: timestamp ?? this.timestamp,
      isOutgoing: isOutgoing ?? this.isOutgoing,
      status: status ?? this.status,
      contentType: contentType ?? this.contentType,
      isDisappearing: isDisappearing ?? this.isDisappearing,
      remainingSeconds: remainingSeconds ?? this.remainingSeconds,
      expiresAt: expiresAt ?? this.expiresAt,
      attachmentName: attachmentName ?? this.attachmentName,
      attachmentSize: attachmentSize ?? this.attachmentSize,
      attachmentPath: attachmentPath ?? this.attachmentPath,
      replyTo: replyTo ?? this.replyTo,
      reactions: reactions ?? this.reactions,
      isEdited: isEdited ?? this.isEdited,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }

  /// Clean, human-readable snippet for quotes, reply previews, and notifications
  String get displaySnippet {
    if (isRecalled) {
      return isOutgoing ? 'Anda menarik pesan ini' : 'Pesan ini telah ditarik';
    }
    if (content.contains('"group_plan"')) {
      try {
        final parsed = jsonDecode(content);
        if (parsed is Map && parsed['type'] == 'group_plan') {
          final pt = parsed['planType']?.toString() ?? '';
          final title = parsed['title']?.toString() ?? AppStrings.tr('groupPlansTitle');
          switch (pt) {
            case 'POLL':
              return '📊 ${AppStrings.tr('groupPlanPoll')}: $title';
            case 'CHECKLIST':
              return '✅ ${AppStrings.tr('groupPlanChecklist')}: $title';
            case 'EVENT':
              return '📅 ${AppStrings.tr('groupPlanEvent')}: $title';
            case 'SPLIT_BILL':
              return '💸 ${AppStrings.tr('groupPlanSplitBill')}: $title';
            default:
              return '📋 $title';
          }
        }
      } catch (_) {}
    }
    if (contentType == MessageContentType.callLog ||
        content.contains('"type":"call_log"') ||
        content.contains('"type": "call_log"')) {
      try {
        final parsed = jsonDecode(content);
        if (parsed is Map) {
          final isVid = parsed['isVideo'] == true;
          final st = parsed['status']?.toString() ?? 'COMPLETED';
          final dur = (parsed['durationSeconds'] as num?)?.toInt() ?? 0;
          final durStr = dur > 0 ? ' (${dur ~/ 60}:${(dur % 60).toString().padLeft(2, '0')})' : '';
          if (st == 'MISSED') {
            return isVid ? '📹 Panggilan video tak terjawab' : '📞 Panggilan tak terjawab';
          } else if (st == 'REJECTED') {
            return '❌ Panggilan ditolak';
          }
          return isVid ? '📹 Panggilan video$durStr' : '📞 Panggilan suara$durStr';
        }
      } catch (_) {}
      return 'Panggilan Suara';
    }
    if (contentType == MessageContentType.sticker ||
        content.startsWith('sticker:') ||
        (attachmentName != null && (attachmentName!.startsWith('cat_') || attachmentName!.contains('sticker')))) {
      return 'Stiker';
    }
    if (contentType == MessageContentType.voiceNote) {
      return attachmentSize != null && attachmentSize!.isNotEmpty
          ? 'Pesan Suara ($attachmentSize)'
          : 'Pesan Suara';
    }
    if (contentType == MessageContentType.location ||
        content.contains('"type":"location"') ||
        content.contains('"type": "location"')) {
      try {
        final parsed = jsonDecode(content);
        if (parsed is Map && parsed['name'] != null && (parsed['name'] as String).isNotEmpty) {
          return parsed['name'] as String;
        }
      } catch (_) {}
      return 'Lokasi';
    }
    if (contentType == MessageContentType.contact ||
        content.contains('"type":"contact"') ||
        content.contains('"type": "contact"')) {
      try {
        final parsed = jsonDecode(content);
        if (parsed is Map && parsed['name'] != null && (parsed['name'] as String).isNotEmpty) {
          return 'Kontak: ${parsed['name']}';
        }
      } catch (_) {}
      return attachmentName != null && attachmentName!.isNotEmpty
          ? 'Kontak: $attachmentName'
          : 'Kontak';
    }
    if (contentType == MessageContentType.attachment) {
      if (content.contains('"type":"status_forward"') || content.contains('"type": "status_forward"')) {
        try {
          final parsed = jsonDecode(content);
          if (parsed is Map) {
            final isVid = parsed['statusType'] == 'video';
            final author = parsed['authorName'] ?? 'Status';
            final cap = (parsed['caption'] as String?)?.trim() ?? '';
            final icon = isVid ? '📹' : '📷';
            return cap.isNotEmpty ? '$icon Status ($author): $cap' : '$icon Status • $author';
          }
        } catch (_) {}
        return 'Status';
      }
      if (attachmentName != null &&
          (attachmentName!.toLowerCase().endsWith('.mp4') ||
           attachmentName!.toLowerCase().endsWith('.mov') ||
           attachmentName!.toLowerCase().endsWith('.mkv'))) {
        final clean = content.trim();
        return (clean.isNotEmpty && !clean.startsWith('{')) ? '📹 $clean' : 'Video';
      }
      if (attachmentName != null &&
          attachmentName!.isNotEmpty &&
          attachmentName != 'Foto.jpg' &&
          !attachmentName!.toLowerCase().endsWith('.jpg') &&
          !attachmentName!.toLowerCase().endsWith('.png')) {
        final clean = content.trim();
        if (clean.isNotEmpty &&
            !clean.startsWith('{') &&
            !clean.startsWith('data:') &&
            !clean.startsWith('Berkas Dokumen Asli')) {
          return clean;
        }
        return attachmentName!;
      }
      if (content.isNotEmpty && !content.startsWith('{') && !content.startsWith('data:')) {
        return content;
      }
      return 'Foto';
    }
    if (content.startsWith('{') && content.contains('"caption"')) {
      try {
        final parsed = jsonDecode(content);
        if (parsed is Map && parsed['caption'] != null && (parsed['caption'] as String).isNotEmpty) {
          return parsed['caption'] as String;
        }
      } catch (_) {}
    }
    if (content.startsWith('{') && content.contains('"text"')) {
      try {
        final parsed = jsonDecode(content);
        if (parsed is Map && parsed['text'] != null && (parsed['text'] as String).isNotEmpty) {
          return parsed['text'] as String;
        }
      } catch (_) {}
    }
    return content;
  }

  /// Returns a copy of this message with recalled/deleted state applied and attachments cleared
  MessageModel asRecalled() {
    return MessageModel(
      id: id,
      clientMessageId: clientMessageId,
      conversationId: conversationId,
      senderName: senderName,
      senderUserId: senderUserId,
      content: '__DELETED_FOR_EVERYONE__',
      timestamp: timestamp,
      isOutgoing: isOutgoing,
      status: status,
      contentType: MessageContentType.text,
      isDisappearing: isDisappearing,
      remainingSeconds: remainingSeconds,
      attachmentName: null,
      attachmentSize: null,
      attachmentPath: null,
      replyTo: null,
      reactions: const [],
      isEdited: false,
      isDeleted: true,
    );
  }

  static bool _isTempId(String id) {
    return id.startsWith('msg-') ||
        id.startsWith('img-') ||
        id.startsWith('doc-') ||
        id.startsWith('aud-') ||
        id.startsWith('voice-') ||
        id.startsWith('loc-') ||
        id.startsWith('stk-');
  }

  /// Deduplicates a list of messages in O(N log N) using O(1) hash maps,
  /// collapsing optimistic temporary IDs with confirmed server messages without
  /// dropping intentionally repeated outgoing messages (e.g. "ok", "ok").
  static List<MessageModel> deduplicate(List<MessageModel> list) {
    if (list.isEmpty) return [];

    final result = <MessageModel>[];
    final idToIndex = <String, int>{};
    final clientIdToIndex = <String, int>{};
    final tempOutgoingIndices = <int>[];

    final sorted = List<MessageModel>.from(list)
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    for (final inc in sorted) {
      final isIncTemp = _isTempId(inc.id);
      int? idx = idToIndex[inc.id];

      final incClientId = inc.clientMessageId;
      if (idx == null && incClientId != null && incClientId.isNotEmpty) {
        idx = idToIndex[incClientId] ?? clientIdToIndex[incClientId];
      }
      if (idx == null) {
        idx = clientIdToIndex[inc.id];
      }

      // Fallback heuristic ONLY for collapsing an optimistic temp message with its confirmed server echo
      // (never collapses two distinct confirmed server messages that happen to have identical text).
      if (idx == null && inc.isOutgoing) {
        final incTrimmed = inc.content.trim();
        if (isIncTemp) {
          // Incoming is optimistic temp: check recent tail of result within 15s
          for (int i = result.length - 1; i >= 0; i--) {
            final m = result[i];
            if (inc.timestamp.difference(m.timestamp).abs().inSeconds >= 15) {
              break;
            }
            if (m.isOutgoing && m.contentType == inc.contentType && m.content.trim() == incTrimmed) {
              idx = i;
              break;
            }
          }
        } else if (tempOutgoingIndices.isNotEmpty) {
          // Incoming is confirmed server message: only match against pending optimistic temp messages
          for (int k = tempOutgoingIndices.length - 1; k >= 0; k--) {
            final candidateIdx = tempOutgoingIndices[k];
            final m = result[candidateIdx];
            if (m.contentType == inc.contentType &&
                m.content.trim() == incTrimmed &&
                m.timestamp.difference(inc.timestamp).abs().inSeconds < 15) {
              idx = candidateIdx;
              break;
            }
          }
        }
      }

      if (idx != null) {
        final existing = result[idx];
        final isRecalledNow = existing.isRecalled || inc.isRecalled;
        final isExistingTemp = _isTempId(existing.id);

        MessageModel merged;
        if (isRecalledNow) {
          final base = (isExistingTemp && !isIncTemp) ? inc : existing;
          merged = base.asRecalled().copyWith(
            clientMessageId: inc.clientMessageId ?? existing.clientMessageId,
            status: inc.status != MessageDeliveryStatus.sending ? inc.status : existing.status,
          );
        } else if (isExistingTemp && !isIncTemp) {
          merged = inc.copyWith(
            clientMessageId: inc.clientMessageId ?? existing.clientMessageId ?? existing.id,
            attachmentPath: existing.attachmentPath ?? inc.attachmentPath,
            attachmentName: existing.attachmentName ?? inc.attachmentName,
            attachmentSize: existing.attachmentSize ?? inc.attachmentSize,
            replyTo: existing.replyTo ?? inc.replyTo,
          );
          tempOutgoingIndices.remove(idx);
        } else {
          final resolvedStatus = (existing.status == MessageDeliveryStatus.read || inc.status == MessageDeliveryStatus.read)
              ? MessageDeliveryStatus.read
              : ((existing.status == MessageDeliveryStatus.delivered || inc.status == MessageDeliveryStatus.delivered)
                  ? MessageDeliveryStatus.delivered
                  : (inc.status != MessageDeliveryStatus.sending ? inc.status : existing.status));

          merged = existing.copyWith(
            clientMessageId: existing.clientMessageId ?? inc.clientMessageId,
            content: (inc.content.isNotEmpty && inc.content != existing.content) ? inc.content : existing.content,
            isEdited: inc.isEdited || existing.isEdited,
            status: resolvedStatus,
            reactions: !isIncTemp ? inc.reactions : (inc.reactions.isNotEmpty ? inc.reactions : existing.reactions),
            attachmentPath: existing.attachmentPath ?? inc.attachmentPath,
            attachmentName: existing.attachmentName ?? inc.attachmentName,
            attachmentSize: existing.attachmentSize ?? inc.attachmentSize,
            replyTo: existing.replyTo ?? inc.replyTo,
          );
        }

        result[idx] = merged;
        idToIndex[merged.id] = idx;
        if (existing.id != merged.id) {
          idToIndex[existing.id] = idx;
        }
        if (merged.clientMessageId != null && merged.clientMessageId!.isNotEmpty) {
          clientIdToIndex[merged.clientMessageId!] = idx;
        }
      } else {
        final newIdx = result.length;
        final item = inc.isRecalled ? inc.asRecalled() : inc;
        result.add(item);
        idToIndex[item.id] = newIdx;
        if (item.clientMessageId != null && item.clientMessageId!.isNotEmpty) {
          clientIdToIndex[item.clientMessageId!] = newIdx;
        }
        if (isIncTemp && item.isOutgoing) {
          tempOutgoingIndices.add(newIdx);
        }
      }
    }

    return result;
  }
}

