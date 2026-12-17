import 'package:flutter/material.dart';
import '../../../../core/core.dart';
import '../../domain/account_controller.dart';
import '../../domain/privacy_controller.dart';
import 'biometric_settings_screen.dart';
import 'blocked_contacts_screen.dart';

class PrivacyScreen extends StatefulWidget {
  const PrivacyScreen({super.key});

  @override
  State<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends State<PrivacyScreen> {
  Future<List<String>?> _pickExcludedContacts(List<String> currentIds) async {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    final contacts = AccountController.instance.savedContacts;
    final selected = Set<String>.from(currentIds);

    return showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? AppColors.darkSurface : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.6,
            child: Column(
              children: [
                const SizedBox(height: 12),
                Text(
                  'Pilih Kontak yang Dikecualikan',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: isDark ? Colors.white : const Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: contacts.isEmpty
                      ? const Center(child: Text('Belum ada kontak tersimpan'))
                      : ListView.builder(
                          itemCount: contacts.length,
                          itemBuilder: (_, i) {
                            final c = contacts[i];
                            final checked = selected.contains(c.id);
                            return CheckboxListTile(
                              value: checked,
                              activeColor: AppColors.primary,
                              title: Text(c.displayName ?? c.username),
                              subtitle: Text('@${c.username}'),
                              onChanged: (v) {
                                setSheetState(() {
                                  if (v == true) {
                                    selected.add(c.id);
                                  } else {
                                    selected.remove(c.id);
                                  }
                                });
                              },
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: () => Navigator.pop(ctx, selected.toList()),
                      child: Text(
                        'Simpan (${selected.length} dikecualikan)',
                        style: const TextStyle(fontWeight: FontWeight.w700),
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

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);

    return Scaffold(
      backgroundColor: isDark ? AppColors.darkBackground : const Color(0xFFF1F5F9),
      appBar: LajuGlassAppBar(
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: isDark ? Colors.white : const Color(0xFF111827)),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          context.tr('privacyTitle'),
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: isDark ? Colors.white : const Color(0xFF111827),
          ),
        ),
      ),
      body: LajuGlassBackground(
        showOrbs: true,
        child: ListenableBuilder(
          listenable: PrivacyController.instance,
          builder: (context, _) {
            final privacy = PrivacyController.instance;

            return ListView(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 40),
              children: [
                // Section 1: Visibility Settings
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                  child: Text(
                    context.tr('privacyTitle').toUpperCase(),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: isDark ? AppColors.darkTextSecondary : const Color(0xFF6B7280),
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
                LajuGlassCard(
                  padding: EdgeInsets.zero,
                  borderRadius: 20,
                  blurSigma: 16,
                  child: Column(
                    children: [
                      _buildPrivacyRow(
                        context,
                        context.tr('lastSeenOnline'),
                        privacy.lastSeen == 'My contacts except...' && privacy.lastSeenExcludedIds.isNotEmpty
                            ? 'Kecuali ${privacy.lastSeenExcludedIds.length} kontak'
                            : privacy.lastSeen,
                        isFirst: true,
                        onTap: () {
                          _showSelectionDialog(
                            context.tr('lastSeenOnline'),
                            ['Everyone', 'My contacts', 'My contacts except...', 'Nobody'],
                            privacy.lastSeen,
                            (val) async {
                              if (val == 'My contacts except...') {
                                final excluded = await _pickExcludedContacts(privacy.lastSeenExcludedIds);
                                if (excluded != null) {
                                  await privacy.setLastSeen(val, excludedIds: excluded);
                                }
                              } else {
                                await privacy.setLastSeen(val);
                              }
                            },
                          );
                        },
                      ),
                      _buildDivider(isDark),
                      _buildPrivacyRow(
                        context,
                        context.tr('profilePhoto'),
                        privacy.profilePhoto == 'My contacts except...' && privacy.profilePhotoExcludedIds.isNotEmpty
                            ? 'Kecuali ${privacy.profilePhotoExcludedIds.length} kontak'
                            : privacy.profilePhoto,
                        onTap: () {
                          _showSelectionDialog(
                            context.tr('profilePhoto'),
                            ['Everyone', 'My contacts', 'My contacts except...', 'Nobody'],
                            privacy.profilePhoto,
                            (val) async {
                              if (val == 'My contacts except...') {
                                final excluded = await _pickExcludedContacts(privacy.profilePhotoExcludedIds);
                                if (excluded != null) {
                                  await privacy.setProfilePhoto(val, excludedIds: excluded);
                                }
                              } else {
                                await privacy.setProfilePhoto(val);
                              }
                            },
                          );
                        },
                      ),
                      _buildDivider(isDark),
                      _buildPrivacyRow(
                        context,
                        'Info (About)',
                        privacy.about,
                        onTap: () {
                          _showSelectionDialog(
                            'Siapa yang dapat melihat Info saya',
                            ['Everyone', 'My contacts', 'Nobody'],
                            privacy.about,
                            (val) => privacy.setAbout(val),
                          );
                        },
                      ),
                      _buildDivider(isDark),
                      _buildPrivacyRow(
                        context,
                        'Grup (Groups)',
                        privacy.groups,
                        onTap: () {
                          _showSelectionDialog(
                            'Siapa yang dapat menambahkan saya ke grup',
                            ['Everyone', 'My contacts', 'Nobody'],
                            privacy.groups,
                            (val) => privacy.setGroups(val),
                          );
                        },
                      ),
                      _buildDivider(isDark),
                      _buildPrivacyRow(
                        context,
                        context.tr('disappearingTimer'),
                        privacy.disappearingTimer,
                        isLast: true,
                        onTap: () {
                          _showSelectionDialog(
                            context.tr('disappearingTimer'),
                            ['Off', '24 hours', '7 days', '90 days'],
                            privacy.disappearingTimer,
                            (val) => privacy.setDisappearingTimer(val),
                          );
                        },
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 14),

                // Section 2: Messaging / Receipts
                LajuGlassCard(
                  padding: EdgeInsets.zero,
                  borderRadius: 20,
                  blurSigma: 16,
                  child: Material(
                    color: Colors.transparent,
                    child: SwitchListTile(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      activeThumbColor: AppColors.primary,
                      activeTrackColor: AppColors.primary.withValues(alpha: 0.4),
                      title: Text(
                        context.tr('readReceipts'),
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : const Color(0xFF111827),
                        ),
                      ),
                      subtitle: Text(
                        context.tr('readReceiptsSub'),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: isDark ? AppColors.darkTextSecondary : const Color(0xFF6B7280),
                        ),
                      ),
                      value: privacy.readReceipts,
                      onChanged: (val) {
                        privacy.setReadReceipts(val);
                        LajuToast.info(
                          context,
                          val ? 'Laporan dibaca diaktifkan' : 'Laporan dibaca dinonaktifkan',
                        );
                      },
                    ),
                  ),
                ),

            const SizedBox(height: 14),

            // Section 3: Security & Restrictions
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Text(
                'SECURITY & LOCKS',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: isDark ? AppColors.darkTextSecondary : const Color(0xFF6B7280),
                  letterSpacing: 0.8,
                ),
              ),
            ),
            LajuGlassCard(
              padding: EdgeInsets.zero,
              borderRadius: 20,
              blurSigma: 16,
              child: Column(
                children: [
                  // App Lock (Biometric & PIN Settings)
                  ListenableBuilder(
                    listenable: AppLockController.instance,
                    builder: (context, _) {
                      final ctrl = AppLockController.instance;
                      String statusText;
                      if (!ctrl.isAppLockEnabled) {
                        statusText = 'Nonaktif (Disabled)';
                      } else if (ctrl.isBiometricEnabled) {
                        statusText = 'Aktif • Sidik Jari & PIN';
                      } else {
                        statusText = 'Aktif • PIN Default';
                      }

                      return Material(
                        color: Colors.transparent,
                        child: ListTile(
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                          ),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                          leading: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.fingerprint_rounded, color: AppColors.primary, size: 22),
                          ),
                          title: Text(
                            context.tr('appLock'),
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white : const Color(0xFF111827),
                            ),
                          ),
                          subtitle: Text(
                            statusText,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: isDark ? AppColors.primaryLight : AppColors.primaryDark,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          trailing: Icon(
                            Icons.arrow_forward_ios_rounded,
                            size: 14,
                            color: isDark ? AppColors.darkTextSecondary : const Color(0xFF9CA3AF),
                          ),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const BiometricSettingsScreen()),
                            );
                          },
                        ),
                      );
                    },
                  ),
                  _buildDivider(isDark),

                  // Blocked Contacts
                  ListenableBuilder(
                    listenable: AccountController.instance,
                    builder: (context, _) {
                      final blockedCount = AccountController.instance.blockedContacts.length;

                      return Material(
                        color: Colors.transparent,
                        child: ListTile(
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)),
                          ),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                          leading: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: isDark ? Colors.white.withValues(alpha: 0.06) : Colors.black.withValues(alpha: 0.04),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.block_rounded, color: AppColors.danger, size: 22),
                          ),
                          title: Text(
                            context.tr('blockedContacts'),
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white : const Color(0xFF111827),
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '$blockedCount',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: isDark ? AppColors.darkTextSecondary : const Color(0xFF6B7280),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(
                                Icons.arrow_forward_ios_rounded,
                                size: 14,
                                color: isDark ? AppColors.darkTextSecondary : const Color(0xFF9CA3AF),
                              ),
                            ],
                          ),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (context) => const BlockedContactsScreen()),
                            );
                          },
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildDivider(bool isDark) {
    return Divider(
      height: 1,
      thickness: 0.5,
      indent: 56,
      endIndent: 16,
      color: isDark ? Colors.white.withValues(alpha: 0.07) : const Color(0xFFE2E8F0),
    );
  }

  Widget _buildPrivacyRow(
    BuildContext context,
    String title,
    String currentVal, {
    required VoidCallback onTap,
    bool isFirst = false,
    bool isLast = false,
  }) {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    return Material(
      color: Colors.transparent,
      child: ListTile(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: isFirst ? const Radius.circular(20) : Radius.zero,
            bottom: isLast ? const Radius.circular(20) : Radius.zero,
          ),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        title: Text(
          title,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.white : const Color(0xFF111827),
          ),
        ),
        subtitle: Text(
          currentVal,
          style: TextStyle(
            fontSize: 13,
            color: isDark ? AppColors.primaryLight : AppColors.primaryDark,
            fontWeight: FontWeight.w500,
          ),
        ),
        trailing: Icon(
          Icons.arrow_forward_ios_rounded,
          size: 14,
          color: isDark ? AppColors.darkTextSecondary : const Color(0xFF9CA3AF),
        ),
        onTap: onTap,
      ),
    );
  }

  void _showSelectionDialog(String title, List<String> options, String selected, ValueChanged<String> onSelect) {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: isDark ? AppColors.darkSurfaceElevated : Colors.white,
        title: Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 17,
            color: isDark ? Colors.white : const Color(0xFF111827),
          ),
        ),
        children: options.map((opt) {
          return RadioListTile<String>(
            title: Text(
              opt,
              style: TextStyle(
                fontSize: 15,
                color: isDark ? Colors.white : const Color(0xFF111827),
              ),
            ),
            value: opt,
            groupValue: selected,
            activeColor: AppColors.primary,
            onChanged: (val) {
              if (val != null) {
                onSelect(val);
                Navigator.pop(ctx);
                LajuToast.success(context, '$title set to $val');
              }
            },
          );
        }).toList(),
      ),
    );
  }
}
