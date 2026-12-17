import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../../../core/core.dart';
import '../../../conversations/domain/conversation_service.dart';
import '../../../location/presentation/screens/share_location_screen.dart';
import '../../domain/models/message_model.dart';
import '../../domain/models/scheduled_message_model.dart';

class ScheduleMessageDraft {
  final DateTime scheduledAt;
  final String text;
  final String messageType; // 'TEXT', 'IMAGE', 'VIDEO', 'AUDIO', 'DOCUMENT', 'LOCATION'
  final String? attachmentPath;
  final String? attachmentName;
  final String? attachmentSize;

  const ScheduleMessageDraft({
    required this.scheduledAt,
    required this.text,
    this.messageType = 'TEXT',
    this.attachmentPath,
    this.attachmentName,
    this.attachmentSize,
  });
}

class ScheduleMessageSheet extends StatefulWidget {
  final String recipientName;
  final String initialText;
  final DateTime? initialScheduledAt;
  final bool timeOnlyMode;

  const ScheduleMessageSheet({
    super.key,
    required this.recipientName,
    this.initialText = '',
    this.initialScheduledAt,
    this.timeOnlyMode = false,
  });

  static Future<ScheduleMessageDraft?> show(
    BuildContext context, {
    required String recipientName,
    String initialText = '',
    DateTime? initialScheduledAt,
    bool timeOnlyMode = false,
  }) {
    return showModalBottomSheet<ScheduleMessageDraft>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ScheduleMessageSheet(
        recipientName: recipientName,
        initialText: initialText,
        initialScheduledAt: initialScheduledAt,
        timeOnlyMode: timeOnlyMode,
      ),
    );
  }

  @override
  State<ScheduleMessageSheet> createState() => _ScheduleMessageSheetState();
}

class _ScheduleMessageSheetState extends State<ScheduleMessageSheet> {
  late final TextEditingController _textController;
  late DateTime _selectedDateTime;

  String _messageType = 'TEXT';
  String? _attachmentPath;
  String? _attachmentName;
  String? _attachmentSize;
  String? _locationJsonPayload;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.initialText);
    _selectedDateTime = widget.initialScheduledAt ??
        DateTime.now().add(const Duration(minutes: 15));
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  String _formatFileSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _formatScheduleLabel(DateTime dt) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final targetDay = DateTime(dt.year, dt.month, dt.day);
    final timeStr = DateFormat('HH:mm').format(dt);

    if (targetDay == today) {
      return 'Hari ini, $timeStr';
    } else if (targetDay == tomorrow) {
      return 'Besok, $timeStr';
    }
    return '${DateFormat('dd MMM yyyy').format(dt)}, $timeStr';
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDateTime.isAfter(now) ? _selectedDateTime : now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDateTime = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _selectedDateTime.hour,
          _selectedDateTime.minute,
        );
      });
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_selectedDateTime),
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDateTime = DateTime(
          _selectedDateTime.year,
          _selectedDateTime.month,
          _selectedDateTime.day,
          picked.hour,
          picked.minute,
        );
      });
    }
  }

  void _applyPreset(DateTime target) {
    HapticFeedback.selectionClick();
    setState(() => _selectedDateTime = target);
  }

  Future<void> _pickDocument() async {
    final doc = await DeviceMediaService.openDocument();
    if (doc != null && mounted) {
      final isImg = ConversationService.isImageFile(doc.name) ||
          ConversationService.isImageFile(doc.path);
      final isVid = doc.name.toLowerCase().endsWith('.mp4') ||
          doc.name.toLowerCase().endsWith('.mov') ||
          doc.name.toLowerCase().endsWith('.mkv');
      setState(() {
        _messageType = isImg ? 'IMAGE' : (isVid ? 'VIDEO' : 'DOCUMENT');
        _attachmentPath = doc.path;
        _attachmentName = doc.name;
        _attachmentSize = doc.formattedSize;
        _locationJsonPayload = null;
      });
    }
  }

  Future<void> _pickGalleryPhoto() async {
    final path = await DeviceMediaService.openGallery();
    if (path != null && mounted) {
      final file = File(path);
      final size = file.existsSync() ? _formatFileSize(file.lengthSync()) : '';
      final name = path.split('/').last;
      setState(() {
        _messageType = 'IMAGE';
        _attachmentPath = path;
        _attachmentName = name;
        _attachmentSize = size;
        _locationJsonPayload = null;
      });
    }
  }

  Future<void> _pickVideo() async {
    final res = await DeviceMediaService.openVideoGallery();
    if (res != null && mounted) {
      final path = res['path'] as String?;
      if (path != null && File(path).existsSync()) {
        final file = File(path);
        final size = _formatFileSize(file.lengthSync());
        final name = path.split('/').last;
        setState(() {
          _messageType = 'VIDEO';
          _attachmentPath = path;
          _attachmentName = name;
          _attachmentSize = size;
          _locationJsonPayload = null;
        });
      }
    }
  }

  Future<void> _pickCamera() async {
    final path = await DeviceMediaService.openCamera();
    if (path != null && File(path).existsSync() && mounted) {
      final file = File(path);
      final size = _formatFileSize(file.lengthSync());
      final name = path.split('/').last;
      setState(() {
        _messageType = 'IMAGE';
        _attachmentPath = path;
        _attachmentName = name;
        _attachmentSize = size;
        _locationJsonPayload = null;
      });
    }
  }

  Future<void> _pickAudio() async {
    final aud = await DeviceMediaService.openAudio();
    if (aud != null && mounted) {
      setState(() {
        _messageType = 'AUDIO';
        _attachmentPath = aud.path;
        _attachmentName = aud.name;
        _attachmentSize = aud.formattedSize;
        _locationJsonPayload = null;
      });
    }
  }

  Future<void> _pickLocation() async {
    final granted = await AppPermissionService.requestPermission(
      context,
      type: AppPermissionType.location,
    );
    if (!granted || !mounted) return;
    final loc = await Navigator.push<LocationData>(
      context,
      MaterialPageRoute(builder: (_) => const ShareLocationScreen()),
    );
    if (loc != null && mounted) {
      setState(() {
        _messageType = 'LOCATION';
        _attachmentPath = null;
        _attachmentName = loc.name;
        _attachmentSize = loc.address;
        _locationJsonPayload = jsonEncode({
          'type': 'location',
          'lat': loc.latitude,
          'lng': loc.longitude,
          'name': loc.name,
          'address': loc.address,
        });
      });
    }
  }

  void _clearAttachment() {
    setState(() {
      _messageType = 'TEXT';
      _attachmentPath = null;
      _attachmentName = null;
      _attachmentSize = null;
      _locationJsonPayload = null;
    });
  }

  void _confirm() {
    final now = DateTime.now();
    if (_selectedDateTime.isBefore(now.add(const Duration(seconds: 30)))) {
      LajuToast.warning(context, 'Pilih waktu minimal 1 menit dari sekarang');
      return;
    }

    if (widget.timeOnlyMode) {
      Navigator.pop(
        context,
        ScheduleMessageDraft(
          scheduledAt: _selectedDateTime,
          text: _textController.text.trim(),
        ),
      );
      return;
    }

    final text = _textController.text.trim();
    final hasFile = _attachmentPath != null || _locationJsonPayload != null;
    if (text.isEmpty && !hasFile) {
      LajuToast.warning(context, 'Ketik pesan atau lampirkan file terlebih dahulu');
      return;
    }

    HapticFeedback.mediumImpact();
    Navigator.pop(
      context,
      ScheduleMessageDraft(
        scheduledAt: _selectedDateTime,
        text: _locationJsonPayload ?? text,
        messageType: _messageType,
        attachmentPath: _attachmentPath,
        attachmentName: _attachmentName,
        attachmentSize: _attachmentSize,
      ),
    );
  }

  IconData _attachmentIcon() {
    switch (_messageType) {
      case 'IMAGE':
        return Icons.image_rounded;
      case 'VIDEO':
        return Icons.videocam_rounded;
      case 'AUDIO':
        return Icons.headphones_rounded;
      case 'LOCATION':
        return Icons.location_on_rounded;
      case 'DOCUMENT':
      default:
        return Icons.insert_drive_file_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    final bg = isDark ? const Color(0xFF0F172A) : Colors.white;
    final cardBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9);
    final textColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final borderColor = isDark ? Colors.white12 : const Color(0xFFE2E8F0);

    final now = DateTime.now();
    final tomorrow8 = DateTime(now.year, now.month, now.day + 1, 8, 0);
    final tomorrow9 = DateTime(now.year, now.month, now.day + 1, 9, 0);

    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: borderColor)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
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
                      color: AppColors.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.schedule_send_rounded, color: AppColors.primary, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.timeOnlyMode ? 'Ubah Waktu Jadwal' : 'Jadwalkan Pesan',
                          style: TextStyle(
                            color: textColor,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Ke ${widget.recipientName} • E2EE otomatis terkirim',
                          style: TextStyle(color: subColor, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: subColor),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Quick Presets
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildPresetChip(
                      label: '+15 Menit',
                      onTap: () => _applyPreset(DateTime.now().add(const Duration(minutes: 15))),
                      cardBg: cardBg,
                      textColor: textColor,
                      borderColor: borderColor,
                    ),
                    const SizedBox(width: 8),
                    _buildPresetChip(
                      label: '+1 Jam',
                      onTap: () => _applyPreset(DateTime.now().add(const Duration(hours: 1))),
                      cardBg: cardBg,
                      textColor: textColor,
                      borderColor: borderColor,
                    ),
                    const SizedBox(width: 8),
                    _buildPresetChip(
                      label: 'Besok 08:00',
                      onTap: () => _applyPreset(tomorrow8),
                      cardBg: cardBg,
                      textColor: textColor,
                      borderColor: borderColor,
                    ),
                    const SizedBox(width: 8),
                    _buildPresetChip(
                      label: 'Besok 09:00',
                      onTap: () => _applyPreset(tomorrow9),
                      cardBg: cardBg,
                      textColor: textColor,
                      borderColor: borderColor,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Date & Time Picker Buttons
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: _pickDate,
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: borderColor),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.calendar_today_rounded, size: 18, color: AppColors.primary),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Tanggal', style: TextStyle(fontSize: 11, color: subColor)),
                                  Text(
                                    DateFormat('dd MMM yyyy').format(_selectedDateTime),
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: textColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: InkWell(
                      onTap: _pickTime,
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: borderColor),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.access_time_rounded, size: 18, color: AppColors.primary),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Jam', style: TextStyle(fontSize: 11, color: subColor)),
                                  Text(
                                    DateFormat('HH:mm').format(_selectedDateTime),
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: textColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              if (!widget.timeOnlyMode) ...[
                const SizedBox(height: 14),

                // Selected File / Attachment Preview
                if (_attachmentPath != null || _locationJsonPayload != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      children: [
                        if (_messageType == 'IMAGE' && _attachmentPath != null && File(_attachmentPath!).existsSync())
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.file(
                              File(_attachmentPath!),
                              width: 44,
                              height: 44,
                              fit: BoxFit.cover,
                            ),
                          )
                        else
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(_attachmentIcon(), color: AppColors.primary, size: 22),
                          ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _attachmentName ?? _messageType,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: textColor,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                ),
                              ),
                              if (_attachmentSize != null && _attachmentSize!.isNotEmpty)
                                Text(
                                  '$_messageType • $_attachmentSize',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: subColor, fontSize: 11.5),
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(Icons.close_rounded, color: subColor, size: 20),
                          onPressed: _clearAttachment,
                          tooltip: 'Hapus lampiran',
                        ),
                      ],
                    ),
                  ),

                // Message / Caption Input
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: borderColor),
                  ),
                  child: TextField(
                    controller: _textController,
                    maxLines: 4,
                    minLines: 2,
                    textCapitalization: TextCapitalization.sentences,
                    style: TextStyle(color: textColor, fontSize: 14.5),
                    decoration: InputDecoration(
                      hintText: _attachmentPath != null
                          ? 'Tambahkan keterangan file (opsional)...'
                          : 'Tulis pesan yang akan dijadwalkan...',
                      hintStyle: TextStyle(color: subColor, fontSize: 13.5),
                      border: InputBorder.none,
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Attach Any File Row
                Text(
                  'Lampirkan File (Opsional)',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: subColor,
                  ),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildAttachChip(
                        icon: Icons.insert_drive_file_rounded,
                        label: 'Dokumen',
                        color: const Color(0xFF6366F1),
                        onTap: _pickDocument,
                        isDark: isDark,
                      ),
                      const SizedBox(width: 8),
                      _buildAttachChip(
                        icon: Icons.photo_library_rounded,
                        label: 'Foto',
                        color: const Color(0xFF8B5CF6),
                        onTap: _pickGalleryPhoto,
                        isDark: isDark,
                      ),
                      const SizedBox(width: 8),
                      _buildAttachChip(
                        icon: Icons.videocam_rounded,
                        label: 'Video',
                        color: const Color(0xFFEC4899),
                        onTap: _pickVideo,
                        isDark: isDark,
                      ),
                      const SizedBox(width: 8),
                      _buildAttachChip(
                        icon: Icons.camera_alt_rounded,
                        label: 'Kamera',
                        color: const Color(0xFF14B8A6),
                        onTap: _pickCamera,
                        isDark: isDark,
                      ),
                      const SizedBox(width: 8),
                      _buildAttachChip(
                        icon: Icons.headphones_rounded,
                        label: 'Audio',
                        color: const Color(0xFFF59E0B),
                        onTap: _pickAudio,
                        isDark: isDark,
                      ),
                      const SizedBox(width: 8),
                      _buildAttachChip(
                        icon: Icons.location_on_rounded,
                        label: 'Lokasi',
                        color: AppColors.primary,
                        onTap: _pickLocation,
                        isDark: isDark,
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 18),

              // Submit CTA Button
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    elevation: 0,
                  ),
                  onPressed: _confirm,
                  icon: const Icon(Icons.schedule_send_rounded, size: 20),
                  label: Text(
                    widget.timeOnlyMode
                        ? 'Simpan Jadwal (${_formatScheduleLabel(_selectedDateTime)})'
                        : 'Jadwalkan • ${_formatScheduleLabel(_selectedDateTime)}',
                    style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPresetChip({
    required String label,
    required VoidCallback onTap,
    required Color cardBg,
    required Color textColor,
    required Color borderColor,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: borderColor),
        ),
        child: Text(
          label,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: textColor),
        ),
      ),
    );
  }

  Widget _buildAttachChip({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: isDark ? 0.18 : 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 16),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ScheduledMessagesListSheet extends StatefulWidget {
  final String conversationId;
  final String recipientName;
  final List<ScheduledMessageModel> initialItems;
  final VoidCallback onChanged;
  final VoidCallback onCreateNew;

  const ScheduledMessagesListSheet({
    super.key,
    required this.conversationId,
    required this.recipientName,
    required this.initialItems,
    required this.onChanged,
    required this.onCreateNew,
  });

  static Future<void> show(
    BuildContext context, {
    required String conversationId,
    required String recipientName,
    required List<ScheduledMessageModel> initialItems,
    required VoidCallback onChanged,
    required VoidCallback onCreateNew,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ScheduledMessagesListSheet(
        conversationId: conversationId,
        recipientName: recipientName,
        initialItems: initialItems,
        onChanged: onChanged,
        onCreateNew: onCreateNew,
      ),
    );
  }

  @override
  State<ScheduledMessagesListSheet> createState() => _ScheduledMessagesListSheetState();
}

class _ScheduledMessagesListSheetState extends State<ScheduledMessagesListSheet> {
  late List<ScheduledMessageModel> _items;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _items = List<ScheduledMessageModel>.from(widget.initialItems);
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _isLoading = true);
    final fresh = await ConversationService.instance.fetchScheduledMessages(widget.conversationId);
    if (mounted) {
      setState(() {
        _items = fresh;
        _isLoading = false;
      });
    }
  }

  String _formatScheduleTime(DateTime dt) {
    final now = DateTime.now();
    final diff = dt.difference(now);
    final dateLabel = DateFormat('dd MMM, HH:mm').format(dt);
    if (diff.isNegative) return '$dateLabel • Mengirim...';
    if (diff.inMinutes < 60) return '$dateLabel • ${diff.inMinutes} mnt lagi';
    if (diff.inHours < 24) return '$dateLabel • ${diff.inHours} jam lagi';
    return '$dateLabel • ${diff.inDays} hari lagi';
  }

  IconData _iconForMessage(MessageModel msg) {
    switch (msg.contentType) {
      case MessageContentType.attachment:
        final name = (msg.attachmentName ?? '').toLowerCase();
        if (ConversationService.isImageFile(name)) return Icons.image_rounded;
        if (name.endsWith('.mp4') || name.endsWith('.mov')) return Icons.videocam_rounded;
        return Icons.insert_drive_file_rounded;
      case MessageContentType.voiceNote:
        return Icons.headphones_rounded;
      case MessageContentType.location:
        return Icons.location_on_rounded;
      case MessageContentType.contact:
        return Icons.person_rounded;
      case MessageContentType.sticker:
        return Icons.emoji_emotions_rounded;
      default:
        return Icons.chat_bubble_outline_rounded;
    }
  }

  Future<void> _reschedule(ScheduledMessageModel item) async {
    final res = await ScheduleMessageSheet.show(
      context,
      recipientName: widget.recipientName,
      initialScheduledAt: item.scheduledAt,
      timeOnlyMode: true,
    );
    if (res == null || !mounted) return;
    final ok = await ConversationService.instance.updateScheduledMessage(
      scheduledId: item.id,
      conversationId: widget.conversationId,
      scheduledAt: res.scheduledAt,
    );
    if (mounted) {
      if (ok) {
        LajuToast.success(context, 'Waktu jadwal diperbarui');
        widget.onChanged();
        _refresh();
      } else {
        LajuToast.error(context, 'Gagal memperbarui jadwal');
      }
    }
  }

  Future<void> _sendNow(ScheduledMessageModel item) async {
    final ok = await ConversationService.instance.sendScheduledMessageNow(item.id);
    if (mounted) {
      if (ok) {
        LajuToast.success(context, 'Pesan terjadwal dikirim sekarang');
        widget.onChanged();
        _refresh();
      } else {
        LajuToast.error(context, 'Gagal mengirim pesan sekarang');
      }
    }
  }

  Future<void> _cancel(ScheduledMessageModel item) async {
    final ok = await ConversationService.instance.cancelScheduledMessage(item.id);
    if (mounted) {
      if (ok) {
        LajuToast.info(context, 'Pesan terjadwal dibatalkan');
        widget.onChanged();
        _refresh();
      } else {
        LajuToast.error(context, 'Gagal membatalkan jadwal');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    final bg = isDark ? const Color(0xFF0F172A) : Colors.white;
    final cardBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFF8FAFC);
    final textColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final subColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final borderColor = isDark ? Colors.white12 : const Color(0xFFE2E8F0);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.78,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: isDark ? Colors.white24 : Colors.black12,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
              child: Row(
                children: [
                  const Icon(Icons.schedule_rounded, color: AppColors.primary, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Pesan Terjadwal (${_items.length})',
                          style: TextStyle(
                            color: textColor,
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          widget.recipientName,
                          style: TextStyle(color: subColor, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onCreateNew();
                    },
                    icon: const Icon(Icons.add_rounded, size: 18, color: AppColors.primary),
                    label: const Text(
                      'Baru',
                      style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            Divider(color: borderColor, height: 1),
            if (_isLoading && _items.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: CircularProgressIndicator(color: AppColors.primary),
              )
            else if (_items.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.schedule_send_outlined, size: 44, color: subColor),
                    const SizedBox(height: 10),
                    Text(
                      'Belum ada pesan terjadwal',
                      style: TextStyle(color: textColor, fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tahan tombol Kirim atau pilih menu (+) -> Jadwalkan untuk mengirim teks atau file secara otomatis.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: subColor, fontSize: 12.5, height: 1.4),
                    ),
                  ],
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(14),
                  itemCount: _items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, idx) {
                    final item = _items[idx];
                    final msg = item.previewMessage;
                    final title = (msg.attachmentName != null && msg.attachmentName!.isNotEmpty)
                        ? msg.attachmentName!
                        : msg.displaySnippet;
                    final subtitle = (msg.attachmentName != null && msg.content.isNotEmpty)
                        ? msg.content
                        : null;

                    return Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: borderColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: AppColors.primary.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.access_time_filled_rounded,
                                        size: 13, color: AppColors.primary),
                                    const SizedBox(width: 4),
                                    Text(
                                      _formatScheduleTime(item.scheduledAt),
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.primary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Spacer(),
                              Icon(_iconForMessage(msg), size: 17, color: subColor),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            title.isNotEmpty ? title : 'Pesan terjadwal terenkripsi',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: textColor,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (subtitle != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: subColor, fontSize: 12.5),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton.icon(
                                onPressed: () => _reschedule(item),
                                icon: Icon(Icons.edit_calendar_rounded, size: 15, color: subColor),
                                label: Text('Ubah', style: TextStyle(fontSize: 12, color: subColor)),
                                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                              ),
                              TextButton.icon(
                                onPressed: () => _sendNow(item),
                                icon: const Icon(Icons.send_rounded, size: 15, color: AppColors.primary),
                                label: const Text(
                                  'Kirim Sekarang',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.primary,
                                  ),
                                ),
                                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                              ),
                              TextButton.icon(
                                onPressed: () => _cancel(item),
                                icon: const Icon(Icons.delete_outline_rounded, size: 15, color: Colors.redAccent),
                                label: const Text(
                                  'Batal',
                                  style: TextStyle(fontSize: 12, color: Colors.redAccent),
                                ),
                                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
