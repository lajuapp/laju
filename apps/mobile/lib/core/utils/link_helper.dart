import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../widgets/laju_toast.dart';

enum LinkMatchType {
  url,
  email,
}

class TextLinkSegment {
  final String text;
  final String? launchUrl;
  final LinkMatchType? type;

  const TextLinkSegment.plain(this.text)
      : launchUrl = null,
        type = null;

  const TextLinkSegment.link({
    required this.text,
    required this.launchUrl,
    required this.type,
  });

  bool get isLink => launchUrl != null && type != null;
}

/// Utility for detecting, normalizing, and opening clickable links in chat messages
/// (similar to WhatsApp and Telegram link behavior).
class LinkHelper {
  LinkHelper._();

  static const MethodChannel _deviceChannel = MethodChannel('com.laju/device');

  // Common TLDs for bare domains without scheme/www (avoids false positives like
  // version numbers `1.0.11`, prices `Rp.5000`, or filenames `foto.png`).
  static const String _bareDomainTlds =
      r'(?:co\.id|ac\.id|go\.id|or\.id|sch\.id|web\.id|my\.id|biz\.id|ponpes\.id|desa\.id|'
      r'com|net|org|io|co|id|chat|app|dev|ai|me|tv|gg|edu|gov|mil|info|biz|xyz|site|online|'
      r'store|shop|tech|cloud|page|link|be|ly|gl|to|in|uk|us|de|jp|sg|my|au|ca|fr|nl|ru|cn|'
      r'kr|tw|hk|vn|th|ph|br|mx|es|it|ch|se|no|fi|dk|pl|cz|tr|sa|ae|za|nz|asia|pro|live|news)';

  /// Combined regex matching:
  /// 1. Email addresses (matched first so domains inside emails are not split as web URLs)
  /// 2. Explicit URL schemes (`https://`, `http://`, `laju://`)
  /// 3. `www.` domains without scheme
  /// 4. Bare domains with recognized TLDs (e.g. `laju.chat/u/budi`, `google.com`)
  static final RegExp _linkRegex = RegExp(
    r'(?<email>(?<![\w.+-])[a-zA-Z0-9._%+-]+@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+)|'
    r'(?<scheme>(?:https?|laju):\/\/[^\s<>]+)|'
    r'(?<www>(?<![\w@/.:-])www\.[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+(?:[\/?#][^\s<>]*)?)|'
    r'(?<bare>(?<![\w@/.:-])(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+'
    '$_bareDomainTlds'
    r'(?::\d{1,5})?(?:[\/?#][^\s<>]*)?(?![\w-]|\.\w))',
    caseSensitive: false,
  );

  static const Set<String> _alwaysTrimTrailingChars = {
    '.',
    ',',
    '!',
    '?',
    ';',
    ':',
    "'",
    '"',
    '…',
    '»',
    '”',
    '’',
  };

  /// Splits [text] into plain-text and clickable-link segments.
  static List<TextLinkSegment> parseSegments(String text) {
    if (text.isEmpty) return const [];

    final segments = <TextLinkSegment>[];
    int lastEnd = 0;

    for (final match in _linkRegex.allMatches(text)) {
      if (match.start < lastEnd) continue;

      final rawMatched = match.group(0)!;
      final isEmail = match.namedGroup('email') != null;

      final cleaned = isEmail ? _trimTrailingPunctuation(rawMatched) : _trimUrlTrailingChars(rawMatched);
      if (cleaned.isEmpty) continue;

      final cleanedEnd = match.start + cleaned.length;

      if (match.start > lastEnd) {
        segments.add(TextLinkSegment.plain(text.substring(lastEnd, match.start)));
      }

      final type = isEmail ? LinkMatchType.email : LinkMatchType.url;
      final launchUrl = normalizeUrl(cleaned, type: type);

      segments.add(
        TextLinkSegment.link(
          text: cleaned,
          launchUrl: launchUrl,
          type: type,
        ),
      );

      lastEnd = cleanedEnd;
    }

    if (lastEnd < text.length) {
      segments.add(TextLinkSegment.plain(text.substring(lastEnd)));
    }

    return segments;
  }

  /// Extracts only the link segments from [text].
  static List<TextLinkSegment> extractLinks(String text) {
    return parseSegments(text).where((s) => s.isLink).toList();
  }

  /// Checks whether [text] contains at least one clickable link.
  static bool containsLink(String text) {
    if (text.isEmpty) return false;
    return _linkRegex.hasMatch(text);
  }

  /// Normalizes a matched link string into a launchable URI string.
  static String normalizeUrl(String raw, {LinkMatchType? type}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;

    final lower = trimmed.toLowerCase();
    if (type == LinkMatchType.email ||
        (!lower.contains('://') && !lower.startsWith('mailto:') && _looksLikeEmail(trimmed))) {
      return lower.startsWith('mailto:') ? trimmed : 'mailto:$trimmed';
    }

    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('laju://') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('tel:')) {
      return trimmed;
    }

    return 'https://$trimmed';
  }

  static bool _looksLikeEmail(String value) {
    return RegExp(r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$').hasMatch(value);
  }

  static String _trimTrailingPunctuation(String input) {
    var result = input;
    while (result.isNotEmpty && _alwaysTrimTrailingChars.contains(result[result.length - 1])) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  /// Trims trailing punctuation and unbalanced closing brackets/parens from URLs,
  /// while preserving balanced ones (e.g. `https://en.wikipedia.org/wiki/Flutter_(software)`).
  static String _trimUrlTrailingChars(String input) {
    var result = input;
    while (result.isNotEmpty) {
      final last = result[result.length - 1];
      if (_alwaysTrimTrailingChars.contains(last)) {
        result = result.substring(0, result.length - 1);
        continue;
      }
      if (last == ')' && _countChar(result, ')') > _countChar(result, '(')) {
        result = result.substring(0, result.length - 1);
        continue;
      }
      if (last == ']' && _countChar(result, ']') > _countChar(result, '[')) {
        result = result.substring(0, result.length - 1);
        continue;
      }
      if (last == '}' && _countChar(result, '}') > _countChar(result, '{')) {
        result = result.substring(0, result.length - 1);
        continue;
      }
      if (last == '>' && _countChar(result, '>') > _countChar(result, '<')) {
        result = result.substring(0, result.length - 1);
        continue;
      }
      break;
    }
    return result;
  }

  static int _countChar(String s, String ch) {
    int count = 0;
    for (int i = 0; i < s.length; i++) {
      if (s[i] == ch) count++;
    }
    return count;
  }

  /// Opens [rawUrl] using the native `com.laju/device` MethodChannel (`openUrl`).
  /// Shows a helpful error toast if the platform cannot handle the URL.
  static Future<bool> openUrl(BuildContext context, String rawUrl) async {
    final normalized = normalizeUrl(rawUrl);
    if (normalized.isEmpty) return false;

    HapticFeedback.selectionClick();

    try {
      final opened = await _deviceChannel.invokeMethod<bool>(
        'openUrl',
        {'url': normalized},
      );
      if (opened == true) {
        return true;
      }
    } catch (e) {
      debugPrint('[LinkHelper] Failed to open URL "$normalized": $e');
    }

    if (context.mounted) {
      LajuToast.error(context, 'Tidak dapat membuka tautan');
    }
    return false;
  }
}
