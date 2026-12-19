import 'package:flutter/material.dart';
import '../../../../core/core.dart';
import '../../domain/models/group_plan_model.dart';
import '../../domain/services/group_plan_service.dart';

/// Compact swipeable/cyclable Pinned Messages banner placed right below the chat AppBar.
class PinnedMessagesBanner extends StatefulWidget {
  final String conversationId;
  final ValueChanged<String>? onJumpToMessage;

  const PinnedMessagesBanner({
    super.key,
    required this.conversationId,
    this.onJumpToMessage,
  });

  @override
  State<PinnedMessagesBanner> createState() => _PinnedMessagesBannerState();
}

class _PinnedMessagesBannerState extends State<PinnedMessagesBanner> {
  int _activeIndex = 0;

  @override
  void initState() {
    super.initState();
    GroupPlanService.instance.loadPins(widget.conversationId);
  }

  void _showAllPinsSheet(BuildContext context, List<PinnedMessageModel> pins, bool isDark) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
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
                Row(
                  children: [
                    const Icon(Icons.push_pin_rounded, color: AppColors.primary, size: 20),
                    const SizedBox(width: 8),
                    Text(
                      '${ctx.tr('groupPlanPinnedListHeader')} (${pins.length})',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF111827),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ...pins.map((pin) => ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                      leading: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.push_pin_rounded, color: AppColors.primary, size: 18),
                      ),
                      title: Text(
                        pin.previewText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : const Color(0xFF111827),
                        ),
                      ),
                      subtitle: Text(
                        '${ctx.tr('groupPlanPinnedByFrom')} ${pin.senderUsername} • ${ctx.tr('groupPlanPinnedByLabel')} ${pin.pinnedByUsername}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isDark ? Colors.white60 : Colors.black54,
                        ),
                      ),
                      trailing: IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: isDark ? Colors.white54 : Colors.black45,
                        ),
                        tooltip: ctx.tr('groupPlanUnpinTooltip'),
                        onPressed: () async {
                          await GroupPlanService.instance.unpinMessage(
                            widget.conversationId,
                            pin.messageId,
                          );
                          if (ctx.mounted && pins.length <= 1) {
                            Navigator.pop(ctx);
                          }
                        },
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        widget.onJumpToMessage?.call(pin.messageId);
                      },
                    )),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);

    return ValueListenableBuilder<List<PinnedMessageModel>>(
      valueListenable: GroupPlanService.instance.pinsNotifier(widget.conversationId),
      builder: (context, pins, _) {
        if (pins.isEmpty) return const SizedBox.shrink();

        final safeIdx = _activeIndex % pins.length;
        final current = pins[safeIdx];

        return Material(
          color: isDark ? const Color(0xFF16202A) : const Color(0xFFF8FAFC),
          elevation: 1,
          child: InkWell(
            onTap: () {
              widget.onJumpToMessage?.call(current.messageId);
              if (pins.length > 1) {
                setState(() => _activeIndex = (safeIdx + 1) % pins.length);
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.06),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(pins.length, (i) {
                      final active = i == safeIdx;
                      return Container(
                        width: 3,
                        height: pins.length == 1 ? 26 : (26 / pins.length).clamp(5.0, 12.0),
                        margin: const EdgeInsets.symmetric(vertical: 1),
                        decoration: BoxDecoration(
                          color: active
                              ? AppColors.primary
                              : (isDark ? Colors.white24 : Colors.black12),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.push_pin_rounded, size: 12, color: AppColors.primary),
                            const SizedBox(width: 4),
                            Text(
                              pins.length > 1
                                  ? '${context.tr('groupPlanPinnedHeader')} (${safeIdx + 1}/${pins.length})'
                                  : context.tr('groupPlanPinnedHeader'),
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          current.previewText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark ? Colors.white.withValues(alpha: 0.9) : const Color(0xFF1E293B),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (pins.length > 1)
                    IconButton(
                      icon: Icon(
                        Icons.list_rounded,
                        size: 18,
                        color: isDark ? Colors.white70 : Colors.black54,
                      ),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      tooltip: context.tr('groupPlanViewAllPinsTooltip'),
                      onPressed: () => _showAllPinsSheet(context, pins, isDark),
                    ),
                  IconButton(
                    icon: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: isDark ? Colors.white54 : Colors.black45,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    tooltip: context.tr('groupPlanUnpinTooltip'),
                    onPressed: () => GroupPlanService.instance.unpinMessage(
                      widget.conversationId,
                      current.messageId,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
