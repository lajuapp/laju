import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/core.dart';
import '../../domain/models/group_plan_model.dart';
import '../../domain/services/group_plan_service.dart';

class GroupMemberOption {
  final String userId;
  final String username;

  const GroupMemberOption({required this.userId, required this.username});
}

/// Modal bottom sheet to create a Group Poll, Shared Checklist, Event, or Split Bill.
class CreateGroupPlanSheet extends StatefulWidget {
  final String conversationId;
  final GroupPlanType initialType;
  final List<GroupMemberOption> members;
  final String? prefilledItemText;

  const CreateGroupPlanSheet({
    super.key,
    required this.conversationId,
    required this.initialType,
    this.members = const [],
    this.prefilledItemText,
  });

  static Future<GroupPlanModel?> show(
    BuildContext context, {
    required String conversationId,
    required GroupPlanType type,
    List<GroupMemberOption> members = const [],
    String? prefilledItemText,
  }) {
    return showModalBottomSheet<GroupPlanModel>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => CreateGroupPlanSheet(
        conversationId: conversationId,
        initialType: type,
        members: members,
        prefilledItemText: prefilledItemText,
      ),
    );
  }

  @override
  State<CreateGroupPlanSheet> createState() => _CreateGroupPlanSheetState();
}

class _CreateGroupPlanSheetState extends State<CreateGroupPlanSheet> {
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _locationCtrl = TextEditingController();
  final _totalAmountCtrl = TextEditingController();
  final _paymentInfoCtrl = TextEditingController();

  late final List<TextEditingController> _itemCtrls;
  final Map<int, String?> _itemAssignees = {};
  final Set<String> _selectedSplitMembers = {};

  bool _allowMultiple = false;
  bool _isAnonymous = false;
  DateTime? _dueAt;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialType == GroupPlanType.poll) {
      _itemCtrls = [TextEditingController(), TextEditingController()];
    } else if (widget.initialType == GroupPlanType.checklist) {
      _itemCtrls = [
        TextEditingController(text: widget.prefilledItemText ?? ''),
        TextEditingController(),
      ];
    } else {
      _itemCtrls = [];
    }

    if (widget.initialType == GroupPlanType.event) {
      final tomorrow = DateTime.now().add(const Duration(hours: 24));
      _dueAt = DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 19, 0);
    }

    for (final m in widget.members) {
      _selectedSplitMembers.add(m.userId);
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _locationCtrl.dispose();
    _totalAmountCtrl.dispose();
    _paymentInfoCtrl.dispose();
    for (final c in _itemCtrls) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDateTime() async {
    final now = DateTime.now();
    final initial = _dueAt ?? now.add(const Duration(hours: 2));
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;
    setState(() {
      _dueAt = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    });
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      LajuToast.error(context, context.tr('groupPlanErrTitleRequired'));
      return;
    }

    setState(() => _submitting = true);
    try {
      GroupPlanModel? created;
      switch (widget.initialType) {
        case GroupPlanType.poll:
          final opts = _itemCtrls.map((c) => c.text.trim()).where((s) => s.isNotEmpty).toList();
          if (opts.length < 2) {
            LajuToast.error(context, context.tr('groupPlanErrMinPollOptions'));
            return;
          }
          created = await GroupPlanService.instance.createPoll(
            conversationId: widget.conversationId,
            title: title,
            options: opts,
            allowMultiple: _allowMultiple,
            isAnonymous: _isAnonymous,
            dueAt: _dueAt,
          );
          break;

        case GroupPlanType.checklist:
          final items = <Map<String, dynamic>>[];
          for (int i = 0; i < _itemCtrls.length; i++) {
            final label = _itemCtrls[i].text.trim();
            if (label.isNotEmpty) {
              items.add({
                'label': label,
                if (_itemAssignees[i] != null) 'assigneeUserId': _itemAssignees[i],
              });
            }
          }
          if (items.isEmpty) {
            LajuToast.error(context, context.tr('groupPlanErrMinChecklistItems'));
            return;
          }
          created = await GroupPlanService.instance.createChecklist(
            conversationId: widget.conversationId,
            title: title,
            description: _descCtrl.text.trim(),
            items: items,
          );
          break;

        case GroupPlanType.event:
          if (_dueAt == null) {
            LajuToast.error(context, context.tr('groupPlanErrEventDateRequired'));
            return;
          }
          created = await GroupPlanService.instance.createEvent(
            conversationId: widget.conversationId,
            title: title,
            description: _descCtrl.text.trim(),
            dueAt: _dueAt!,
            location: _locationCtrl.text.trim(),
          );
          break;

        case GroupPlanType.splitBill:
          final digitsOnly = _totalAmountCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
          final total = int.tryParse(digitsOnly) ?? 0;
          if (total <= 0) {
            LajuToast.error(context, context.tr('groupPlanErrValidAmountRequired'));
            return;
          }
          created = await GroupPlanService.instance.createSplitBill(
            conversationId: widget.conversationId,
            title: title,
            description: _descCtrl.text.trim(),
            totalAmount: total,
            paymentInfo: _paymentInfoCtrl.text.trim(),
            participantUserIds: _selectedSplitMembers.isNotEmpty
                ? _selectedSplitMembers.toList()
                : null,
          );
          break;
      }

      if (mounted) {
        if (created != null) {
          Navigator.pop(context, created);
        } else {
          LajuToast.error(context, context.tr('groupPlanCreateFailed'));
        }
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF1E293B) : Colors.white;
    final textPrimary = isDark ? Colors.white : const Color(0xFF0F172A);
    final textSecondary = isDark ? Colors.white60 : const Color(0xFF64748B);
    final inputFill = isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC);

    final (heading, icon, color) = switch (widget.initialType) {
      GroupPlanType.poll => (context.tr('groupPlanCreatePollTitle'), Icons.poll_rounded, const Color(0xFF8B5CF6)),
      GroupPlanType.checklist => (context.tr('groupPlanCreateChecklistTitle'), Icons.checklist_rounded, const Color(0xFF10B981)),
      GroupPlanType.event => (context.tr('groupPlanCreateEventTitle'), Icons.event_rounded, const Color(0xFF0EA5E9)),
      GroupPlanType.splitBill => (context.tr('groupPlanCreateSplitTitle'), Icons.account_balance_wallet_rounded, const Color(0xFFF59E0B)),
    };

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 48, 12, 12),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(24),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: isDark ? Colors.white24 : Colors.black12,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(icon, color: color, size: 20),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      heading,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: textPrimary),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                TextField(
                  controller: _titleCtrl,
                  style: TextStyle(color: textPrimary, fontWeight: FontWeight.w600),
                  decoration: InputDecoration(
                    labelText: widget.initialType == GroupPlanType.poll
                        ? context.tr('groupPlanPollQuestionLabel')
                        : context.tr('groupPlanTitleLabel'),
                    labelStyle: TextStyle(color: textSecondary),
                    filled: true,
                    fillColor: inputFill,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                if (widget.initialType == GroupPlanType.poll) ...[
                  ...List.generate(_itemCtrls.length, (idx) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _itemCtrls[idx],
                                style: TextStyle(color: textPrimary),
                                decoration: InputDecoration(
                                  hintText: '${context.tr('groupPlanOptionHint')} ${idx + 1}',
                                  hintStyle: TextStyle(color: textSecondary),
                                  filled: true,
                                  fillColor: inputFill,
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                            ),
                            if (_itemCtrls.length > 2)
                              IconButton(
                                icon: Icon(Icons.remove_circle_outline, color: textSecondary, size: 20),
                                onPressed: () {
                                  setState(() {
                                    _itemCtrls[idx].dispose();
                                    _itemCtrls.removeAt(idx);
                                  });
                                },
                              ),
                          ],
                        ),
                      )),
                  if (_itemCtrls.length < 10)
                    TextButton.icon(
                      onPressed: () => setState(() => _itemCtrls.add(TextEditingController())),
                      icon: Icon(Icons.add_rounded, color: color, size: 18),
                      label: Text(
                        context.tr('groupPlanAddOptionBtn'),
                        style: TextStyle(color: color, fontWeight: FontWeight.w700),
                      ),
                    ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    activeColor: color,
                    title: Text(
                      context.tr('groupPlanAllowMultiple'),
                      style: TextStyle(fontSize: 13.5, color: textPrimary),
                    ),
                    value: _allowMultiple,
                    onChanged: (v) => setState(() => _allowMultiple = v),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    activeColor: color,
                    title: Text(
                      context.tr('groupPlanAnonymousVoting'),
                      style: TextStyle(fontSize: 13.5, color: textPrimary),
                    ),
                    value: _isAnonymous,
                    onChanged: (v) => setState(() => _isAnonymous = v),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.timer_outlined, color: color),
                    title: Text(
                      _dueAt != null
                          ? '${context.tr('groupPlanDeadlinePrefix')}: ${DateFormat('dd MMM yyyy, HH:mm').format(_dueAt!)}'
                          : context.tr('groupPlanVoteDeadlineOptional'),
                      style: TextStyle(fontSize: 13.5, color: textPrimary),
                    ),
                    trailing: _dueAt != null
                        ? IconButton(
                            icon: Icon(Icons.clear, size: 18, color: textSecondary),
                            onPressed: () => setState(() => _dueAt = null),
                          )
                        : null,
                    onTap: _pickDateTime,
                  ),
                ],

                if (widget.initialType == GroupPlanType.checklist) ...[
                  ...List.generate(_itemCtrls.length, (idx) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _itemCtrls[idx],
                                style: TextStyle(color: textPrimary),
                                decoration: InputDecoration(
                                  hintText: '${context.tr('groupPlanTaskItemHint')} ${idx + 1}',
                                  hintStyle: TextStyle(color: textSecondary),
                                  filled: true,
                                  fillColor: inputFill,
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                    borderSide: BorderSide.none,
                                  ),
                                ),
                              ),
                            ),
                            if (widget.members.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              PopupMenuButton<String?>(
                                tooltip: context.tr('groupPlanPicLabel'),
                                icon: Icon(
                                  _itemAssignees[idx] != null
                                      ? Icons.person_rounded
                                      : Icons.person_add_alt_1_outlined,
                                  color: _itemAssignees[idx] != null ? color : textSecondary,
                                  size: 20,
                                ),
                                onSelected: (uid) => setState(() => _itemAssignees[idx] = uid),
                                itemBuilder: (ctx) => [
                                  PopupMenuItem<String?>(
                                    value: null,
                                    child: Text(ctx.tr('groupPlanNoPic')),
                                  ),
                                  ...widget.members.map((m) => PopupMenuItem<String?>(
                                        value: m.userId,
                                        child: Text('@${m.username}'),
                                      )),
                                ],
                              ),
                            ],
                          ],
                        ),
                      )),
                  TextButton.icon(
                    onPressed: () => setState(() => _itemCtrls.add(TextEditingController())),
                    icon: Icon(Icons.add_rounded, color: color, size: 18),
                    label: Text(
                      context.tr('groupPlanAddChecklistItemBtn'),
                      style: TextStyle(color: color, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],

                if (widget.initialType == GroupPlanType.event) ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.calendar_month_rounded, color: color),
                    title: Text(
                      _dueAt != null
                          ? DateFormat('EEE, dd MMM yyyy • HH:mm').format(_dueAt!)
                          : context.tr('groupPlanPickEventDateTime'),
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: textPrimary),
                    ),
                    subtitle: Text(
                      context.tr('groupPlanAutoReminderHint'),
                      style: TextStyle(fontSize: 11.5, color: textSecondary),
                    ),
                    onTap: _pickDateTime,
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _locationCtrl,
                    style: TextStyle(color: textPrimary),
                    decoration: InputDecoration(
                      labelText: context.tr('groupPlanLocationOptional'),
                      labelStyle: TextStyle(color: textSecondary),
                      prefixIcon: Icon(Icons.location_on_outlined, color: color),
                      filled: true,
                      fillColor: inputFill,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _descCtrl,
                    maxLines: 2,
                    style: TextStyle(color: textPrimary),
                    decoration: InputDecoration(
                      labelText: context.tr('groupPlanNotesOptional'),
                      labelStyle: TextStyle(color: textSecondary),
                      filled: true,
                      fillColor: inputFill,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ],

                if (widget.initialType == GroupPlanType.splitBill) ...[
                  TextField(
                    controller: _totalAmountCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(color: textPrimary, fontSize: 16, fontWeight: FontWeight.w700),
                    decoration: InputDecoration(
                      labelText: context.tr('groupPlanTotalAmountLabel'),
                      prefixText: 'Rp ',
                      labelStyle: TextStyle(color: textSecondary),
                      filled: true,
                      fillColor: inputFill,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _paymentInfoCtrl,
                    style: TextStyle(color: textPrimary),
                    decoration: InputDecoration(
                      labelText: context.tr('groupPlanPaymentInfoLabel'),
                      hintText: context.tr('groupPlanPaymentInfoHint'),
                      labelStyle: TextStyle(color: textSecondary),
                      hintStyle: TextStyle(color: textSecondary),
                      filled: true,
                      fillColor: inputFill,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  if (widget.members.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Builder(builder: (_) {
                      final total = int.tryParse(
                              _totalAmountCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ??
                          0;
                      final count = _selectedSplitMembers.length;
                      final per = (total > 0 && count > 0) ? (total / count).ceil() : 0;
                      return Text(
                        '${context.tr('groupPlanMembersIncluded')} ($count ${context.tr('groupPlanSelectedLabel')}'
                        '${per > 0 ? ' • ~Rp $per${context.tr('groupPlanPerPersonSuffix')}' : ''}):',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: textSecondary),
                      );
                    }),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: widget.members.map((m) {
                        final selected = _selectedSplitMembers.contains(m.userId);
                        return FilterChip(
                          label: Text(m.username, style: const TextStyle(fontSize: 12)),
                          selected: selected,
                          selectedColor: color.withValues(alpha: 0.22),
                          checkmarkColor: color,
                          onSelected: (v) {
                            setState(() {
                              if (v) {
                                _selectedSplitMembers.add(m.userId);
                              } else {
                                _selectedSplitMembers.remove(m.userId);
                              }
                            });
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ],

                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: color,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: _submitting ? null : _submit,
                    child: _submitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Text(
                            context.tr('groupPlanSendToGroup'),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
