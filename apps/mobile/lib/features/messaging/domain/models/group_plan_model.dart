import 'dart:convert';

enum GroupPlanType {
  poll,
  checklist,
  event,
  splitBill;

  static GroupPlanType fromString(String? raw) {
    switch ((raw ?? '').toUpperCase()) {
      case 'POLL':
        return GroupPlanType.poll;
      case 'CHECKLIST':
        return GroupPlanType.checklist;
      case 'EVENT':
        return GroupPlanType.event;
      case 'SPLIT_BILL':
        return GroupPlanType.splitBill;
      default:
        return GroupPlanType.poll;
    }
  }

  String get apiValue {
    switch (this) {
      case GroupPlanType.poll:
        return 'POLL';
      case GroupPlanType.checklist:
        return 'CHECKLIST';
      case GroupPlanType.event:
        return 'EVENT';
      case GroupPlanType.splitBill:
        return 'SPLIT_BILL';
    }
  }
}

enum GroupPlanStatus {
  active,
  closed,
  completed,
  cancelled;

  static GroupPlanStatus fromString(String? raw) {
    switch ((raw ?? '').toUpperCase()) {
      case 'CLOSED':
        return GroupPlanStatus.closed;
      case 'COMPLETED':
        return GroupPlanStatus.completed;
      case 'CANCELLED':
        return GroupPlanStatus.cancelled;
      default:
        return GroupPlanStatus.active;
    }
  }
}

class PinnedMessageModel {
  final String id;
  final String conversationId;
  final String messageId;
  final String pinnedByUserId;
  final String pinnedByUsername;
  final DateTime pinnedAt;
  final String previewText;
  final String senderUsername;

  const PinnedMessageModel({
    required this.id,
    required this.conversationId,
    required this.messageId,
    required this.pinnedByUserId,
    required this.pinnedByUsername,
    required this.pinnedAt,
    required this.previewText,
    required this.senderUsername,
  });

  factory PinnedMessageModel.fromJson(Map<String, dynamic> json) {
    final msg = json['message'] is Map ? Map<String, dynamic>.from(json['message'] as Map) : null;
    final rawCipher = msg?['ciphertext']?.toString() ?? '';
    final preview = _formatPinnedPreview(rawCipher, msg?['messageType']?.toString());

    return PinnedMessageModel(
      id: json['id']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      messageId: json['messageId']?.toString() ?? '',
      pinnedByUserId: json['pinnedByUserId']?.toString() ?? '',
      pinnedByUsername: json['pinnedByUsername']?.toString() ?? 'Anggota',
      pinnedAt: DateTime.tryParse(json['pinnedAt']?.toString() ?? '') ?? DateTime.now(),
      previewText: preview,
      senderUsername: msg?['senderUsername']?.toString() ?? 'Anggota',
    );
  }

  static String _formatPinnedPreview(String raw, String? messageType) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'Pesan tersemat';
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          final t = decoded['type']?.toString() ?? '';
          if (t == 'group_plan') {
            final pt = decoded['planType']?.toString() ?? '';
            final title = decoded['title']?.toString() ?? 'Rencana Grup';
            final icon = pt == 'POLL'
                ? '📊'
                : (pt == 'CHECKLIST' ? '✅' : (pt == 'EVENT' ? '📅' : '💸'));
            return '$icon $title';
          }
          if (t == 'image') return '📷 Foto';
          if (t == 'video') return '🎥 Video';
          if (t == 'audio') return '🎤 Pesan Suara';
          if (t == 'document') return '📄 ${decoded['fileName'] ?? 'Dokumen'}';
          if (t == 'location') return '📍 ${decoded['name'] ?? 'Lokasi'}';
          if (t == 'reply' && decoded['text'] != null) return decoded['text'].toString();
          if (decoded['alg'] != null) return '🔒 Pesan terenkripsi';
        }
      } catch (_) {}
    }
    if ((messageType ?? '').toUpperCase() == 'ATTACHMENT') return '📎 Lampiran';
    return trimmed;
  }
}

class PlanUserRef {
  final String userId;
  final String username;

  const PlanUserRef({required this.userId, required this.username});

  factory PlanUserRef.fromJson(Map<String, dynamic> json) => PlanUserRef(
        userId: json['userId']?.toString() ?? '',
        username: json['username']?.toString() ?? 'Anggota',
      );
}

class GroupPlanItemModel {
  final String id;
  final String label;
  final int position;
  final bool isDone;
  final String? doneByUserId;
  final String? doneByUsername;
  final String? assigneeUserId;
  final String? assigneeUsername;
  final int? amount;
  final int voteCount;
  final bool votedByMe;
  final List<PlanUserRef> voters;

  const GroupPlanItemModel({
    required this.id,
    required this.label,
    required this.position,
    this.isDone = false,
    this.doneByUserId,
    this.doneByUsername,
    this.assigneeUserId,
    this.assigneeUsername,
    this.amount,
    this.voteCount = 0,
    this.votedByMe = false,
    this.voters = const [],
  });

  factory GroupPlanItemModel.fromJson(
    Map<String, dynamic> json, {
    String? currentUserId,
    Set<String>? fallbackMyVotes,
  }) {
    final votersRaw = json['voters'] is List ? json['voters'] as List : const [];
    final voters = votersRaw
        .whereType<Map>()
        .map((m) => PlanUserRef.fromJson(Map<String, dynamic>.from(m)))
        .toList();

    final itemId = json['id']?.toString() ?? '';
    final serverVoted = json['votedByMe'] == true;
    final derivedVoted = (currentUserId != null && currentUserId.isNotEmpty)
        ? voters.any((v) => v.userId == currentUserId)
        : false;
    final preservedVoted = fallbackMyVotes?.contains(itemId) ?? false;

    return GroupPlanItemModel(
      id: itemId,
      label: json['label']?.toString() ?? '',
      position: (json['position'] as num?)?.toInt() ?? 0,
      isDone: json['isDone'] == true,
      doneByUserId: json['doneByUserId']?.toString(),
      doneByUsername: json['doneByUsername']?.toString(),
      assigneeUserId: json['assigneeUserId']?.toString(),
      assigneeUsername: json['assigneeUsername']?.toString(),
      amount: (json['amount'] as num?)?.toInt(),
      voteCount: (json['voteCount'] as num?)?.toInt() ?? voters.length,
      votedByMe: serverVoted || derivedVoted || preservedVoted,
      voters: voters,
    );
  }
}

class EventRsvpSummary {
  final List<PlanUserRef> going;
  final List<PlanUserRef> maybe;
  final List<PlanUserRef> notGoing;
  final String? myStatus; // GOING | MAYBE | NOT_GOING

  const EventRsvpSummary({
    this.going = const [],
    this.maybe = const [],
    this.notGoing = const [],
    this.myStatus,
  });

  factory EventRsvpSummary.fromJson(Map<String, dynamic> json, {String? currentUserId}) {
    List<PlanUserRef> parseList(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((m) => PlanUserRef.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    }

    final going = parseList(json['going']);
    final maybe = parseList(json['maybe']);
    final notGoing = parseList(json['notGoing']);

    String? myStatus = json['myStatus']?.toString();
    if ((myStatus == null || myStatus.isEmpty) && currentUserId != null && currentUserId.isNotEmpty) {
      if (going.any((u) => u.userId == currentUserId)) {
        myStatus = 'GOING';
      } else if (maybe.any((u) => u.userId == currentUserId)) {
        myStatus = 'MAYBE';
      } else if (notGoing.any((u) => u.userId == currentUserId)) {
        myStatus = 'NOT_GOING';
      }
    }

    return EventRsvpSummary(
      going: going,
      maybe: maybe,
      notGoing: notGoing,
      myStatus: myStatus,
    );
  }
}

class SplitParticipantModel {
  final String id;
  final String userId;
  final String username;
  final String? avatarUrl;
  final int amount;
  final String status; // UNPAID | PAID | CONFIRMED
  final String? note;
  final String? proofUrl;

  const SplitParticipantModel({
    required this.id,
    required this.userId,
    required this.username,
    this.avatarUrl,
    required this.amount,
    required this.status,
    this.note,
    this.proofUrl,
  });

  factory SplitParticipantModel.fromJson(Map<String, dynamic> json) => SplitParticipantModel(
        id: json['id']?.toString() ?? '',
        userId: json['userId']?.toString() ?? '',
        username: json['username']?.toString() ?? 'Anggota',
        avatarUrl: json['avatarUrl']?.toString(),
        amount: (json['amount'] as num?)?.toInt() ?? 0,
        status: json['status']?.toString() ?? 'UNPAID',
        note: json['note']?.toString(),
        proofUrl: json['proofUrl']?.toString(),
      );
}

class SplitBillSummary {
  final int totalAmount;
  final String? paymentInfo;
  final int paidCount;
  final int confirmedCount;
  final int totalParticipants;
  final int collectedAmount;

  const SplitBillSummary({
    required this.totalAmount,
    this.paymentInfo,
    required this.paidCount,
    required this.confirmedCount,
    required this.totalParticipants,
    required this.collectedAmount,
  });

  factory SplitBillSummary.fromJson(Map<String, dynamic> json) => SplitBillSummary(
        totalAmount: (json['totalAmount'] as num?)?.toInt() ?? 0,
        paymentInfo: json['paymentInfo']?.toString(),
        paidCount: (json['paidCount'] as num?)?.toInt() ?? 0,
        confirmedCount: (json['confirmedCount'] as num?)?.toInt() ?? 0,
        totalParticipants: (json['totalParticipants'] as num?)?.toInt() ?? 0,
        collectedAmount: (json['collectedAmount'] as num?)?.toInt() ?? 0,
      );
}

class GroupPlanModel {
  final String id;
  final String conversationId;
  final String? messageId;
  final String creatorId;
  final String creatorUsername;
  final GroupPlanType type;
  final String title;
  final String? description;
  final GroupPlanStatus status;
  final DateTime? dueAt;
  final DateTime createdAt;

  final bool allowMultiple;
  final bool isAnonymous;
  final String? location;
  final double? latitude;
  final double? longitude;
  final String? paymentInfo;
  final int? totalAmount;

  final List<GroupPlanItemModel> items;
  final int totalVoters;
  final EventRsvpSummary? rsvpSummary;
  final List<SplitParticipantModel> splitParticipants;
  final SplitBillSummary? splitSummary;

  const GroupPlanModel({
    required this.id,
    required this.conversationId,
    this.messageId,
    required this.creatorId,
    required this.creatorUsername,
    required this.type,
    required this.title,
    this.description,
    required this.status,
    this.dueAt,
    required this.createdAt,
    this.allowMultiple = false,
    this.isAnonymous = false,
    this.location,
    this.latitude,
    this.longitude,
    this.paymentInfo,
    this.totalAmount,
    this.items = const [],
    this.totalVoters = 0,
    this.rsvpSummary,
    this.splitParticipants = const [],
    this.splitSummary,
  });

  int get checklistDoneCount => items.where((i) => i.isDone).length;
  int get checklistTotalCount => items.length;
  bool get isClosed => status != GroupPlanStatus.active;

  factory GroupPlanModel.fromJson(
    Map<String, dynamic> json, {
    String? currentUserId,
    Set<String>? fallbackMyVotes,
  }) {
    final meta = json['metadata'] is Map ? Map<String, dynamic>.from(json['metadata'] as Map) : const <String, dynamic>{};
    final rawItems = json['items'] is List ? json['items'] as List : const [];
    final items = rawItems
        .whereType<Map>()
        .map((m) => GroupPlanItemModel.fromJson(
              Map<String, dynamic>.from(m),
              currentUserId: currentUserId,
              fallbackMyVotes: fallbackMyVotes,
            ))
        .toList();

    final rawSplit = json['splitParticipants'] is List ? json['splitParticipants'] as List : const [];
    final splitParticipants = rawSplit
        .whereType<Map>()
        .map((m) => SplitParticipantModel.fromJson(Map<String, dynamic>.from(m)))
        .toList();

    return GroupPlanModel(
      id: json['id']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      messageId: json['messageId']?.toString(),
      creatorId: json['creatorId']?.toString() ?? '',
      creatorUsername: json['creatorUsername']?.toString() ?? 'Anggota',
      type: GroupPlanType.fromString(json['type']?.toString()),
      title: json['title']?.toString() ?? '',
      description: json['description']?.toString(),
      status: GroupPlanStatus.fromString(json['status']?.toString()),
      dueAt: json['dueAt'] != null ? DateTime.tryParse(json['dueAt'].toString()) : null,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ?? DateTime.now(),
      allowMultiple: meta['allowMultiple'] == true,
      isAnonymous: meta['isAnonymous'] == true,
      location: meta['location']?.toString(),
      latitude: (meta['latitude'] as num?)?.toDouble(),
      longitude: (meta['longitude'] as num?)?.toDouble(),
      paymentInfo: meta['paymentInfo']?.toString(),
      totalAmount: (meta['totalAmount'] as num?)?.toInt(),
      items: items,
      totalVoters: (json['totalVoters'] as num?)?.toInt() ?? 0,
      rsvpSummary: json['rsvpSummary'] is Map
          ? EventRsvpSummary.fromJson(
              Map<String, dynamic>.from(json['rsvpSummary'] as Map),
              currentUserId: currentUserId,
            )
          : null,
      splitParticipants: splitParticipants,
      splitSummary: json['splitSummary'] is Map
          ? SplitBillSummary.fromJson(Map<String, dynamic>.from(json['splitSummary'] as Map))
          : null,
    );
  }
}

/// Lightweight inline reference embedded inside a chat message's `content` JSON.
class GroupPlanMessageRef {
  final String planId;
  final GroupPlanType planType;
  final String title;
  final String? description;
  final DateTime? dueAt;

  const GroupPlanMessageRef({
    required this.planId,
    required this.planType,
    required this.title,
    this.description,
    this.dueAt,
  });

  static GroupPlanMessageRef? tryParse(String content) {
    final trimmed = content.trim();
    if (!trimmed.startsWith('{') || !trimmed.contains('"group_plan"')) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map && decoded['type'] == 'group_plan') {
        final planId = decoded['planId']?.toString() ?? '';
        if (planId.isEmpty) return null;
        return GroupPlanMessageRef(
          planId: planId,
          planType: GroupPlanType.fromString(decoded['planType']?.toString()),
          title: decoded['title']?.toString() ?? 'Rencana Grup',
          description: decoded['description']?.toString(),
          dueAt: decoded['dueAt'] != null ? DateTime.tryParse(decoded['dueAt'].toString()) : null,
        );
      }
    } catch (_) {}
    return null;
  }
}
