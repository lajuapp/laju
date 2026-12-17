import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../theme/theme_controller.dart';
import '../utils/link_helper.dart';

/// Renders text with auto-detected clickable links (URLs, domains, `laju://`, emails)
/// in a WhatsApp/Telegram style, while safely managing [TapGestureRecognizer] lifecycles.
class LajuLinkText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final TextStyle? linkStyle;
  final List<InlineSpan>? trailingSpans;
  final ValueChanged<String>? onLinkTap;
  final int? maxLines;
  final TextOverflow overflow;
  final TextAlign textAlign;

  const LajuLinkText({
    super.key,
    required this.text,
    required this.style,
    this.linkStyle,
    this.trailingSpans,
    this.onLinkTap,
    this.maxLines,
    this.overflow = TextOverflow.clip,
    this.textAlign = TextAlign.start,
  });

  /// High-contrast link color matching WhatsApp/Telegram readability on both
  /// light and dark chat bubbles.
  static Color defaultLinkColor({required bool isDark}) {
    return isDark ? const Color(0xFF53BDEB) : const Color(0xFF027EB5);
  }

  @override
  State<LajuLinkText> createState() => _LajuLinkTextState();
}

class _LajuLinkTextState extends State<LajuLinkText> {
  late List<TextLinkSegment> _segments;
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void initState() {
    super.initState();
    _rebuildSegmentsAndRecognizers();
  }

  @override
  void didUpdateWidget(covariant LajuLinkText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text || oldWidget.onLinkTap != widget.onLinkTap) {
      _rebuildSegmentsAndRecognizers();
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  void _rebuildSegmentsAndRecognizers() {
    _disposeRecognizers();
    _segments = LinkHelper.parseSegments(widget.text);
    for (final segment in _segments) {
      if (segment.isLink && segment.launchUrl != null) {
        final targetUrl = segment.launchUrl!;
        final recognizer = TapGestureRecognizer()
          ..onTap = () {
            if (widget.onLinkTap != null) {
              widget.onLinkTap!(targetUrl);
            } else {
              LinkHelper.openUrl(context, targetUrl);
            }
          };
        _recognizers.add(recognizer);
      }
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = ThemeModeController.instance.isDarkMode(context);
    final effectiveLinkColor =
        widget.linkStyle?.color ?? LajuLinkText.defaultLinkColor(isDark: isDark);
    final effectiveLinkStyle = widget.linkStyle ??
        widget.style.copyWith(
          color: effectiveLinkColor,
          decoration: TextDecoration.underline,
          decorationColor: effectiveLinkColor,
        );

    final children = <InlineSpan>[];
    int recognizerIndex = 0;

    for (final segment in _segments) {
      if (segment.isLink && recognizerIndex < _recognizers.length) {
        children.add(
          TextSpan(
            text: segment.text,
            style: effectiveLinkStyle,
            recognizer: _recognizers[recognizerIndex++],
          ),
        );
      } else {
        children.add(
          TextSpan(
            text: segment.text,
            style: widget.style,
          ),
        );
      }
    }

    if (widget.trailingSpans != null && widget.trailingSpans!.isNotEmpty) {
      children.addAll(widget.trailingSpans!);
    }

    return Text.rich(
      TextSpan(children: children),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      textAlign: widget.textAlign,
    );
  }
}
