import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../../../core/core.dart';
import '../../domain/models/group_plan_model.dart';
import '../../domain/services/group_plan_service.dart';

/// Renders interactive Poll, Shared Checklist, Group Event (RSVP), and Split Bill
/// cards seamlessly inside chat bubbles and inside the Group Info "Group Plans" hub.
class GroupPlanCard extends StatefulWidget {
  final String conversationId;
  final String planId;
  final GroupPlanType? fallbackType;
  final String? fallbackTitle;
  final bool isOutgoing;
  final bool isDark;
  final VoidCallback? onShareLiveLocation;

  const GroupPlanCard({
    super.key,
    required this.conversationId,
    required this.planId,
    this.fallbackType,
    this.fallbackTitle,
    this.isOutgoing = false,
    required this.isDark,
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

  Widget _buildLoadingSkeleton() {
    final textColor = widget.isDark ? Colors.white : const Color(0xFF111827);
    return Container(
      width: 268,
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              widget.fallbackTitle ?? context.tr('groupPlanLoading'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: textColor),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlanBody(GroupPlanModel plan) {
    final isDark = widget.isDark;
    final titleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subColor = isDark ? Colors.white70 : const Color(0xFF475569);
    final cardSurface = isDark
        ? Colors.black.withValues(alpha: 0.22)
        : Colors.white.withValues(alpha: 0.85);
    final myUserId = ApiClient.instance.userId ?? '';

    late final Color accent;
    late final IconData badgeIcon;
    late final String badgeLabel;

    switch (plan.type) {
      case GroupPlanType.poll:
        accent = const Color(0xFF8B5CF6);
        badgeIcon = Icons.poll_rounded;
        badgeLabel = context.tr('groupPlanBadgePoll');
        break;
      case GroupPlanType.checklist:
        accent = const Color(0xFF10B981);
        badgeIcon = Icons.checklist_rounded;
        badgeLabel = context.tr('groupPlanBadgeChecklist');
        break;
      case GroupPlanType.event:
        accent = const Color(0xFF0EA5E9);
        badgeIcon = Icons.event_rounded;
        badgeLabel = context.tr('groupPlanBadgeEvent');
        break;
      case GroupPlanType.splitBill:
        accent = const Color(0xFFF59E0B);
        badgeIcon = Icons.account_balance_wallet_rounded;
        badgeLabel = context.tr('groupPlanBadgeSplitBill');
        break;
    }

    return Container(
      width: 274,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.35), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(badgeIcon, size: 12, color: accent),
                    const SizedBox(width: 4),
                    Text(
                      badgeLabel,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: accent,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              if (plan.status != GroupPlanStatus.active)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: (plan.status == GroupPlanStatus.completed
                            ? const Color(0xFF10B981)
                            : Colors.grey)
                        .withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(6),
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
          ),
          const SizedBox(height: 8),

          Text(
            plan.title,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: titleColor,
              height: 1.25,
            ),
          ),
          if (plan.description != null && plan.description!.trim().isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              plan.description!,
              style: TextStyle(fontSize: 12, color: subColor, height: 1.3),
            ),
          ],
          const SizedBox(height: 10),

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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (plan.isAnonymous || plan.allowMultiple || plan.dueAt != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              [
                if (plan.allowMultiple) context.tr('groupPlanPollMultiHint'),
                if (plan.isAnonymous) context.tr('groupPlanAnonymousVoting'),
                if (plan.dueAt != null)
                  '${context.tr('groupPlanClosesAt')} ${DateFormat('dd MMM HH:mm').format(plan.dueAt!.toLocal())}',
              ].join(' • '),
              style: TextStyle(fontSize: 10.5, color: subColor),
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
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: opt.votedByMe
                      ? accent
                      : (widget.isDark ? Colors.white12 : Colors.black12),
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
                      child: Container(color: accent.withValues(alpha: opt.votedByMe ? 0.25 : 0.13)),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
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
                          size: 16,
                          color: opt.votedByMe ? accent : subColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            opt.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: opt.votedByMe ? FontWeight.w700 : FontWeight.w500,
                              color: titleColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${opt.voteCount} ($pct%)',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: opt.votedByMe ? accent : subColor,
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
        const SizedBox(height: 4),
        Row(
          children: [
            Text(
              '${plan.totalVoters} ${context.tr('groupPlanVoters')}',
              style: TextStyle(fontSize: 11, color: subColor),
            ),
            const Spacer(),
            if (totalVotes > 0)
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _busy ? null : () => _handleConvertPollToEvent(plan),
                icon: Icon(Icons.event_available_rounded, size: 14, color: accent),
                label: Text(
                  context.tr('groupPlanConvertToEvent'),
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accent),
                ),
              ),
            if (plan.creatorId == myUserId && plan.status == GroupPlanStatus.active) ...[
              const SizedBox(width: 4),
              InkWell(
                onTap: () => GroupPlanService.instance.closePlan(plan.conversationId, plan.id),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    context.tr('groupPlanCloseAction'),
                    style: TextStyle(fontSize: 11, color: subColor, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ],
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 6,
                  backgroundColor: accent.withValues(alpha: 0.15),
                  valueColor: AlwaysStoppedAnimation<Color>(accent),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$done/$total',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accent),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ...plan.items.map((item) => InkWell(
              onTap: () => GroupPlanService.instance.toggleChecklistItem(
                plan.conversationId,
                plan.id,
                item.id,
                !item.isDone,
              ),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      item.isDone
                          ? Icons.check_box_rounded
                          : Icons.check_box_outline_blank_rounded,
                      size: 18,
                      color: item.isDone ? accent : subColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.label,
                            style: TextStyle(
                              fontSize: 13,
                              color: item.isDone ? subColor : titleColor,
                              decoration: item.isDone ? TextDecoration.lineThrough : null,
                            ),
                          ),
                          if (item.assigneeUsername != null || item.doneByUsername != null)
                            Text(
                              item.isDone && item.doneByUsername != null
                                  ? '${context.tr('groupPlanDoneBy')} @${item.doneByUsername}'
                                  : '${context.tr('groupPlanPicLabel')}: @${item.assigneeUsername}',
                              style: TextStyle(fontSize: 10.5, color: accent),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )),
        const SizedBox(height: 6),
        InkWell(
          onTap: () => _promptAddChecklistItem(plan),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_circle_outline_rounded, size: 15, color: accent),
                const SizedBox(width: 5),
                Text(
                  context.tr('groupPlanAddItemBtn'),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: accent),
                ),
              ],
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

    Widget rsvpBtn(String code, String label, int count, Color color) {
      final selected = rsvp.myStatus == code;
      return Expanded(
        child: InkWell(
          onTap: plan.isClosed
              ? null
              : () => GroupPlanService.instance.rsvpEvent(plan.conversationId, plan.id, code),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
            decoration: BoxDecoration(
              color: selected ? color.withValues(alpha: 0.2) : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? color : (widget.isDark ? Colors.white12 : Colors.black12),
                width: selected ? 1.4 : 1,
              ),
            ),
            child: Column(
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: selected ? color : titleColor,
                  ),
                ),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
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
        Row(
          children: [
            Icon(Icons.schedule_rounded, size: 14, color: accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                dateStr,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: titleColor),
              ),
            ),
          ],
        ),
        if (plan.location != null && plan.location!.isNotEmpty) ...[
          const SizedBox(height: 5),
          Row(
            children: [
              Icon(Icons.location_on_rounded, size: 14, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  plan.location!,
                  style: TextStyle(fontSize: 12, color: subColor),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            rsvpBtn('GOING', context.tr('groupPlanRsvpGoing'), rsvp.going.length, const Color(0xFF10B981)),
            const SizedBox(width: 6),
            rsvpBtn('MAYBE', context.tr('groupPlanRsvpMaybe'), rsvp.maybe.length, const Color(0xFFF59E0B)),
            const SizedBox(width: 6),
            rsvpBtn('NOT_GOING', context.tr('groupPlanRsvpNotGoing'), rsvp.notGoing.length, const Color(0xFFEF4444)),
          ],
        ),
        if (rsvp.going.isNotEmpty) ...[
          const SizedBox(height: 7),
          Text(
            '${context.tr('groupPlanRsvpGoing')}: ${rsvp.going.take(4).map((u) => u.username).join(', ')}'
            '${rsvp.going.length > 4 ? ' +${rsvp.going.length - 4}' : ''}',
            style: TextStyle(fontSize: 11, color: subColor),
          ),
        ],
        if (widget.onShareLiveLocation != null && !plan.isClosed) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: accent.withValues(alpha: 0.5)),
                padding: const EdgeInsets.symmetric(vertical: 6),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: widget.onShareLiveLocation,
              icon: Icon(Icons.my_location_rounded, size: 14, color: accent),
              label: Text(
                context.tr('groupPlanShareLiveLocationOtw'),
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: accent),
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _formatRupiah(total),
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: accent),
            ),
            Text(
              '$confirmed/$totalParts ${context.tr('groupPlanPaidProgress')}',
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: subColor),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: progress,
            minHeight: 6,
            backgroundColor: accent.withValues(alpha: 0.16),
            valueColor: AlwaysStoppedAnimation<Color>(accent),
          ),
        ),
        if (plan.paymentInfo != null && plan.paymentInfo!.isNotEmpty) ...[
          const SizedBox(height: 8),
          InkWell(
            onTap: () {
              Clipboard.setData(ClipboardData(text: plan.paymentInfo!));
              LajuToast.success(context, context.tr('groupPlanPaymentInfoCopied'));
            },
            borderRadius: BorderRadius.circular(8),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.credit_card_rounded, size: 13, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      plan.paymentInfo!,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: titleColor),
                    ),
                  ),
                  Icon(Icons.copy_rounded, size: 13, color: subColor),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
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

          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 3.5),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isMe ? '${p.username} (${context.tr('groupPlanYouSuffix')})' : p.username,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: isMe ? FontWeight.w700 : FontWeight.w500,
                          color: titleColor,
                        ),
                      ),
                      Text(
                        _formatRupiah(p.amount),
                        style: TextStyle(fontSize: 11, color: subColor),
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
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        context.tr('groupPlanConfirmPaid'),
                        style: const TextStyle(
                          fontSize: 10.5,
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
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        context.tr('groupPlanMarkPaid'),
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ),
                  )
                else
                  Text(
                    stLabel,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: stColor),
                  ),
              ],
            ),
          );
        }),
      ],
    );
  }
}
