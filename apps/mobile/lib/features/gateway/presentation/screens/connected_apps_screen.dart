import 'package:flutter/material.dart';
import '../../../../core/core.dart';
import '../../domain/laju_verify_service.dart';
import 'laju_verify_screen.dart';

class ConnectedAppsScreen extends StatefulWidget {
  const ConnectedAppsScreen({super.key});

  @override
  State<ConnectedAppsScreen> createState() => _ConnectedAppsScreenState();
}

class _ConnectedAppsScreenState extends State<ConnectedAppsScreen> {
  List<ConnectedExternalApp> _apps = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadApps();
  }

  Future<void> _loadApps() async {
    setState(() => _isLoading = true);
    final list = await LajuVerifyService.instance.fetchConnectedApps();
    if (mounted) {
      setState(() {
        _apps = list;
        _isLoading = false;
      });
    }
  }

  Future<void> _scanConnectQr() async {
    final scanned = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => LajuQrScannerScreen(
          title: context.tr('lajuVerifyScanConnectTitle'),
          promptText: context.tr('lajuVerifyScanConnectPrompt'),
        ),
      ),
    );
    if (scanned == null || !mounted) return;

    String token = scanned.trim();
    if (token.startsWith('laju://connect/')) {
      token = token.replaceFirst('laju://connect/', '').split('?').first.trim();
    }
    if (!token.startsWith('laju_con_')) {
      LajuToast.error(context, context.tr('lajuVerifyInvalidConnectQr'));
      return;
    }

    final preview = await LajuVerifyService.instance.previewConnectSession(token);
    if (!mounted) return;
    if (preview == null) {
      LajuToast.error(context, context.tr('lajuVerifyInvalidConnectQr'));
      return;
    }

    final appName = preview['appName']?.toString() ?? 'External App';
    final appDomain = preview['appDomain']?.toString();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('lajuVerifyConnectConfirmTitle')),
        content: Text(
          '$appName${appDomain != null ? ' ($appDomain)' : ''}\n\n${ctx.tr('lajuVerifyConnectConfirmDesc')}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(ctx.tr('cancel')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
            ),
            child: Text(ctx.tr('lajuVerifyConnectBtn')),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    final ok = await LajuVerifyService.instance.confirmConnectSession(token);
    if (!mounted) return;
    if (ok) {
      LajuToast.success(context, context.tr('lajuVerifyConnectedSuccess'));
      _loadApps();
    } else {
      LajuToast.error(context, context.tr('lajuVerifyActionFailed'));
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
        title: Text(
          context.tr('lajuVerifyConnectedApps'),
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: textPrimary),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _loadApps,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Quick actions: Open LAJU Verify Inbox & Scan Connect QR
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const LajuVerifyScreen()),
                      );
                    },
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: AppColors.primary.withValues(alpha: 0.3)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.verified_rounded, color: AppColors.primary, size: 24),
                          const SizedBox(height: 8),
                          Text(
                            'LAJU Verify',
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            context.tr('lajuVerifyOpenInboxSub'),
                            style: TextStyle(fontSize: 11.5, color: textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: InkWell(
                    onTap: _scanConnectQr,
                    borderRadius: BorderRadius.circular(18),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: isDark ? Colors.white12 : Colors.black12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.qr_code_scanner_rounded, color: Color(0xFF0EA5E9), size: 24),
                          const SizedBox(height: 8),
                          Text(
                            context.tr('lajuVerifyScanConnectBtn'),
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            context.tr('lajuVerifyScanConnectSub'),
                            style: TextStyle(fontSize: 11.5, color: textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              context.tr('lajuVerifyAppsListHeader'),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
                color: textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            if (_isLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_apps.isEmpty)
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: isDark ? Colors.white10 : Colors.black12),
                ),
                child: Text(
                  context.tr('lajuVerifyNoAppsDesc'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: textSecondary, height: 1.45),
                ),
              )
            else
              ..._apps.map((app) {
                final statusUpper = app.linkStatus.toUpperCase();
                final isBlocked = statusUpper == 'BLOCKED';
                final isRevoked = statusUpper == 'REVOKED';
                final statusColor = isBlocked
                    ? AppColors.error
                    : (isRevoked ? Colors.grey : const Color(0xFF10B981));
                final statusLabel = isBlocked
                    ? context.tr('lajuVerifyAppStatusBlocked')
                    : (isRevoked ? 'Dicabut (Revoked)' : context.tr('lajuVerifyAppStatusActive'));
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: isDark ? Colors.white10 : Colors.black12),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: (isBlocked || isRevoked ? statusColor : AppColors.primary).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          isBlocked
                              ? Icons.block_rounded
                              : (isRevoked ? Icons.link_off_rounded : Icons.verified_user_rounded),
                          color: isBlocked || isRevoked ? statusColor : AppColors.primary,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              app.name,
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: textPrimary),
                            ),
                            if (app.domain != null && app.domain!.isNotEmpty)
                              Text(app.domain!, style: TextStyle(fontSize: 11.5, color: textSecondary)),
                            Text(
                              statusLabel,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: statusColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!isRevoked) ...[
                        TextButton(
                          onPressed: () async {
                            final ok = isBlocked
                                ? await LajuVerifyService.instance.unblockApp(app.appId)
                                : await LajuVerifyService.instance.blockApp(app.appId);
                            if (!context.mounted) return;
                            if (ok) {
                              LajuToast.success(
                                context,
                                isBlocked
                                    ? context.tr('lajuVerifyAppUnblockedToast')
                                    : context.tr('lajuVerifyAppBlockedToast'),
                              );
                              _loadApps();
                            }
                          },
                          child: Text(
                            isBlocked
                                ? context.tr('unblock')
                                : context.tr('lajuVerifyBlockShort'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: isBlocked ? AppColors.primary : AppColors.error,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Putuskan Koneksi',
                          icon: const Icon(Icons.link_off_rounded, size: 18, color: AppColors.error),
                          onPressed: () async {
                            final confirmed = await showDialog<bool>(
                              context: context,
                              builder: (dCtx) => AlertDialog(
                                title: const Text('Putuskan Aplikasi?'),
                                content: Text('Cabut akses "${app.name}" secara permanen dari akun LAJU Anda?'),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(dCtx, false),
                                    child: Text(context.tr('cancel')),
                                  ),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.error, foregroundColor: Colors.white),
                                    onPressed: () => Navigator.pop(dCtx, true),
                                    child: const Text('Putuskan'),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed == true) {
                              final ok = await LajuVerifyService.instance.revokeApp(app.appId);
                              if (!context.mounted) return;
                              if (ok) {
                                LajuToast.success(context, 'Koneksi ${app.name} berhasil diputuskan');
                                _loadApps();
                              } else {
                                LajuToast.error(context, 'Gagal memutuskan koneksi aplikasi');
                              }
                            }
                          },
                        ),
                      ],
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
