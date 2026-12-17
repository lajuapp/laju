import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/core.dart';
import '../../domain/laju_verify_service.dart';
import '../widgets/external_auth_approval_sheet.dart';
import 'connected_apps_screen.dart';

class LajuVerifyScreen extends StatefulWidget {
  const LajuVerifyScreen({super.key});

  @override
  State<LajuVerifyScreen> createState() => _LajuVerifyScreenState();
}

class _LajuVerifyScreenState extends State<LajuVerifyScreen> {
  Timer? _tickTimer;

  @override
  void initState() {
    super.initState();
    LajuVerifyService.instance.fetchInbox();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  String _formatOtp(String code) {
    if (code.length == 6) {
      return '${code.substring(0, 3)} ${code.substring(3)}';
    }
    return code;
  }

  String _formatCountdown(DateTime expiresAt) {
    final diff = expiresAt.difference(DateTime.now()).inSeconds;
    if (diff <= 0) return '00:00';
    final m = (diff ~/ 60).toString().padLeft(2, '0');
    final s = (diff % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _confirmBlockApp(LajuVerifyItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('lajuVerifyBlockConfirmTitle')),
        content: Text('${item.appName} — ${ctx.tr('lajuVerifyBlockConfirmDesc')}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.tr('cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
            ),
            child: Text(ctx.tr('lajuVerifyBlockAppBtn')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      final ok = await LajuVerifyService.instance.blockApp(item.appId);
      if (mounted) {
        if (ok) {
          LajuToast.success(context, context.tr('lajuVerifyAppBlockedToast'));
        } else {
          LajuToast.error(context, context.tr('lajuVerifyActionFailed'));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    final bg = isDark ? AppColors.darkBackground : const Color(0xFFF8FAFC);
    final cardBg = isDark ? AppColors.darkSurface : Colors.white;
    final textPrimary = isDark ? Colors.white : const Color(0xFF0F172A);
    final textSecondary = isDark ? AppColors.darkTextSecondary : const Color(0xFF64748B);

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: cardBg,
        elevation: 0.5,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.verified_rounded, color: AppColors.primary, size: 18),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'LAJU Verify',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: textPrimary),
                ),
                Text(
                  context.tr('lajuVerifyOfficialChannelSub'),
                  style: TextStyle(fontSize: 11, color: textSecondary),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.apps_rounded, color: textPrimary),
            tooltip: context.tr('lajuVerifyConnectedApps'),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ConnectedAppsScreen()),
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: LajuVerifyService.instance,
        builder: (context, _) {
          final items = LajuVerifyService.instance.items;
          if (items.isEmpty) {
            return RefreshIndicator(
              onRefresh: LajuVerifyService.instance.fetchInbox,
              child: ListView(
                padding: const EdgeInsets.all(32),
                children: [
                  const SizedBox(height: 60),
                  Center(
                    child: Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.primary.withValues(alpha: 0.12),
                      ),
                      child: const Icon(Icons.verified_user_rounded, color: AppColors.primary, size: 36),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    context.tr('lajuVerifyEmptyTitle'),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: textPrimary),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.tr('lajuVerifyEmptyDesc'),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: textSecondary, height: 1.45),
                  ),
                ],
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: LajuVerifyService.instance.fetchInbox,
            child: ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 14),
              itemBuilder: (context, index) {
                final item = items[index];
                final expired = item.isExpired;
                final used = item.status == 'VERIFIED' || item.status == 'APPROVED';
                final rejected = item.status == 'REJECTED';
                final active = item.isActive;

                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: active
                          ? AppColors.primary.withValues(alpha: 0.35)
                          : (isDark ? Colors.white10 : Colors.black12),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Center(
                              child: Text(
                                item.appName.isNotEmpty
                                    ? item.appName.substring(0, 1).toUpperCase()
                                    : 'L',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 16,
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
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
                                        item.appName,
                                        style: TextStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w800,
                                          color: textPrimary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    const Icon(Icons.verified_rounded, size: 15, color: AppColors.primary),
                                  ],
                                ),
                                if (item.appDomain != null && item.appDomain!.isNotEmpty)
                                  Text(
                                    item.appDomain!,
                                    style: TextStyle(fontSize: 11.5, color: textSecondary),
                                  ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                            decoration: BoxDecoration(
                              color: used
                                  ? const Color(0xFF10B981).withValues(alpha: 0.14)
                                  : (expired || rejected)
                                      ? Colors.grey.withValues(alpha: 0.16)
                                      : const Color(0xFFF59E0B).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              used
                                  ? context.tr('lajuVerifyStatusUsed')
                                  : rejected
                                      ? context.tr('lajuVerifyStatusRejected')
                                      : expired
                                          ? context.tr('lajuVerifyStatusExpired')
                                          : _formatCountdown(item.expiresAt),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                fontFamily: active ? 'monospace' : null,
                                color: used
                                    ? const Color(0xFF059669)
                                    : (expired || rejected)
                                        ? textSecondary
                                        : const Color(0xFFD97706),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (item.type == 'LAJU_VERIFY_OTP' && item.code != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                          decoration: BoxDecoration(
                            color: isDark ? AppColors.darkBackground : const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                _formatOtp(item.code!),
                                style: TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 3,
                                  fontFamily: 'monospace',
                                  color: active ? textPrimary : textSecondary,
                                  decoration: (expired || used) ? TextDecoration.lineThrough : null,
                                ),
                              ),
                              if (active)
                                ElevatedButton.icon(
                                  onPressed: () async {
                                    await Clipboard.setData(ClipboardData(text: item.code!));
                                    HapticFeedback.lightImpact();
                                    if (context.mounted) {
                                      LajuToast.success(context, context.tr('lajuVerifyCodeCopied'));
                                    }
                                  },
                                  icon: const Icon(Icons.copy_rounded, size: 15),
                                  label: Text(context.tr('lajuVerifyCopyBtn')),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.primary,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ] else if (item.type == 'EXTERNAL_AUTH_CHALLENGE') ...[
                        if (active)
                          ElevatedButton.icon(
                            onPressed: () => ExternalAuthApprovalSheet.show(context, item: item),
                            icon: const Icon(Icons.fingerprint_rounded, size: 18),
                            label: Text(context.tr('lajuVerifyOpenApprovalBtn')),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Icon(Icons.shield_outlined, size: 14, color: textSecondary),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              context.tr('lajuVerifyAntiPhishingNote'),
                              style: TextStyle(fontSize: 11, color: textSecondary),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () => _confirmBlockApp(item),
                          icon: const Icon(Icons.block_rounded, size: 14, color: AppColors.error),
                          label: Text(
                            context.tr('lajuVerifyBlockAppBtn'),
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.error,
                            ),
                          ),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            minimumSize: Size.zero,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
