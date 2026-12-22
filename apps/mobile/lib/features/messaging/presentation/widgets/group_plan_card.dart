import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../../../core/core.dart';
import '../../domain/models/group_plan_model.dart';
import '../../domain/services/group_plan_service.dart';

/// Renders interactive Poll, Shared Checklist, Group Event (RSVP), and Split Bill
/// as clean standalone cards in the chat timeline and inside the Group Plans hub.
class GroupPlanCard extends StatefulWidget {
  final String conversationId;
  final String planId;
  final GroupPlanType? fallbackType;
  final String? fallbackTitle;
  final bool isOutgoing;
  final bool isDark;
  final String? senderName;
  final String? timestampText;
  final Widget? statusIcon;
  final Widget? quotedReply;
  final VoidCallback? onShareLiveLocation;

  const GroupPlanCard({
    super.key,
    required this.conversationId,
    required this.planId,
    this.fallbackType,
    this.fallbackTitle,
    this.isOutgoing = false,
    required this.isDark,
    this.senderName,
    this.timestampText,
    this.statusIcon,
    this.quotedReply,
    this.onShareLiveLocation,
  });

  @override
  State<GroupPlanCard> createState() => _GroupPlanCardState();
}

class _GroupPlanCardState extends State<GroupPlanCard> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (GroupPlanService.instance.planNotifier(widget.planId).value == null) {
      GroupPlanService.instance.fetchPlan(widget.conversationId, widget.planId);
    }
  }

  static String _formatRupiah(int amount) {
    final s = amount.toString();
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write('.');
      buf.write(s[i]);
    }
    return 'Rp $buf';
  }

  Future<void> _promptAddChecklistItem(GroupPlanModel plan) async {
    final ctrl = TextEditingController();
    final added = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: widget.isDark ? const Color(0xFF1E293B) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          ctx.tr('groupPlanAddTaskTitle'),
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: widget.isDark ? Colors.white : const Color(0xFF111827),
          ),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: TextStyle(color: widget.isDark ? Colors.white : const Color(0xFF111827)),
          decoration: InputDecoration(
            hintText: ctx.tr('groupPlanAddTaskHint'),
            hintStyle: TextStyle(color: widget.isDark ? Colors.white38 : Colors.black38),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(ctx.tr('cancel')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
            onPressed: () {
              final v = ctrl.text.trim();
              if (v.isNotEmpty) Navigator.pop(ctx, v);
            },
            child: Text(ctx.tr('groupPlanAddBtn'), style: const TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    ctrl.dispose();

    if (added != null && added.isNotEmpty) {
      await GroupPlanService.instance.addChecklistItem(
        plan.conversationId,
        plan.id,
        added,
      );
    }
  }

  Future<void> _handleConvertPollToEvent(GroupPlanModel plan) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final created = await GroupPlanService.instance.convertPollToEvent(
        plan.conversationId,
        plan.id,
      );
      if (mounted) {
        if (created != null) {
          LajuToast.success(context, context.tr('groupPlanConvertedSuccess'));
        } else {
          LajuToast.error(context, context.tr('groupPlanConvertFailed'));
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<GroupPlanModel?>(
      valueListenable: GroupPlanService.instance.planNotifier(widget.planId),
      builder: (context, plan, _) {
        if (plan == null) {
          return _buildLoadingSkeleton();
        }
        return _buildPlanBody(plan);
      },
    );
  }

  (Color, IconData, String) _resolveMeta(GroupPlanType type) {
    switch (type) {
      case GroupPlanType.poll:
        return (const Color(0xFF8B5CF6), Icons.poll_rounded, context.tr('groupPlanBadgePoll'));
      case GroupPlanType.checklist:
        return (const Color(0xFF10B981), Icons.checklist_rounded, context.tr('groupPlanBadgeChecklist'));
      case GroupPlanType.event:
        return (const Color(0xFF0EA5E9), Icons.event_rounded, context.tr('groupPlanBadgeEvent'));
      case GroupPlanType.splitBill:
        return (const Color(0xFFF59E0B), Icons.account_balance_wallet_rounded, context.tr('groupPlanBadgeSplitBill'));
    }
  }

  Widget _buildLoadingSkeleton() {
    final isDark = widget.isDark;
    final textColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final surface = isDark ? const Color(0xFF16202C) : Colors.white;
    final borderColor = isDark ? Colors.white.withValues(alpha: 0.08) : const Color(0xFFE2E8F0);
    final (accent, badgeIcon, badgeLabel) =
        _resolveMeta(widget.fallbackType ?? GroupPlanType.poll);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.06),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(badgeIcon, size: 16, color: accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  badgeLabel,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: accent,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.fallbackTitle ?? context.tr('groupPlanLoading'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: textColor),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: accent),
          ),
        ],
      ),
    );
  }

  Widget _buildPlanBody(GroupPlanModel plan) {
    final isDark = widget.isDark;
    final titleColor = isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A);
    final subColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final cardSurface = isDark ? const Color(0xFF16202C) : Colors.white;
    final cardBorder = isDark ? Colors.white.withValues(alpha: 0.08) : const Color(0xFFE2E8F0);
    final myUserId = ApiClient.instance.userId ?? '';

    final (accent, badgeIcon, badgeLabel) = _resolveMeta(plan.type);

    return Container(
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cardBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.07),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top Accent Header Strip (replaces cramped chat bubble chrome)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: isDark ? 0.13 : 0.08),
              border: Border(
                bottom: BorderSide(
                  color: accent.withValues(alpha: isDark ? 0.22 : 0.14),
                  width: 0.8,
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.22 : 0.16),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(badgeIcon, size: 14.5, color: accent),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          badgeLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: accent,
                            letterSpacing: 0.55,
                          ),
                        ),
                      ),
                      if (widget.senderName != null && widget.senderName!.trim().isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Text(
                            '•',
                            style: TextStyle(fontSize: 11, color: subColor),
                          ),
                        ),
                        Flexible(
                          child: Text(
                            widget.senderName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white70 : const Color(0xFF475569),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (plan.status != GroupPlanStatus.active) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                    decoration: BoxDecoration(
                      color: (plan.status == GroupPlanStatus.completed
                              ? const Color(0xFF10B981)
                              : Colors.grey)
                          .withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      plan.status == GroupPlanStatus.completed
                          ? context.tr('groupPlanStatusCompleted')
                          : (plan.status == GroupPlanStatus.cancelled
                              ? context.tr('groupPlanStatusCancelled')
                              : context.tr('groupPlanStatusClosed')),
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: plan.status == GroupPlanStatus.completed
                            ? const Color(0xFF10B981)
                            : subColor,
                      ),
                    ),
                  ),
                ],
                if (widget.timestampText != null) ...[
                  const SizedBox(width: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.timestampText!,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: subColor,
                        ),
                      ),
                      if (widget.statusIcon != null) ...[
                        const SizedBox(width: 3),
                        widget.statusIcon!,
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),

          // Main Card Body
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.quotedReply != null) ...[
                  widget.quotedReply!,
                  const SizedBox(height: 8),
                ],
                Text(
                  plan.title,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: titleColor,
                    height: 1.28,
                    letterSpacing: -0.1,
                  ),
                ),
                if (plan.description != null && plan.description!.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    plan.description!,
                    style: TextStyle(fontSize: 12.5, color: subColor, height: 1.35),
                  ),
                ],
                const SizedBox(height: 12),

                if (plan.type == GroupPlanType.poll)
                  _buildPollContent(plan, accent, titleColor, subColor, myUserId)
                else if (plan.type == GroupPlanType.checklist)
                  _buildChecklistContent(plan, accent, titleColor, subColor)
                else if (plan.type == GroupPlanType.event)
                  _buildEventContent(plan, accent, titleColor, subColor)
                else
                  _buildSplitBillContent(plan, accent, titleColor, subColor, myUserId),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPollContent(
    GroupPlanModel plan,
    Color accent,
    Color titleColor,
    Color subColor,
    String myUserId,
  ) {
    final totalVotes = plan.items.fold<int>(0, (sum, i) => sum + i.voteCount);
    final canVote = plan.status == GroupPlanStatus.active &&
        (plan.dueAt == null || plan.dueAt!.isAfter(DateTime.now()));
    final itemBg = widget.isDark ? Colors.white.withValues(alpha: 0.04) : const Color(0xFFF8FAFC);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (plan.isAnonymous || plan.allowMultiple || plan.dueAt != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              [
                if (plan.allowMultiple) context.tr('groupPlanPollMultiHint'),
                if (plan.isAnonymous) context.tr('groupPlanAnonymousVoting'),
                if (plan.dueAt != null)
                  '${context.tr('groupPlanClosesAt')} ${DateFormat('dd MMM HH:mm').format(plan.dueAt!.toLocal())}',
              ].join(' • '),
              style: TextStyle(fontSize: 11, color: subColor),
            ),
          ),
        ...plan.items.map((opt) {
          final ratio = totalVotes > 0 ? (opt.voteCount / totalVotes) : 0.0;
          final pct = (ratio * 100).round();
          return GestureDetector(
            onTap: !canVote
                ? null
                : () {
                    final currentVotes = plan.items
                        .where((i) => i.votedByMe)
                        .map((i) => i.id)
                        .toSet();
                    if (plan.allowMultiple) {
                      if (currentVotes.contains(opt.id)) {
                        currentVotes.remove(opt.id);
                      } else {
                        currentVotes.add(opt.id);
                      }
                    } else {
                      if (currentVotes.contains(opt.id)) {
                        currentVotes.clear();
                      } else {
                        currentVotes
                          ..clear()
                          ..add(opt.id);
                      }
                    }
                    GroupPlanService.instance.votePoll(
                      plan.conversationId,
                      plan.id,
                      currentVotes.toList(),
                    );
                  },
            child: Container(
              margin: const EdgeInsets.only(bottom: 7),
              decoration: BoxDecoration(
                color: itemBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: opt.votedByMe
                      ? accent
                      : (widget.isDark ? Colors.white.withValues(alpha: 0.09) : const Color(0xFFE2E8F0)),
                  width: opt.votedByMe ? 1.4 : 1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: ratio.clamp(0.0, 1.0),
                      child: Container(
                        color: accent.withValues(alpha: opt.votedByMe ? 0.22 : 0.11),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
                    child: Row(
                      children: [
                        Icon(
                          opt.votedByMe
                              ? (plan.allowMultiple
                                  ? Icons.check_box_rounded
                                  : Icons.check_circle_rounded)
                              : (plan.allowMultiple
                                  ? Icons.check_box_outline_blank_rounded
                                  : Icons.radio_button_unchecked_rounded),
                          size: 18,
                          color: opt.votedByMe ? accent : subColor,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            opt.label,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: opt.votedByMe ? FontWeight.w700 : FontWeight.w500,
                              color: titleColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: opt.votedByMe
                                ? accent.withValues(alpha: 0.18)
                                : (widget.isDark
                                    ? Colors.white.withValues(alpha: 0.06)
                                    : Colors.black.withValues(alpha: 0.05)),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${opt.voteCount} • $pct%',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: opt.votedByMe ? accent : subColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
        const SizedBox(height: 6),
        Divider(
          height: 1,
          color: widget.isDark ? Colors.white.withValues(alpha: 0.07) : const Color(0xFFE2E8F0),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.how_to_vote_rounded, size: 13.5, color: subColor),
                  const SizedBox(width: 5),
                  Text(
                    '${plan.totalVoters} ${context.tr('groupPlanVoters')}',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: subColor),
                  ),
                ],
              ),
              if (totalVotes > 0)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    backgroundColor: accent.withValues(alpha: 0.12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: _busy ? null : () => _handleConvertPollToEvent(plan),
                  icon: Icon(Icons.event_available_rounded, size: 14, color: accent),
                  label: Text(
                    context.tr('groupPlanConvertToEvent'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accent),
                  ),
                ),
              if (plan.creatorId == myUserId && plan.status == GroupPlanStatus.active)
                InkWell(
                  onTap: () => GroupPlanService.instance.closePlan(plan.conversationId, plan.id),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Text(
                      context.tr('groupPlanCloseAction'),
                      style: TextStyle(fontSize: 11.5, color: subColor, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildChecklistContent(
    GroupPlanModel plan,
    Color accent,
    Color titleColor,
    Color subColor,
  ) {
    final total = plan.checklistTotalCount;
    final done = plan.checklistDoneCount;
    final progress = total > 0 ? done / total : 0.0;
    final rowBg = widget.isDark ? Colors.white.withValues(alpha: 0.04) : const Color(0xFFF8FAFC);
    final rowBorder = widget.isDark ? Colors.white.withValues(alpha: 0.07) : const Color(0xFFE2E8F0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 7,
                  backgroundColor: accent.withValues(alpha: 0.15),
                  valueColor: AlwaysStoppedAnimation<Color>(accent),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$done/$total',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: accent),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ...plan.items.map((item) => Container(
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: item.isDone ? accent.withValues(alpha: widget.isDark ? 0.08 : 0.06) : rowBg,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: item.isDone ? accent.withValues(alpha: 0.28) : rowBorder,
                  width: 0.9,
                ),
              ),
              child: InkWell(
                onTap: () => GroupPlanService.instance.toggleChecklistItem(
                  plan.conversationId,
                  plan.id,
                  item.id,
                  !item.isDone,
                ),
                borderRadius: BorderRadius.circular(11),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        item.isDone
                            ? Icons.check_circle_rounded
                            : Icons.radio_button_unchecked_rounded,
                        size: 19,
                        color: item.isDone ? accent : subColor,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.label,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: item.isDone ? FontWeight.w500 : FontWeight.w600,
                                color: item.isDone ? subColor : titleColor,
                                decoration: item.isDone ? TextDecoration.lineThrough : null,
                              ),
                            ),
                            if (item.assigneeUsername != null || item.doneByUsername != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                item.isDone && item.doneByUsername != null
                                    ? '${context.tr('groupPlanDoneBy')} @${item.doneByUsername}'
                                    : '${context.tr('groupPlanPicLabel')}: @${item.assigneeUsername}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: accent,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )),
        const SizedBox(height: 4),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: accent.withValues(alpha: 0.35)),
              backgroundColor: accent.withValues(alpha: 0.06),
              padding: const EdgeInsets.symmetric(vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => _promptAddChecklistItem(plan),
            icon: Icon(Icons.add_rounded, size: 16, color: accent),
            label: Text(
              context.tr('groupPlanAddItemBtn'),
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: accent),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEventContent(
    GroupPlanModel plan,
    Color accent,
    Color titleColor,
    Color subColor,
  ) {
    final rsvp = plan.rsvpSummary ?? const EventRsvpSummary();
    final dateStr = plan.dueAt != null
        ? DateFormat('EEE, dd MMM yyyy • HH:mm').format(plan.dueAt!.toLocal())
        : context.tr('groupPlanScheduleTbd');
    final infoBg = widget.isDark ? Colors.white.withValues(alpha: 0.04) : const Color(0xFFF8FAFC);

    Widget rsvpBtn(String code, String label, int count, Color color) {
      final selected = rsvp.myStatus == code;
      return Expanded(
        child: InkWell(
          onTap: plan.isClosed
              ? null
              : () => GroupPlanService.instance.rsvpEvent(plan.conversationId, plan.id, code),
          borderRadius: BorderRadius.circular(11),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            decoration: BoxDecoration(
              color: selected ? color.withValues(alpha: 0.18) : infoBg,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: selected
                    ? color
                    : (widget.isDark ? Colors.white.withValues(alpha: 0.09) : const Color(0xFFE2E8F0)),
                width: selected ? 1.4 : 1,
              ),
            ),
            child: Column(
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? color : titleColor,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? color : subColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: infoBg,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: widget.isDark ? Colors.white.withValues(alpha: 0.07) : const Color(0xFFE2E8F0),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.schedule_rounded, size: 15, color: accent),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      dateStr,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: titleColor),
                    ),
                  ),
                ],
              ),
              if (plan.location != null && plan.location!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.location_on_rounded, size: 15, color: accent),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        plan.location!,
                        style: TextStyle(fontSize: 12.5, color: subColor),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            rsvpBtn('GOING', context.tr('groupPlanRsvpGoing'), rsvp.going.length, const Color(0xFF10B981)),
            const SizedBox(width: 7),
            rsvpBtn('MAYBE', context.tr('groupPlanRsvpMaybe'), rsvp.maybe.length, const Color(0xFFF59E0B)),
            const SizedBox(width: 7),
            rsvpBtn('NOT_GOING', context.tr('groupPlanRsvpNotGoing'), rsvp.notGoing.length, const Color(0xFFEF4444)),
          ],
        ),
        if (rsvp.going.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '${context.tr('groupPlanRsvpGoing')}: ${rsvp.going.take(4).map((u) => u.username).join(', ')}'
            '${rsvp.going.length > 4 ? ' +${rsvp.going.length - 4}' : ''}',
            style: TextStyle(fontSize: 11.5, color: subColor),
          ),
        ],
        if (widget.onShareLiveLocation != null && !plan.isClosed) ...[
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: accent.withValues(alpha: 0.45)),
                backgroundColor: accent.withValues(alpha: 0.08),
                padding: const EdgeInsets.symmetric(vertical: 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: widget.onShareLiveLocation,
              icon: Icon(Icons.my_location_rounded, size: 15, color: accent),
              label: Text(
                context.tr('groupPlanShareLiveLocationOtw'),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: accent),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSplitBillContent(
    GroupPlanModel plan,
    Color accent,
    Color titleColor,
    Color subColor,
    String myUserId,
  ) {
    final summary = plan.splitSummary;
    final total = summary?.totalAmount ?? plan.totalAmount ?? 0;
    final totalParts = summary?.totalParticipants ?? plan.splitParticipants.length;
    final confirmed = summary?.confirmedCount ?? 0;
    final progress = totalParts > 0 ? confirmed / totalParts : 0.0;
    final isCreator = plan.creatorId == myUserId;
    final rowBg = widget.isDark ? Colors.white.withValues(alpha: 0.04) : const Color(0xFFF8FAFC);
    final rowBorder = widget.isDark ? Colors.white.withValues(alpha: 0.07) : const Color(0xFFE2E8F0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Highlighted Total & Progress Summary Box
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: widget.isDark ? 0.11 : 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: 0.24)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _formatRupiah(total),
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: accent,
                        letterSpacing: -0.3,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: widget.isDark
                            ? Colors.black.withValues(alpha: 0.28)
                            : Colors.white.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$confirmed/$totalParts ${context.tr('groupPlanPaidProgress')}',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: titleColor),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 7,
                  backgroundColor: accent.withValues(alpha: 0.18),
                  valueColor: AlwaysStoppedAnimation<Color>(accent),
                ),
              ),
            ],
          ),
        ),
        if (plan.paymentInfo != null && plan.paymentInfo!.isNotEmpty) ...[
          const SizedBox(height: 8),
          InkWell(
            onTap: () {
              Clipboard.setData(ClipboardData(text: plan.paymentInfo!));
              LajuToast.success(context, context.tr('groupPlanPaymentInfoCopied'));
            },
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: rowBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: rowBorder),
              ),
              child: Row(
                children: [
                  Icon(Icons.credit_card_rounded, size: 15, color: accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      plan.paymentInfo!,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: titleColor),
                    ),
                  ),
                  Icon(Icons.copy_rounded, size: 14, color: subColor),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        ...plan.splitParticipants.map((p) {
          final isMe = p.userId == myUserId;
          final isConfirmed = p.status == 'CONFIRMED';
          final isPaid = p.status == 'PAID';

          Color stColor = subColor;
          String stLabel = context.tr('groupPlanStatusUnpaid');
          if (isConfirmed) {
            stColor = const Color(0xFF10B981);
            stLabel = context.tr('groupPlanStatusSettled');
          } else if (isPaid) {
            stColor = const Color(0xFFF59E0B);
            stLabel = context.tr('groupPlanStatusWaiting');
          }

          return Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: rowBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isConfirmed ? const Color(0xFF10B981).withValues(alpha: 0.3) : rowBorder,
                width: 0.9,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isMe ? '${p.username} (${context.tr('groupPlanYouSuffix')})' : p.username,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: isMe ? FontWeight.w700 : FontWeight.w600,
                          color: titleColor,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        _formatRupiah(p.amount),
                        style: TextStyle(fontSize: 11.5, color: subColor, fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ),
                if (isCreator && !isConfirmed)
                  InkWell(
                    onTap: () => GroupPlanService.instance.updateSplitStatus(
                      plan.conversationId,
                      plan.id,
                      targetUserId: p.userId,
                      status: 'CONFIRMED',
                    ),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        context.tr('groupPlanConfirmPaid'),
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF10B981),
                        ),
                      ),
                    ),
                  )
                else if (isMe && p.status == 'UNPAID')
                  InkWell(
                    onTap: () => GroupPlanService.instance.updateSplitStatus(
                      plan.conversationId,
                      plan.id,
                      status: 'PAID',
                    ),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        context.tr('groupPlanMarkPaid'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ),
                  )
                else
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      color: stColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      stLabel,
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: stColor),
                    ),
                  ),
              ],
            ),
          );
        }),
      ],
    );
  }
}
