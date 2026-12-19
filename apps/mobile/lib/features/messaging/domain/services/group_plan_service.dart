import 'dart:async';
import 'package:flutter/foundation.dart';
import '../../../../core/core.dart';
import '../models/group_plan_model.dart';

/// Manages Pinned Messages and Group Planning cards (Polls, Checklists, Events, Split Bills)
/// with reactive ValueNotifiers and real-time Redis/WebSocket synchronization.
class GroupPlanService {
  GroupPlanService._() {
    _wsSub = ChatWebSocketService.instance.eventStream.listen(_handleWsEvent);
  }
  static final GroupPlanService instance = GroupPlanService._();

  StreamSubscription<Map<String, dynamic>>? _wsSub;

  final Map<String, ValueNotifier<List<PinnedMessageModel>>> _pinsByConv = {};
  final Map<String, ValueNotifier<List<GroupPlanModel>>> _plansByConv = {};
  final Map<String, ValueNotifier<GroupPlanModel?>> _planById = {};
  final Map<String, Set<String>> _localAnonymousVotes = {};

  ValueNotifier<List<PinnedMessageModel>> pinsNotifier(String conversationId) {
    return _pinsByConv.putIfAbsent(
      conversationId,
      () => ValueNotifier<List<PinnedMessageModel>>(const []),
    );
  }

  ValueNotifier<List<GroupPlanModel>> plansNotifier(String conversationId) {
    return _plansByConv.putIfAbsent(
      conversationId,
      () => ValueNotifier<List<GroupPlanModel>>(const []),
    );
  }

  ValueNotifier<GroupPlanModel?> planNotifier(String planId) {
    return _planById.putIfAbsent(planId, () => ValueNotifier<GroupPlanModel?>(null));
  }

  void _handleWsEvent(Map<String, dynamic> ev) {
    final type = ev['type']?.toString() ?? '';
    final convId = ev['conversationId']?.toString() ?? '';

    if ((type == 'MESSAGE_PINNED' || type == 'MESSAGE_UNPINNED') && convId.isNotEmpty) {
      final rawPins = ev['pins'];
      if (rawPins is List) {
        final parsed = rawPins
            .whereType<Map>()
            .map((m) => PinnedMessageModel.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        pinsNotifier(convId).value = parsed;
      } else {
        loadPins(convId);
      }
      return;
    }

    if ((type == 'GROUP_PLAN_CREATED' || type == 'GROUP_PLAN_UPDATED') && ev['plan'] is Map) {
      final rawPlan = Map<String, dynamic>.from(ev['plan'] as Map);
      final pid = rawPlan['id']?.toString() ?? '';
      final parsed = GroupPlanModel.fromJson(
        rawPlan,
        currentUserId: ApiClient.instance.userId,
        fallbackMyVotes: _localAnonymousVotes[pid],
      );
      _upsertPlanInCache(parsed);
    }
  }

  void _upsertPlanInCache(GroupPlanModel plan) {
    if (plan.isAnonymous) {
      final voted = plan.items.where((i) => i.votedByMe).map((i) => i.id).toSet();
      if (voted.isNotEmpty) {
        _localAnonymousVotes[plan.id] = voted;
      }
    }

    planNotifier(plan.id).value = plan;

    final listNotifier = plansNotifier(plan.conversationId);
    final updated = List<GroupPlanModel>.from(listNotifier.value);
    final idx = updated.indexWhere((p) => p.id == plan.id);
    if (idx != -1) {
      updated[idx] = plan;
    } else {
      updated.insert(0, plan);
    }
    listNotifier.value = updated;
  }

  // ── Pinned Messages ────────────────────────────────────────────────────────

  Future<List<PinnedMessageModel>> loadPins(String conversationId) async {
    try {
      final res = await ApiClient.instance.get(ApiEndpoints.conversationPins(conversationId));
      if (res.isSuccess && res.rawJson is List) {
        final pins = (res.rawJson as List)
            .whereType<Map>()
            .map((m) => PinnedMessageModel.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        pinsNotifier(conversationId).value = pins;
        return pins;
      }
    } catch (e) {
      debugPrint('[GroupPlanService] loadPins error: $e');
    }
    return pinsNotifier(conversationId).value;
  }

  Future<bool> pinMessage(String conversationId, String messageId) async {
    try {
      final res = await ApiClient.instance.post(
        ApiEndpoints.conversationPins(conversationId),
        body: {'messageId': messageId},
      );
      if (res.isSuccess && res.rawJson is Map && res.rawJson['pins'] is List) {
        final pins = (res.rawJson['pins'] as List)
            .whereType<Map>()
            .map((m) => PinnedMessageModel.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        pinsNotifier(conversationId).value = pins;
        return true;
      }
      return res.isSuccess;
    } catch (e) {
      debugPrint('[GroupPlanService] pinMessage error: $e');
      return false;
    }
  }

  Future<bool> unpinMessage(String conversationId, String messageId) async {
    try {
      final res = await ApiClient.instance.delete(
        ApiEndpoints.conversationPinById(conversationId, messageId),
      );
      if (res.isSuccess && res.rawJson is Map && res.rawJson['pins'] is List) {
        final pins = (res.rawJson['pins'] as List)
            .whereType<Map>()
            .map((m) => PinnedMessageModel.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        pinsNotifier(conversationId).value = pins;
        return true;
      }
      return res.isSuccess;
    } catch (e) {
      debugPrint('[GroupPlanService] unpinMessage error: $e');
      return false;
    }
  }

  // ── Group Plans ────────────────────────────────────────────────────────────

  Future<List<GroupPlanModel>> loadPlans(String conversationId, {String? type}) async {
    try {
      final base = ApiEndpoints.conversationPlans(conversationId);
      final url = type != null ? '$base?type=$type' : base;
      final res = await ApiClient.instance.get(url);
      if (res.isSuccess && res.rawJson is List) {
        final myUid = ApiClient.instance.userId;
        final plans = (res.rawJson as List)
            .whereType<Map>()
            .map((m) => GroupPlanModel.fromJson(
                  Map<String, dynamic>.from(m),
                  currentUserId: myUid,
                ))
            .toList();
        if (type == null) {
          plansNotifier(conversationId).value = plans;
        }
        for (final p in plans) {
          planNotifier(p.id).value = p;
          if (p.isAnonymous) {
            _localAnonymousVotes[p.id] = p.items.where((i) => i.votedByMe).map((i) => i.id).toSet();
          }
        }
        return plans;
      }
    } catch (e) {
      debugPrint('[GroupPlanService] loadPlans error: $e');
    }
    return plansNotifier(conversationId).value;
  }

  Future<GroupPlanModel?> fetchPlan(String conversationId, String planId) async {
    try {
      final res = await ApiClient.instance.get(
        ApiEndpoints.conversationPlanById(conversationId, planId),
      );
      if (res.isSuccess && res.rawJson is Map) {
        final plan = GroupPlanModel.fromJson(
          Map<String, dynamic>.from(res.rawJson as Map),
          currentUserId: ApiClient.instance.userId,
        );
        _upsertPlanInCache(plan);
        return plan;
      }
    } catch (e) {
      debugPrint('[GroupPlanService] fetchPlan error: $e');
    }
    return planNotifier(planId).value;
  }

  Future<GroupPlanModel?> createPoll({
    required String conversationId,
    required String title,
    required List<String> options,
    bool allowMultiple = false,
    bool isAnonymous = false,
    DateTime? dueAt,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlans(conversationId),
      body: {
        'type': 'POLL',
        'title': title,
        'items': options.map((o) => {'label': o}).toList(),
        'allowMultiple': allowMultiple,
        'isAnonymous': isAnonymous,
        if (dueAt != null) 'dueAt': dueAt.toUtc().toIso8601String(),
      },
    );
    return _parseCreatedPlan(res);
  }

  Future<GroupPlanModel?> createChecklist({
    required String conversationId,
    required String title,
    String? description,
    required List<Map<String, dynamic>> items,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlans(conversationId),
      body: {
        'type': 'CHECKLIST',
        'title': title,
        if (description != null && description.isNotEmpty) 'description': description,
        'items': items,
      },
    );
    return _parseCreatedPlan(res);
  }

  Future<GroupPlanModel?> createEvent({
    required String conversationId,
    required String title,
    String? description,
    required DateTime dueAt,
    String? location,
    double? latitude,
    double? longitude,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlans(conversationId),
      body: {
        'type': 'EVENT',
        'title': title,
        if (description != null && description.isNotEmpty) 'description': description,
        'dueAt': dueAt.toUtc().toIso8601String(),
        if (location != null && location.isNotEmpty) 'location': location,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
      },
    );
    return _parseCreatedPlan(res);
  }

  Future<GroupPlanModel?> createSplitBill({
    required String conversationId,
    required String title,
    String? description,
    required int totalAmount,
    String? paymentInfo,
    List<String>? participantUserIds,
    List<Map<String, dynamic>>? participants,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlans(conversationId),
      body: {
        'type': 'SPLIT_BILL',
        'title': title,
        if (description != null && description.isNotEmpty) 'description': description,
        'totalAmount': totalAmount,
        if (paymentInfo != null && paymentInfo.isNotEmpty) 'paymentInfo': paymentInfo,
        if (participantUserIds != null && participantUserIds.isNotEmpty)
          'participantUserIds': participantUserIds,
        if (participants != null && participants.isNotEmpty) 'participants': participants,
      },
    );
    return _parseCreatedPlan(res);
  }

  Future<GroupPlanModel?> votePoll(
    String conversationId,
    String planId,
    List<String> optionIds,
  ) async {
    _localAnonymousVotes[planId] = optionIds.toSet();
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlanVote(conversationId, planId),
      body: {'optionIds': optionIds},
    );
    return _parseSinglePlan(res);
  }

  Future<GroupPlanModel?> addChecklistItem(
    String conversationId,
    String planId,
    String label, {
    String? assigneeUserId,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlanItems(conversationId, planId),
      body: {
        'label': label,
        if (assigneeUserId != null && assigneeUserId.isNotEmpty) 'assigneeUserId': assigneeUserId,
      },
    );
    return _parseSinglePlan(res);
  }

  Future<GroupPlanModel?> toggleChecklistItem(
    String conversationId,
    String planId,
    String itemId,
    bool isDone,
  ) async {
    final res = await ApiClient.instance.patch(
      ApiEndpoints.conversationPlanItemById(conversationId, planId, itemId),
      body: {'isDone': isDone},
    );
    return _parseSinglePlan(res);
  }

  Future<GroupPlanModel?> deleteChecklistItem(
    String conversationId,
    String planId,
    String itemId,
  ) async {
    final res = await ApiClient.instance.delete(
      ApiEndpoints.conversationPlanItemById(conversationId, planId, itemId),
    );
    return _parseSinglePlan(res);
  }

  Future<GroupPlanModel?> rsvpEvent(
    String conversationId,
    String planId,
    String status, // GOING | MAYBE | NOT_GOING
  ) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlanRsvp(conversationId, planId),
      body: {'status': status},
    );
    return _parseSinglePlan(res);
  }

  Future<GroupPlanModel?> updateSplitStatus(
    String conversationId,
    String planId, {
    String? targetUserId,
    required String status, // UNPAID | PAID | CONFIRMED
    String? note,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlanSplitStatus(conversationId, planId),
      body: {
        if (targetUserId != null && targetUserId.isNotEmpty) 'targetUserId': targetUserId,
        'status': status,
        if (note != null && note.isNotEmpty) 'note': note,
      },
    );
    return _parseSinglePlan(res);
  }

  Future<GroupPlanModel?> closePlan(
    String conversationId,
    String planId, {
    String status = 'CLOSED',
  }) async {
    final res = await ApiClient.instance.patch(
      ApiEndpoints.conversationPlanClose(conversationId, planId),
      body: {'status': status},
    );
    return _parseSinglePlan(res);
  }

  Future<GroupPlanModel?> convertPollToEvent(
    String conversationId,
    String planId, {
    String? title,
    DateTime? dueAt,
    String? location,
  }) async {
    final res = await ApiClient.instance.post(
      ApiEndpoints.conversationPlanConvertToEvent(conversationId, planId),
      body: {
        if (title != null && title.isNotEmpty) 'title': title,
        if (dueAt != null) 'dueAt': dueAt.toUtc().toIso8601String(),
        if (location != null && location.isNotEmpty) 'location': location,
      },
    );
    return _parseCreatedPlan(res);
  }

  GroupPlanModel? _parseCreatedPlan(ApiResponse res) {
    if (res.isSuccess && res.rawJson is Map && res.rawJson['plan'] is Map) {
      final plan = GroupPlanModel.fromJson(
        Map<String, dynamic>.from(res.rawJson['plan'] as Map),
        currentUserId: ApiClient.instance.userId,
      );
      _upsertPlanInCache(plan);
      return plan;
    }
    return null;
  }

  GroupPlanModel? _parseSinglePlan(ApiResponse res) {
    if (res.isSuccess && res.rawJson is Map) {
      final plan = GroupPlanModel.fromJson(
        Map<String, dynamic>.from(res.rawJson as Map),
        currentUserId: ApiClient.instance.userId,
      );
      _upsertPlanInCache(plan);
      return plan;
    }
    return null;
  }

  void dispose() {
    _wsSub?.cancel();
  }
}
