import 'dart:io';
import 'package:flutter/services.dart';
import '../security/app_lock_controller.dart';

class DeviceDocumentResult {
  final String path;
  final String name;
  final int sizeBytes;

  const DeviceDocumentResult({
    required this.path,
    required this.name,
    required this.sizeBytes,
  });

  String get formattedSize {
    if (sizeBytes <= 0) return '0 B';
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class DeviceContactResult {
  final String name;
  final String phoneNumber;

  const DeviceContactResult({
    required this.name,
    required this.phoneNumber,
  });
}

class DeviceRecentMedia {
  final String id;
  final String path;
  final String? thumbnailPath;
  final bool isVideo;
  final int durationMs;
  final DateTime dateAdded;

  const DeviceRecentMedia({
    required this.id,
    required this.path,
    this.thumbnailPath,
    required this.isVideo,
    this.durationMs = 0,
    required this.dateAdded,
  });

  String get effectiveDisplayPath => (thumbnailPath != null && thumbnailPath!.isNotEmpty) ? thumbnailPath! : path;

  String get formattedDuration {
    if (!isVideo || durationMs <= 0) return '';
    final totalSeconds = (durationMs / 1000).round();
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

class DeviceMediaService {
  static const MethodChannel _channel = MethodChannel('com.laju/camera');

  /// Opens the phone's native Gallery / Photo Picker to choose a photo.
  /// Returns the absolute file path of the chosen photo, or null if cancelled.
  static Future<String?> openGallery() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final String? path = await _channel.invokeMethod<String>('openGallery');
      if (path != null && File(path).existsSync()) {
        return path;
      }
      return path;
    } on PlatformException catch (_) {
      return null;
    } catch (_) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Opens the device camera to record a video (enforcing max 60 seconds limit).
  /// Returns a map with 'path', 'durationMs', 'fileSize', 'thumbnailPath',
  /// or 'error' == 'DURATION_EXCEEDED' if video exceeds 60s.
  static Future<Map<String, dynamic>?> openVideoCamera() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final res = await _channel.invokeMapMethod<String, dynamic>('openVideoCamera');
      return res;
    } catch (_) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Opens the device gallery to pick a video file (enforcing max 60 seconds limit).
  /// Returns a map with 'path', 'durationMs', 'fileSize', 'thumbnailPath',
  /// or 'error' == 'DURATION_EXCEEDED' if video exceeds 60s.
  static Future<Map<String, dynamic>?> openVideoGallery() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final res = await _channel.invokeMapMethod<String, dynamic>('openVideoGallery');
      return res;
    } catch (_) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Check whether app has permission to read media (images/videos)
  static Future<bool> hasMediaPermission() async {
    try {
      final bool? res = await _channel.invokeMethod<bool>('hasMediaPermission');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Request permission to read media
  static Future<bool> requestMediaPermission() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final bool? res = await _channel.invokeMethod<bool>('requestMediaPermission');
      return res ?? false;
    } catch (_) {
      return false;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Retrieves recent photos and videos from device MediaStore for fast status/media picking.
  static Future<List<DeviceRecentMedia>> getRecentMedia({int limit = 60}) async {
    try {
      final hasPerm = await hasMediaPermission();
      if (!hasPerm) {
        final granted = await requestMediaPermission();
        if (!granted) return [];
      }
      final List? res = await _channel.invokeListMethod('getRecentMedia', {'limit': limit});
      if (res == null) return [];
      return res.map((item) {
        final map = Map<String, dynamic>.from(item as Map);
        final dateSec = (map['dateAdded'] as num?)?.toInt() ?? 0;
        return DeviceRecentMedia(
          id: map['id']?.toString() ?? '',
          path: map['path']?.toString() ?? '',
          thumbnailPath: map['thumbnailPath']?.toString(),
          isVideo: map['isVideo'] == true,
          durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
          dateAdded: DateTime.fromMillisecondsSinceEpoch(dateSec * 1000),
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }

  /// Resolves a full-resolution file path for a recent media asset (on iOS, exports the
  /// original photo/video from PHAsset on demand; on Android returns [media.path] directly).
  static Future<String> resolveRecentMediaPath(DeviceRecentMedia media) async {
    if (Platform.isIOS && media.id.isNotEmpty) {
      try {
        final resolved = await _channel.invokeMethod<String>('resolveMediaAsset', {'id': media.id});
        if (resolved != null && resolved.isNotEmpty && File(resolved).existsSync()) {
          return resolved;
        }
      } catch (_) {}
    }
    return media.path;
  }

  /// Copies an image file into the application's permanent internal storage directory.
  /// This ensures profile pictures survive app restart and cache cleanups.
  static Future<String> savePermanentAvatar(String sourcePath) async {
    try {
      final String? permanentPath = await _channel.invokeMethod<String>(
        'savePermanentAvatar',
        {'path': sourcePath},
      );
      if (permanentPath != null && permanentPath.isNotEmpty && File(permanentPath).existsSync()) {
        return permanentPath;
      }
    } catch (_) {}
    return sourcePath;
  }

  /// Compresses and downsamples an image file to standard messaging resolution.
  static Future<String> compressImage(String path, {int maxDimension = 1280, int quality = 82}) async {
    try {
      final String? compressed = await _channel.invokeMethod<String>(
        'compressImage',
        {
          'path': path,
          'maxDimension': maxDimension,
          'quality': quality,
        },
      );
      if (compressed != null && File(compressed).existsSync()) {
        return compressed;
      }
    } catch (_) {}
    return path;
  }

  /// Checks whether native camera hardware permission is granted.
  static Future<bool> hasCameraPermission() async {
    try {
      final bool? granted = await _channel.invokeMethod<bool>('hasCameraPermission');
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Requests native camera hardware permission from the OS.
  static Future<bool> requestCameraPermission() async {
    try {
      final bool? granted = await _channel.invokeMethod<bool>('requestCameraPermission');
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens the device's native Camera app to capture a photo in high resolution.
  /// Returns the absolute file path of the captured photo, or null if cancelled.
  static Future<String?> openCamera() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final String? path = await _channel.invokeMethod<String>('openSystemCamera');
      if (path != null && File(path).existsSync()) {
        return path;
      }
      return path;
    } on PlatformException catch (_) {
      return null;
    } catch (_) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Opens device Storage Access Framework to pick any real file/document.
  static Future<DeviceDocumentResult?> openDocument() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final map = await _channel.invokeMapMethod<String, dynamic>('openDocument');
      if (map != null && map['path'] != null) {
        final path = map['path'].toString();
        final name = map['name']?.toString() ?? path.split('/').last;
        final size = (map['size'] as num?)?.toInt() ?? (File(path).existsSync() ? File(path).lengthSync() : 0);
        return DeviceDocumentResult(path: path, name: name, sizeBytes: size);
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Opens device audio picker to choose any real audio file from storage.
  static Future<DeviceDocumentResult?> openAudio() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final map = await _channel.invokeMapMethod<String, dynamic>('openAudio');
      if (map != null && map['path'] != null) {
        final path = map['path'].toString();
        final name = map['name']?.toString() ?? path.split('/').last;
        final size = (map['size'] as num?)?.toInt() ?? (File(path).existsSync() ? File(path).lengthSync() : 0);
        return DeviceDocumentResult(path: path, name: name, sizeBytes: size);
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Opens native phone contacts picker to choose real contact.
  static Future<DeviceContactResult?> openContact() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final map = await _channel.invokeMapMethod<String, dynamic>('openContact');
      if (map != null && map['name'] != null) {
        return DeviceContactResult(
          name: map['name'].toString(),
          phoneNumber: map['phone']?.toString() ?? '',
        );
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Shares text and optionally an image file or raw image bytes via native OS share sheet (WhatsApp, Telegram, etc.)
  static Future<bool> shareContent({
    required String text,
    Uint8List? imageBytes,
    String? filePath,
    String? title,
  }) async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final bool? res = await _channel.invokeMethod<bool>('shareContent', {
        'text': text,
        'imageBytes': imageBytes,
        'filePath': filePath,
        'title': title ?? 'Bagikan Kode QR LAJU',
      });
      return res ?? true;
    } on PlatformException catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      return false;
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      return false;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Check whether app currently has storage/gallery write or read permission
  static Future<bool> hasStoragePermission() async {
    try {
      final bool? res = await _channel.invokeMethod<bool>('hasStoragePermission');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Request runtime permission for storage / photo gallery from the OS
  static Future<bool> requestStoragePermission() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final bool? res = await _channel.invokeMethod<bool>('requestStoragePermission');
      return res ?? false;
    } catch (_) {
      return false;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Open application details in system settings
  static Future<void> openAppSettings() async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      await _channel.invokeMethod('openAppSettings');
    } catch (_) {
      // Ignore
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Saves raw PNG/JPEG image bytes directly to the device Gallery/Photos under Pictures/LAJU
  static Future<bool> saveImageToGallery({
    required Uint8List imageBytes,
    String? fileName,
  }) async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      final bool? res = await _channel.invokeMethod<bool>('saveImageToGallery', {
        'imageBytes': imageBytes,
        'fileName': fileName ?? 'laju_qr_${DateTime.now().millisecondsSinceEpoch}.png',
      });
      return res ?? false;
    } catch (_) {
      return false;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }

  /// Exports the JSON account archive physically and opens native share chooser
  static Future<String?> exportAccountReport({
    required String fileName,
    required String content,
  }) async {
    try {
      AppLockController.instance.markExternalIntentStarted();
      const deviceChannel = MethodChannel('com.laju/device');
      final String? path = await deviceChannel.invokeMethod<String>(
        'exportAccountReport',
        {
          'fileName': fileName,
          'content': content,
        },
      );
      return path;
    } catch (e) {
      return null;
    } finally {
      AppLockController.instance.markExternalIntentFinished();
    }
  }
}
