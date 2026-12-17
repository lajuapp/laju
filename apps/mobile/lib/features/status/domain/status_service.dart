import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/core.dart';
import '../../settings/domain/data_storage_controller.dart';
import '../presentation/screens/status_view_screen.dart';
import '../presentation/screens/status_screen.dart';

class StatusService {
  StatusService._();
  static final StatusService instance = StatusService._();

  static const String _prefPrivacyMode = 'laju_status_privacy_mode';
  static const String _prefExcludedIds = 'laju_status_privacy_excluded';
  static const String _prefAllowedIds = 'laju_status_privacy_allowed';

  String privacyMode = 'contacts'; // 'contacts', 'contacts_except', 'only_share'
  List<String> excludedUserIds = [];
  List<String> allowedUserIds = [];
  Set<String> mutedUserIds = {};
  bool _privacyLoaded = false;

  Future<void> loadPrivacySettings() async {
    if (_privacyLoaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      privacyMode = prefs.getString(_prefPrivacyMode) ?? 'contacts';
      excludedUserIds = prefs.getStringList(_prefExcludedIds) ?? [];
      allowedUserIds = prefs.getStringList(_prefAllowedIds) ?? [];
      _privacyLoaded = true;
    } catch (_) {}
  }

  Future<void> savePrivacySettings({
    required String mode,
    List<String>? excludedIds,
    List<String>? allowedIds,
  }) async {
    privacyMode = mode;
    if (excludedIds != null) excludedUserIds = List<String>.from(excludedIds);
    if (allowedIds != null) allowedUserIds = List<String>.from(allowedIds);
    _privacyLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefPrivacyMode, privacyMode);
      await prefs.setStringList(_prefExcludedIds, excludedUserIds);
      await prefs.setStringList(_prefAllowedIds, allowedUserIds);
    } catch (_) {}
  }

  /// In-memory cache for TanStack Query-style stale-while-revalidate hydration
  List<StatusStoryItem> cachedMyStatuses = [];
  List<StatusContactGroup> cachedContactGroups = [];
  List<StatusStoryItem> cachedOfficialStatuses = [];

  /// Create a new status story (text, image, or video)
  Future<StatusStoryItem?> postStatus({
    required String type, // 'TEXT', 'IMAGE', or 'VIDEO'
    required String content,
    String? caption,
    Color? backgroundColor,
    String? fontStyle,
    String? privacyModeOverride,
    List<String>? excludedUserIdsOverride,
    List<String>? allowedUserIdsOverride,
  }) async {
    try {
      await loadPrivacySettings();
      String processedContent = content;
      int sentBytes = content.length;

      if (type == 'IMAGE' && !content.startsWith('http') && !content.startsWith('data:image')) {
        // Compress image first for fast, lightweight transfer
        String imagePath = content;
        try {
          imagePath = await DeviceMediaService.compressImage(content, maxDimension: 1280, quality: 82);
        } catch (_) {}

        final file = File(imagePath);
        if (await file.exists()) {
          sentBytes = await file.length();
          final rawExt = file.path.split('.').last.toLowerCase();
          final mimeType = (rawExt == 'png') ? 'image/png' : 'image/jpeg';
          final fileName = file.path.split(Platform.pathSeparator).last;

          final uploadRes = await ApiClient.instance.postMultipartFile(
            ApiEndpoints.statusUpload,
            file: file,
            fieldName: 'file',
            filename: fileName,
            mimeType: mimeType,
            fields: {
              'filename': fileName,
              'mimeType': mimeType,
            },
          );
          if (uploadRes.isSuccess && uploadRes.rawJson is Map && uploadRes.rawJson['url'] != null) {
            processedContent = uploadRes.rawJson['url'].toString();
          } else {
            debugPrint('[StatusService] Multipart image status upload failed: ${uploadRes.errorMessage}');
            return null;
          }
        }
      } else if (type == 'VIDEO' && !content.startsWith('http') && !content.startsWith('data:video')) {
        final file = File(content);
        if (await file.exists()) {
          sentBytes = await file.length();
          final fileName = file.path.split(Platform.pathSeparator).last;
          final uploadRes = await ApiClient.instance.postMultipartFile(
            ApiEndpoints.statusUpload,
            file: file,
            fieldName: 'file',
            filename: fileName,
            mimeType: 'video/mp4',
            fields: {
              'filename': fileName,
              'mimeType': 'video/mp4',
            },
            timeout: const Duration(seconds: 120),
          );
          if (uploadRes.isSuccess && uploadRes.rawJson is Map && uploadRes.rawJson['url'] != null) {
            processedContent = uploadRes.rawJson['url'].toString();
            // Cache local video file under the remote URL key so opening own status plays immediately
            await LajuMediaCacheManager.instance.putFile(processedContent, file);
            final resolved = resolveMediaUrl(processedContent);
            if (resolved != processedContent) {
              await LajuMediaCacheManager.instance.putFile(resolved, file);
            }
          } else {
            debugPrint('[StatusService] Multipart video status upload failed: ${uploadRes.errorMessage}');
            return null;
          }
        }
      }

      String? hexColor;
      if (backgroundColor != null) {
        hexColor = '#${backgroundColor.value.toRadixString(16).padLeft(8, '0').substring(2)}';
      }

      final effectiveMode = privacyModeOverride ?? privacyMode;
      final effectiveExcluded = excludedUserIdsOverride ?? excludedUserIds;
      final effectiveAllowed = allowedUserIdsOverride ?? allowedUserIds;

      final response = await ApiClient.instance.post(
        ApiEndpoints.status,
        body: {
          'type': type,
          'content': processedContent,
          if (caption != null && caption.isNotEmpty) 'caption': caption,
          if (hexColor != null) 'backgroundColor': hexColor,
          if (fontStyle != null) 'fontStyle': fontStyle,
          'privacyMode': effectiveMode,
          if (effectiveMode == 'contacts_except') 'excludedUserIds': effectiveExcluded,
          if (effectiveMode == 'only_share') 'allowedUserIds': effectiveAllowed,
        },
      );

      if (response.isSuccess && response.rawJson is Map) {
        final data = response.rawJson as Map<String, dynamic>;
        final story = _mapStoryItem(data);
        cachedMyStatuses.insert(0, story);
        DataStorageController.instance.recordStatusSent(bytes: sentBytes);
        return story;
      }
    } catch (e) {
      debugPrint('[StatusService] postStatus error: $e');
    }
    return null;
  }

  /// Get active statuses posted by current user
  Future<List<StatusStoryItem>> getMyStatuses() async {
    try {
      final response = await ApiClient.instance.get(ApiEndpoints.statusMe);
      if (response.isSuccess && response.rawJson is List) {
        final list = response.rawJson as List;
        final items = list
            .map((item) => _mapStoryItem(item as Map<String, dynamic>))
            .where((s) => !s.isExpired)
            .toList();
        cachedMyStatuses = items;
        return items;
      }
    } catch (e) {
      debugPrint('[StatusService] getMyStatuses error: $e');
    }
    return cachedMyStatuses.where((s) => !s.isExpired).toList();
  }

  /// Get active statuses from contacts (shared conversation members / contacts)
  Future<List<StatusContactGroup>> getContactsStatuses() async {
    try {
      final response = await ApiClient.instance.get(ApiEndpoints.statusContacts);
      if (response.isSuccess && response.rawJson is List) {
        final list = response.rawJson as List;
        final groups = <StatusContactGroup>[];

        for (final item in list) {
          if (item is! Map<String, dynamic>) continue;
          final username = item['username'] ?? 'Kontak';
          final userId = (item['userId'] ?? item['id']) as String?;
          final avatarUrl = item['avatarUrl'] as String? ?? item['avatar'] as String?;
          final storiesRaw = item['stories'] as List? ?? [];
          final stories = storiesRaw
              .map((s) => _mapStoryItem(s as Map<String, dynamic>))
              .where((s) => !s.isExpired)
              .toList();

          if (stories.isEmpty) continue;

          // Check if any story is viewed
          bool allViewed = true;
          for (final s in storiesRaw) {
            final views = (s as Map<String, dynamic>)['views'] as List? ?? [];
            if (views.isEmpty) {
              allViewed = false;
              break;
            }
          }

          final lastStory = stories.last;
          final isMuted = item['isMuted'] == true || (userId != null && mutedUserIds.contains(userId));
          if (item['isMuted'] == true && userId != null) {
            mutedUserIds.add(userId);
          }
          groups.add(
            StatusContactGroup(
              name: username,
              userId: userId,
              avatarUrl: avatarUrl,
              time: lastStory.time,
              storyCount: stories.length,
              storyColor: lastStory.backgroundColor,
              stories: stories,
              isViewed: allViewed,
              isMuted: isMuted,
            ),
          );
        }

        cachedContactGroups = groups;
        return groups;
      }
    } catch (e) {
      debugPrint('[StatusService] getContactsStatuses error: $e');
    }
    return cachedContactGroups;
  }

  Future<bool> muteStatusContact(String targetUserId) async {
    try {
      final res = await ApiClient.instance.post(ApiEndpoints.statusMuteContact(targetUserId));
      if (res.isSuccess) {
        mutedUserIds.add(targetUserId);
        cachedContactGroups = cachedContactGroups
            .map((g) => g.userId == targetUserId
                ? StatusContactGroup(
                    name: g.name,
                    userId: g.userId,
                    avatarUrl: g.avatarUrl,
                    time: g.time,
                    storyCount: g.storyCount,
                    storyColor: g.storyColor,
                    stories: g.stories,
                    isViewed: g.isViewed,
                    isMuted: true,
                  )
                : g)
            .toList();
        return true;
      }
    } catch (e) {
      debugPrint('[StatusService] muteStatusContact error: $e');
    }
    return false;
  }

  Future<bool> unmuteStatusContact(String targetUserId) async {
    try {
      final res = await ApiClient.instance.delete(ApiEndpoints.statusMuteContact(targetUserId));
      if (res.isSuccess) {
        mutedUserIds.remove(targetUserId);
        cachedContactGroups = cachedContactGroups
            .map((g) => g.userId == targetUserId
                ? StatusContactGroup(
                    name: g.name,
                    userId: g.userId,
                    avatarUrl: g.avatarUrl,
                    time: g.time,
                    storyCount: g.storyCount,
                    storyColor: g.storyColor,
                    stories: g.stories,
                    isViewed: g.isViewed,
                    isMuted: false,
                  )
                : g)
            .toList();
        return true;
      }
    } catch (e) {
      debugPrint('[StatusService] unmuteStatusContact error: $e');
    }
    return false;
  }

  /// Get detailed viewers list for a specific story
  Future<List<StatusViewerItem>> getStatusViewers(String storyId) async {
    try {
      final response = await ApiClient.instance.get(ApiEndpoints.statusViews(storyId));
      if (response.isSuccess && response.rawJson is List) {
        return (response.rawJson as List)
            .map((v) => StatusViewerItem.fromJson(v as Map<String, dynamic>))
            .toList();
      }
    } catch (e) {
      debugPrint('[StatusService] getStatusViewers error: $e');
    }
    return [];
  }

  /// React to a status story with an emoji
  Future<bool> reactToStatus(String storyId, String emoji) async {
    try {
      final response = await ApiClient.instance.post(
        ApiEndpoints.statusReact(storyId),
        body: {'emoji': emoji},
      );
      return response.isSuccess;
    } catch (e) {
      debugPrint('[StatusService] reactToStatus error: $e');
      return false;
    }
  }

  /// Mark status as viewed
  Future<void> markStatusViewed(String storyId) async {
    try {
      await ApiClient.instance.post(ApiEndpoints.statusView(storyId));
      DataStorageController.instance.recordStatusReceived(bytes: 1024);
    } catch (e) {
      debugPrint('[StatusService] markStatusViewed error: $e');
    }
  }

  /// Get official announcements & visual stories from LAJU
  Future<List<StatusStoryItem>> getOfficialStatuses() async {
    try {
      final response = await ApiClient.instance.get(ApiEndpoints.statusOfficial);
      if (response.isSuccess && response.rawJson is List) {
        final list = response.rawJson as List;
        final items = list
            .map((item) => _mapOfficialStoryItem(item as Map<String, dynamic>))
            .where((s) => !s.isExpired)
            .toList();
        cachedOfficialStatuses = items;
        return items;
      }
    } catch (e) {
      debugPrint('[StatusService] getOfficialStatuses error: $e');
    }
    return cachedOfficialStatuses.where((s) => !s.isExpired).toList();
  }

  /// Mark official status announcement as viewed
  Future<void> markOfficialStatusViewed(String storyId) async {
    try {
      await ApiClient.instance.post(ApiEndpoints.statusOfficialView(storyId));
      DataStorageController.instance.recordStatusReceived(bytes: 1024);
    } catch (e) {
      debugPrint('[StatusService] markOfficialStatusViewed error: $e');
    }
  }

  StatusStoryItem _mapOfficialStoryItem(Map<String, dynamic> json) {
    final id = json['id'] as String?;
    final title = json['title'] as String? ?? 'Pengumuman Resmi';
    final content = json['content'] as String? ?? '';
    final mediaType = json['mediaType'] as String? ?? 'TEXT';
    final mediaUrl = json['mediaUrl'] as String?;
    final bgHex = json['backgroundColor'] as String?;
    final actionTitle = json['actionTitle'] as String?;
    final actionUrl = json['actionUrl'] as String?;
    final createdAtStr = json['createdAt'] as String?;
    final expiresAtStr = json['expiresAt'] as String?;
    final isViewed = json['isViewed'] == true;

    Color bgColor = const Color(0xFF0F172A);
    if (bgHex != null && bgHex.isNotEmpty) {
      try {
        final cleanHex = bgHex.replaceAll('#', '');
        if (cleanHex.length == 6) {
          bgColor = Color(int.parse('FF$cleanHex', radix: 16));
        } else if (cleanHex.length == 8) {
          bgColor = Color(int.parse(cleanHex, radix: 16));
        }
      } catch (_) {}
    }

    DateTime? createdAtDt;
    DateTime? expiresAtDt;
    String timeStr = 'Resmi';

    if (createdAtStr != null) {
      try {
        createdAtDt = DateHelper.parseUtc(createdAtStr);
        final diff = DateTime.now().difference(createdAtDt);
        if (diff.inMinutes < 1) {
          timeStr = 'Baru saja';
        } else if (diff.inHours < 1) {
          timeStr = '${diff.inMinutes} menit yang lalu';
        } else if (diff.inHours < 24) {
          timeStr = '${diff.inHours} jam yang lalu';
        } else {
          timeStr = 'Kemarin';
        }
      } catch (_) {}
    }

    if (expiresAtStr != null) {
      try {
        expiresAtDt = DateHelper.parseUtc(expiresAtStr);
      } catch (_) {}
    }

    final isVideo = mediaType == 'VIDEO' && mediaUrl != null && mediaUrl.isNotEmpty;
    final isPhoto = mediaType == 'IMAGE' && mediaUrl != null && mediaUrl.isNotEmpty;
    final resolvedUrl = (isPhoto || isVideo) ? resolveMediaUrl(mediaUrl!) : null;

    final viewers = isViewed
        ? [
            StatusViewerItem(
              userId: 'me',
              username: 'Anda',
              viewedAt: DateTime.now(),
            )
          ]
        : const <StatusViewerItem>[];

    return StatusStoryItem(
      id: id,
      text: (isPhoto || isVideo) ? (content.isNotEmpty ? content : title) : '$title\n\n$content',
      time: timeStr,
      backgroundColor: bgColor,
      imageAsset: isPhoto ? resolvedUrl : null,
      isPhoto: isPhoto,
      isVideo: isVideo,
      videoUrl: isVideo ? resolvedUrl : null,
      isOfficial: true,
      actionTitle: actionTitle,
      actionUrl: actionUrl,
      viewers: viewers,
      createdAt: createdAtDt,
      expiresAt: expiresAtDt,
    );
  }

  /// Delete a status story
  Future<bool> deleteStatus(String storyId) async {
    try {
      final response = await ApiClient.instance.delete(ApiEndpoints.statusById(storyId));
      return response.isSuccess;
    } catch (e) {
      debugPrint('[StatusService] deleteStatus error: $e');
      return false;
    }
  }

  StatusStoryItem _mapStoryItem(Map<String, dynamic> json) {
    final id = json['id'] as String?;
    final type = json['type'] as String? ?? 'TEXT';
    final content = json['content'] as String? ?? '';
    final caption = json['caption'] as String?;
    final bgHex = json['backgroundColor'] as String?;
    final fontStyle = json['fontStyle'] as String?;
    final createdAtStr = json['createdAt'] as String?;
    final expiresAtStr = json['expiresAt'] as String?;

    Color bgColor = const Color(0xFF0F3E37);
    if (bgHex != null && bgHex.isNotEmpty) {
      try {
        final cleanHex = bgHex.replaceAll('#', '');
        if (cleanHex.length == 6) {
          bgColor = Color(int.parse('FF$cleanHex', radix: 16));
        } else if (cleanHex.length == 8) {
          bgColor = Color(int.parse(cleanHex, radix: 16));
        }
      } catch (_) {}
    }

    DateTime? createdAtDt;
    DateTime? expiresAtDt;
    String timeStr = 'Baru saja';

    if (createdAtStr != null) {
      try {
        createdAtDt = DateHelper.parseUtc(createdAtStr);
        final diff = DateTime.now().difference(createdAtDt);
        if (diff.inMinutes < 1) {
          timeStr = 'Baru saja';
        } else if (diff.inHours < 1) {
          timeStr = '${diff.inMinutes} menit yang lalu';
        } else if (diff.inHours < 24) {
          timeStr = '${diff.inHours} jam yang lalu';
        } else {
          timeStr = 'Kemarin';
        }
      } catch (_) {}
    }

    if (expiresAtStr != null) {
      try {
        expiresAtDt = DateHelper.parseUtc(expiresAtStr);
      } catch (_) {}
    }

    // Map viewers
    final viewsRaw = json['views'] as List? ?? [];
    final viewers = viewsRaw
        .map((v) => StatusViewerItem.fromJson(v as Map<String, dynamic>))
        .toList();

    final isVideo = type == 'VIDEO';
    final isPhoto = type == 'IMAGE';
    final resolvedMedia = (isPhoto || isVideo) ? resolveMediaUrl(content) : null;

    return StatusStoryItem(
      id: id,
      text: (isPhoto || isVideo) ? (caption ?? '') : content,
      time: timeStr,
      backgroundColor: bgColor,
      fontStyle: fontStyle,
      imageAsset: isPhoto ? resolvedMedia : null,
      isPhoto: isPhoto,
      isVideo: isVideo,
      videoUrl: isVideo ? resolvedMedia : null,
      viewers: viewers,
      createdAt: createdAtDt,
      expiresAt: expiresAtDt,
    );
  }
}
