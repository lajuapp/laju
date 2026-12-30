import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../network/media_url_resolver.dart';
import '../services/laju_media_cache_manager.dart';

/// Universal High-Performance Cached Image Widget for LAJU Mobile.
///
/// Features:
/// - Disk-cached network images with persistent offline storage via [LajuMediaCacheManager].
/// - Hardware-accelerated memory downsampling via [cacheWidth] and [cacheHeight] to save up to 85% RAM.
/// - Smooth cross-fade transition from placeholder to loaded image.
/// - Universal format support: HTTP/HTTPS, server-relative `/admin/media/...`, local files, assets, and base64.
class LajuCachedImage extends StatefulWidget {
  final String? imageUrlOrPath;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Alignment alignment;
  final BorderRadius? borderRadius;
  final int? cacheWidth;
  final int? cacheHeight;
  final Widget? placeholder;
  final Widget? errorWidget;
  final Duration fadeDuration;
  final Map<String, String>? httpHeaders;

  const LajuCachedImage({
    super.key,
    required this.imageUrlOrPath,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.borderRadius,
    this.cacheWidth,
    this.cacheHeight,
    this.placeholder,
    this.errorWidget,
    this.fadeDuration = const Duration(milliseconds: 200),
    this.httpHeaders,
  });

  @override
  State<LajuCachedImage> createState() => _LajuCachedImageState();
}

class _LajuCachedImageState extends State<LajuCachedImage> with SingleTickerProviderStateMixin {
  File? _cachedFile;
  Uint8List? _memoryBytes;
  bool _isLoading = true;
  bool _hasError = false;
  // Lazily allocated ONLY when an image finishes loading asynchronously (avoids
  // allocating a Ticker + FadeTransition opacity layer for already-cached images)
  AnimationController? _fadeController;
  Animation<double>? _fadeAnimation;

  void _triggerFadeIn() {
    if (!mounted) return;
    _fadeController ??= AnimationController(
      vsync: this,
      duration: widget.fadeDuration,
    );
    _fadeAnimation ??= CurvedAnimation(
      parent: _fadeController!,
      curve: Curves.easeOut,
    );
    _fadeController!.forward(from: 0);
  }

  @override
  void initState() {
    super.initState();

    // Instant synchronous cache resolution before first frame render
    final raw = widget.imageUrlOrPath?.trim();
    if (raw != null && raw.isNotEmpty) {
      if (raw.startsWith('assets/')) {
        _isLoading = false;
        return;
      }
      if (!raw.startsWith('data:image')) {
        final resolved = resolveMediaUrl(raw);
        final syncFile = LajuMediaCacheManager.instance.getCachedFileIfPresentSync(resolved);
        if (syncFile != null) {
          _cachedFile = syncFile;
          _isLoading = false;
          return;
        }
      }
    }

    _loadImage();
  }

  @override
  void didUpdateWidget(covariant LajuCachedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrlOrPath != widget.imageUrlOrPath) {
      _loadImage();
    }
  }

  @override
  void dispose() {
    _fadeController?.dispose();
    super.dispose();
  }

  Future<void> _loadImage() async {
    final raw = widget.imageUrlOrPath?.trim();
    if (raw == null || raw.isEmpty) {
      if (mounted) setState(() => _hasError = true);
      return;
    }

    // Never decode video URLs as images
    final isVideo = raw.endsWith('.mp4') || raw.endsWith('.mov') || raw.endsWith('.webm') || raw.startsWith('data:video');
    if (isVideo) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = true;
        });
      }
      return;
    }

    // 1. Base64 Data URI
    if (raw.startsWith('data:image')) {
      try {
        final b64 = raw.contains(',') ? raw.split(',').last : raw;
        final bytes = base64Decode(b64);
        if (mounted) {
          setState(() {
            _memoryBytes = bytes;
            _isLoading = false;
            _hasError = false;
          });
        }
        return;
      } catch (_) {
        if (mounted) setState(() => _hasError = true);
        return;
      }
    }

    // 2. Asset Image
    if (raw.startsWith('assets/')) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = false;
        });
      }
      return;
    }

    // 3. Local File System (async exists() so UI thread is never blocked)
    String filePath = raw;
    if (raw.startsWith('file://')) {
      try {
        filePath = Uri.parse(raw).toFilePath();
      } catch (_) {
        filePath = raw.replaceFirst('file://', '');
      }
    }

    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      try {
        final localFile = File(filePath);
        if (await localFile.exists()) {
          if (mounted) {
            setState(() {
              _cachedFile = localFile;
              _isLoading = false;
              _hasError = false;
            });
          }
          return;
        }
      } catch (_) {}
    }

    // 4. Remote / Server-Relative Network Image
    final resolvedUrl = resolveMediaUrl(raw);
    if (resolvedUrl.isEmpty) {
      if (mounted) setState(() => _hasError = true);
      return;
    }

    // Check cache hit for instant display without animation overhead
    final existingFile = await LajuMediaCacheManager.instance.getCachedFileIfPresent(resolvedUrl);
    if (existingFile != null && mounted) {
      setState(() {
        _cachedFile = existingFile;
        _isLoading = false;
        _hasError = false;
      });
      return;
    }

    // Fetch and store in persistent disk cache
    if (mounted) {
      setState(() {
        _isLoading = true;
        _hasError = false;
      });
    }

    final file = await LajuMediaCacheManager.instance.getSingleFile(
      resolvedUrl,
      headers: widget.httpHeaders,
    );

    if (!mounted) return;

    if (file != null && await file.exists()) {
      setState(() {
        _cachedFile = file;
        _isLoading = false;
        _hasError = false;
      });
      _triggerFadeIn();
    } else {
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  Widget _buildPlaceholder(BuildContext context) {
    if (widget.placeholder != null) return widget.placeholder!;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: (isDark ? Colors.white : Colors.black).withValues(alpha: isDark ? 0.05 : 0.03),
        borderRadius: widget.borderRadius,
      ),
    );
  }

  Widget _buildError(BuildContext context) {
    if (widget.errorWidget != null) return widget.errorWidget!;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        color: (isDark ? Colors.white : Colors.black).withValues(alpha: isDark ? 0.05 : 0.03),
        borderRadius: widget.borderRadius,
      ),
      child: Center(
        child: Icon(
          Icons.sticky_note_2_outlined,
          size: (widget.width != null && widget.width! < 60) ? 18 : 24,
          color: isDark ? Colors.white24 : Colors.black26,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final raw = widget.imageUrlOrPath?.trim() ?? '';

    // Safeguard aspect ratio: When fit is not BoxFit.fill, specifying both cacheWidth
    // and cacheHeight triggers ResizeImagePolicy.exact in Flutter engine, which forcibly
    // squashes or stretches non-square images into a distorted square bitmap.
    // By keeping only the dominant dimension, Flutter decodes the other dimension
    // proportionally, preserving the original aspect ratio perfectly.
    int? effCacheWidth = widget.cacheWidth;
    int? effCacheHeight = widget.cacheHeight;
    if (widget.fit != BoxFit.fill && effCacheWidth != null && effCacheHeight != null) {
      if (effCacheWidth >= effCacheHeight) {
        effCacheHeight = null;
      } else {
        effCacheWidth = null;
      }
    }

    Widget wrapFade(Widget image) {
      final anim = _fadeAnimation;
      if (anim == null) return image;
      return FadeTransition(opacity: anim, child: image);
    }

    Widget content;
    if (_hasError || raw.isEmpty) {
      content = _buildError(context);
    } else if (_isLoading) {
      content = _buildPlaceholder(context);
    } else if (_memoryBytes != null) {
      content = wrapFade(
        Image.memory(
          _memoryBytes!,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          alignment: widget.alignment,
          cacheWidth: effCacheWidth,
          cacheHeight: effCacheHeight,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _buildError(context),
        ),
      );
    } else if (raw.startsWith('assets/')) {
      content = wrapFade(
        Image.asset(
          raw,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          alignment: widget.alignment,
          cacheWidth: effCacheWidth,
          cacheHeight: effCacheHeight,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _buildError(context),
        ),
      );
    } else if (_cachedFile != null) {
      content = wrapFade(
        Image.file(
          _cachedFile!,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          alignment: widget.alignment,
          cacheWidth: effCacheWidth,
          cacheHeight: effCacheHeight,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => _buildError(context),
        ),
      );
    } else {
      content = _buildPlaceholder(context);
    }

    if (widget.borderRadius != null) {
      return ClipRRect(
        borderRadius: widget.borderRadius!,
        child: content,
      );
    }

    return content;
  }
}
