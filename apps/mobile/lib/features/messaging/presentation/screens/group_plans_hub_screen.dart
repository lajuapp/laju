import 'package:flutter/material.dart';
import '../../../../core/core.dart';
import '../../domain/models/group_plan_model.dart';
import '../../domain/services/group_plan_service.dart';
import '../widgets/group_plan_card.dart';
import '../widgets/create_group_plan_sheet.dart';

/// Unified "Group Plans" hub accessible from Group Info and Group Chat menu.
/// Aggregates all Polls, Shared Checklists, Events (RSVP), and Split Bills.
class GroupPlansHubScreen extends StatefulWidget {
  final String groupId;
  final String groupName;
  final List<GroupMemberOption> members;

  const GroupPlansHubScreen({
    super.key,
    required this.groupId,
    required this.groupName,
    this.members = const [],
  });

  @override
  State<GroupPlansHubScreen> createState() => _GroupPlansHubScreenState();
}

class _GroupPlansHubScreenState extends State<GroupPlansHubScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
    GroupPlanService.instance.loadPlans(widget.groupId);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _openCreatePicker(bool isDark) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        margin: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E293B) : Colors.white,
          borderRadius: BorderRadius.circular(22),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ctx.tr('groupPlanCreateNew'),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: isDark ? Colors.white : const Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 10),
                _pickerTile(
                  ctx,
                  icon: Icons.poll_rounded,
                  color: const Color(0xFF8B5CF6),
                  title: ctx.tr('groupPlanCreatePollTitle'),
                  subtitle: ctx.tr('groupPlanPollSubtitle'),
                  type: GroupPlanType.poll,
                  isDark: isDark,
                ),
                _pickerTile(
                  ctx,
                  icon: Icons.checklist_rounded,
                  color: const Color(0xFF10B981),
                  title: ctx.tr('groupPlanCreateChecklistTitle'),
                  subtitle: ctx.tr('groupPlanChecklistSubtitle'),
                  type: GroupPlanType.checklist,
                  isDark: isDark,
                ),
                _pickerTile(
                  ctx,
                  icon: Icons.event_rounded,
                  color: const Color(0xFF0EA5E9),
                  title: ctx.tr('groupPlanCreateEventTitle'),
                  subtitle: ctx.tr('groupPlanEventSubtitle'),
                  type: GroupPlanType.event,
                  isDark: isDark,
                ),
                _pickerTile(
                  ctx,
                  icon: Icons.account_balance_wallet_rounded,
                  color: const Color(0xFFF59E0B),
                  title: ctx.tr('groupPlanCreateSplitTitle'),
                  subtitle: ctx.tr('groupPlanSplitSubtitle'),
                  type: GroupPlanType.splitBill,
                  isDark: isDark,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pickerTile(
    BuildContext sheetCtx, {
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required GroupPlanType type,
    required bool isDark,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: color, size: 22),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          color: isDark ? Colors.white : const Color(0xFF0F172A),
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 12, color: isDark ? Colors.white60 : Colors.black54),
      ),
      onTap: () async {
        Navigator.pop(sheetCtx);
        await CreateGroupPlanSheet.show(
          context,
          conversationId: widget.groupId,
          type: type,
          members: widget.members,
        );
      },
    );
  }

  Widget _buildPlanList(List<GroupPlanModel> plans, bool isDark, GroupPlanType? filter) {
    final items = filter == null ? plans : plans.where((p) => p.type == filter).toList();

    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.event_note_rounded,
                size: 52,
                color: isDark ? Colors.white24 : Colors.black26,
              ),
              const SizedBox(height: 12),
              Text(
                context.tr('groupPlanEmptyCategoryTitle'),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: isDark ? Colors.white70 : const Color(0xFF334155),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                context.tr('groupPlanEmptyCategoryDesc'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: isDark ? Colors.white38 : Colors.black45,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => GroupPlanService.instance.loadPlans(widget.groupId),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 92),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, idx) {
          final plan = items[idx];
          return Center(
            child: SizedBox(
              width: double.infinity,
              child: GroupPlanCard(
                conversationId: widget.groupId,
                planId: plan.id,
                fallbackType: plan.type,
                fallbackTitle: plan.title,
                isDark: isDark,
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);

    return Scaffold(
      backgroundColor: isDark ? AppColors.darkBackground : const Color(0xFFF8FAFC),
      appBar: AppBar(
        backgroundColor: isDark ? AppColors.darkSurface : Colors.white,
        elevation: 0.5,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr('groupPlansTitle'),
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: isDark ? Colors.white : const Color(0xFF0F172A),
              ),
            ),
            Text(
              widget.groupName,
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : Colors.black54,
              ),
            ),
          ],
        ),
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.start,
          indicatorColor: AppColors.primary,
          labelColor: AppColors.primary,
          unselectedLabelColor: isDark ? Colors.white60 : Colors.black54,
          tabs: [
            Tab(text: context.tr('groupPlansAllTab')),
            Tab(text: context.tr('groupPlanPoll')),
            Tab(text: context.tr('groupPlanChecklist')),
            Tab(text: context.tr('groupPlanEvent')),
            Tab(text: context.tr('groupPlanSplitBill')),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.primary,
        onPressed: () => _openCreatePicker(isDark),
        icon: const Icon(Icons.add_rounded, color: Colors.white),
        label: Text(
          context.tr('groupPlanCreateBtn'),
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        ),
      ),
      body: ValueListenableBuilder<List<GroupPlanModel>>(
        valueListenable: GroupPlanService.instance.plansNotifier(widget.groupId),
        builder: (context, plans, _) {
          return TabBarView(
            controller: _tabController,
            children: [
              _buildPlanList(plans, isDark, null),
              _buildPlanList(plans, isDark, GroupPlanType.poll),
              _buildPlanList(plans, isDark, GroupPlanType.checklist),
              _buildPlanList(plans, isDark, GroupPlanType.event),
              _buildPlanList(plans, isDark, GroupPlanType.splitBill),
            ],
          );
        },
      ),
    );
  }
}
