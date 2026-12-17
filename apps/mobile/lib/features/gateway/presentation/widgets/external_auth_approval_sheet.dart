import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../core/core.dart';
import '../../domain/laju_verify_service.dart';

class ExternalAuthApprovalSheet extends StatefulWidget {
  final LajuVerifyItem item;

  const ExternalAuthApprovalSheet({super.key, required this.item});

  static bool _isOpen = false;
  static bool get isOpen => _isOpen;

  static Future<void> show(BuildContext context, {required LajuVerifyItem item}) async {
    if (_isOpen) return;
    _isOpen = true;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isDismissible: false,
        enableDrag: false,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => ExternalAuthApprovalSheet(item: item),
      );
    } finally {
      _isOpen = false;
    }
  }

  @override
  State<ExternalAuthApprovalSheet> createState() => _ExternalAuthApprovalSheetState();
}

class _ExternalAuthApprovalSheetState extends State<ExternalAuthApprovalSheet> {
  String? _selectedNumber;
  bool _isSubmitting = false;
  String? _errorMsg;
  int _secondsLeft = 180;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final diff = widget.item.expiresAt.difference(DateTime.now()).inSeconds;
    _secondsLeft = diff > 0 ? diff : 0;
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_secondsLeft <= 1) {
        t.cancel();
        setState(() => _secondsLeft = 0);
        Navigator.of(context).pop();
      } else {
        setState(() => _secondsLeft--);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _respond(String action) async {
    if (_isSubmitting) return;
    if (action == 'APPROVE') {
      if (_selectedNumber == null) {
        setState(() => _errorMsg = context.tr('lajuVerifySelectNumberError'));
        return;
      }

      // Require biometric or local PIN confirmation before approving external login
      final bio = await BiometricService.instance.checkAvailability();
      if (!mounted) return;
      bool verified = true;
      if (bio.isAvailable) {
        verified = await BiometricService.instance.authenticate(
          title: context.tr('lajuVerifyApproveBiometricTitle'),
          subtitle: widget.item.appName,
          description: context.tr('lajuVerifyApproveBiometricDesc'),
          allowDeviceCredential: true,
        );
      } else if (AppLockController.instance.hasSetPin) {
        verified = await SecurityAuthHelper.promptVerifyPin(
          context,
          title: context.tr('lajuVerifyApproveBiometricTitle'),
          subtitle: widget.item.appName,
        );
      }
      if (!verified || !mounted) return;
    }

    setState(() {
      _isSubmitting = true;
      _errorMsg = null;
    });

    final res = await LajuVerifyService.instance.respondToChallenge(
      requestId: widget.item.requestId,
      action: action,
      selectedNumber: _selectedNumber,
    );

    if (!mounted) return;
    if (res.success) {
      HapticFeedback.mediumImpact();
      Navigator.of(context).pop();
      if (action == 'APPROVE') {
        LajuToast.success(context, context.tr('lajuVerifyChallengeApproved'));
      } else {
        LajuToast.info(context, context.tr('lajuVerifyChallengeRejected'));
      }
    } else {
      setState(() {
        _isSubmitting = false;
        _errorMsg = res.error ?? context.tr('lajuVerifyChallengeFailed');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    final bg = isDark ? AppColors.darkSurface : Colors.white;
    final textPrimary = isDark ? Colors.white : const Color(0xFF0F172A);
    final textSecondary = isDark ? AppColors.darkTextSecondary : const Color(0xFF64748B);
    final mins = (_secondsLeft ~/ 60).toString().padLeft(2, '0');
    final secs = (_secondsLeft % 60).toString().padLeft(2, '0');

    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(22, 14, 22, 24),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: isDark ? Colors.white24 : Colors.black12,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.verified_user_rounded, color: AppColors.primary, size: 24),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr('lajuVerifyApprovalTitle'),
                          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${widget.item.appName}${widget.item.appDomain != null ? ' • ${widget.item.appDomain}' : ''}',
                          style: TextStyle(fontSize: 12.5, color: textSecondary, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '$mins:$secs',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFD97706),
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.darkBackground : const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: isDark ? Colors.white10 : Colors.black12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _metaRow(context.tr('lajuVerifyPurposeLabel'), widget.item.purpose, textPrimary, textSecondary),
                    if (widget.item.device != null && widget.item.device!.isNotEmpty)
                      _metaRow(context.tr('lajuVerifyDeviceLabel'), widget.item.device!, textPrimary, textSecondary),
                    if (widget.item.ip != null && widget.item.ip!.isNotEmpty)
                      _metaRow('IP', widget.item.ip!, textPrimary, textSecondary),
                    if (widget.item.location != null && widget.item.location!.isNotEmpty)
                      _metaRow(context.tr('lajuVerifyLocationLabel'), widget.item.location!, textPrimary, textSecondary),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Text(
                context.tr('lajuVerifyPickNumberPrompt'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: textPrimary),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: widget.item.numberOptions.map((numStr) {
                  final selected = _selectedNumber == numStr;
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: InkWell(
                        onTap: _isSubmitting
                            ? null
                            : () {
                                HapticFeedback.selectionClick();
                                setState(() {
                                  _selectedNumber = numStr;
                                  _errorMsg = null;
                                });
                              },
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          decoration: BoxDecoration(
                            color: selected
                                ? AppColors.primary
                                : (isDark ? AppColors.darkBackground : const Color(0xFFF1F5F9)),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: selected ? AppColors.primary : (isDark ? Colors.white12 : Colors.black12),
                              width: selected ? 2 : 1,
                            ),
                          ),
                          child: Text(
                            numStr,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                              fontFamily: 'monospace',
                              color: selected ? Colors.white : textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              if (_errorMsg != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMsg!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.error, fontWeight: FontWeight.w600),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isSubmitting ? null : () => _respond('REJECT'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.error,
                        side: const BorderSide(color: AppColors.error),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Text(
                        context.tr('lajuVerifyRejectBtn'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _isSubmitting ? null : () => _respond('APPROVE'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: _isSubmitting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : Text(
                              context.tr('lajuVerifyApproveBtn'),
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _metaRow(String label, String value, Color textPrimary, Color textSecondary) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: textSecondary)),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}
