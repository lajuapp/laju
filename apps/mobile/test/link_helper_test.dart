import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:laju_mobile/core/core.dart';

void main() {
  group('LinkHelper.parseSegments', () {
    test('detects https and http URLs inside text', () {
      final segments = LinkHelper.parseSegments(
        'Cek https://laju.chat/download dan http://example.org/test?a=1&b=2 ya',
      );
      final links = segments.where((s) => s.isLink).toList();

      expect(links.length, 2);
      expect(links[0].text, 'https://laju.chat/download');
      expect(links[0].launchUrl, 'https://laju.chat/download');
      expect(links[0].type, LinkMatchType.url);

      expect(links[1].text, 'http://example.org/test?a=1&b=2');
      expect(links[1].launchUrl, 'http://example.org/test?a=1&b=2');
    });

    test('detects www. and bare domain URLs and prepends https://', () {
      final segments = LinkHelper.parseSegments(
        'Buka www.google.com atau laju.chat/u/budi dan tokopedia.co.id/promo atau x.com/laju.',
      );
      final links = segments.where((s) => s.isLink).toList();

      expect(links.length, 4);
      expect(links[0].text, 'www.google.com');
      expect(links[0].launchUrl, 'https://www.google.com');

      expect(links[1].text, 'laju.chat/u/budi');
      expect(links[1].launchUrl, 'https://laju.chat/u/budi');

      expect(links[2].text, 'tokopedia.co.id/promo');
      expect(links[2].launchUrl, 'https://tokopedia.co.id/promo');

      expect(links[3].text, 'x.com/laju');
      expect(links[3].launchUrl, 'https://x.com/laju');
    });

    test('detects custom laju:// deep links', () {
      final links = LinkHelper.extractLinks(
        'Tambah kontak: laju://contact?u=budi&id=12345',
      );

      expect(links.length, 1);
      expect(links.first.text, 'laju://contact?u=budi&id=12345');
      expect(links.first.launchUrl, 'laju://contact?u=budi&id=12345');
    });

    test('detects email addresses as mailto: without splitting domain', () {
      final links = LinkHelper.extractLinks('Hubungi support@laju.chat untuk bantuan.');

      expect(links.length, 1);
      expect(links.first.text, 'support@laju.chat');
      expect(links.first.launchUrl, 'mailto:support@laju.chat');
      expect(links.first.type, LinkMatchType.email);
    });

    test('strips trailing punctuation while preserving balanced parentheses', () {
      final s1 = LinkHelper.parseSegments('Lihat (https://google.com), oke?');
      expect(s1.where((s) => s.isLink).single.text, 'https://google.com');
      expect(s1.map((s) => s.text).join(), 'Lihat (https://google.com), oke?');

      final s2 = LinkHelper.parseSegments(
        'Wiki: https://en.wikipedia.org/wiki/Flutter_(software).',
      );
      expect(
        s2.where((s) => s.isLink).single.text,
        'https://en.wikipedia.org/wiki/Flutter_(software)',
      );
      expect(
        s2.map((s) => s.text).join(),
        'Wiki: https://en.wikipedia.org/wiki/Flutter_(software).',
      );

      final s3 = LinkHelper.parseSegments('Cek google.com.');
      expect(s3.where((s) => s.isLink).single.text, 'google.com');
      expect(s3.last.text, '.');
    });

    test('does not falsely match non-links like versions, prices, or filenames', () {
      expect(LinkHelper.extractLinks('Versi v1.0.11 sudah rilis jam 12.30'), isEmpty);
      expect(LinkHelper.extractLinks('Harga Rp.50.000 untuk foto.png dan file.pdf'), isEmpty);
      expect(LinkHelper.extractLinks('google.company bukan link'), isEmpty);
    });
  });

  group('LajuLinkText widget', () {
    testWidgets('renders plain text, styled link, trailingSpans, and fires onLinkTap', (tester) async {
      String? tappedUrl;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: LajuLinkText(
                text: 'https://laju.chat',
                style: const TextStyle(fontSize: 15, color: Colors.black),
                trailingSpans: const [
                  WidgetSpan(child: Text('09:15')),
                ],
                onLinkTap: (url) => tappedUrl = url,
              ),
            ),
          ),
        ),
      );

      expect(find.textContaining('https://laju.chat'), findsOneWidget);
      expect(find.text('09:15'), findsOneWidget);

      await tester.tap(find.byType(LajuLinkText));
      await tester.pump();

      expect(tappedUrl, 'https://laju.chat');
    });
  });
}
