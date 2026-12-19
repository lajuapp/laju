import 'dart:io';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:laju_mobile/features/messaging/presentation/widgets/chat_bubble.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChatBubble.resolveImageProvider', () {
    late Directory tempDir;
    late File tempImage;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('laju_chat_bubble_img_test_');
      tempImage = File('${tempDir.path}/sample_photo.jpg');
      await tempImage.writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('resolves local absolute POSIX file path to FileImage instead of NetworkImage', () {
      final provider = ChatBubble.resolveImageProvider(tempImage.path);
      expect(provider, isA<FileImage>());
      expect((provider as FileImage).file.path, tempImage.path);
    });

    test('resolves file:// URI to FileImage', () {
      final provider = ChatBubble.resolveImageProvider(tempImage.uri.toString());
      expect(provider, isA<FileImage>());
      expect((provider as FileImage).file.path, tempImage.path);
    });

    test('resolves server-relative /attachments/media path to NetworkImage', () {
      final provider = ChatBubble.resolveImageProvider('/attachments/media/chat-test-123.jpg');
      expect(provider, isA<NetworkImage>());
      expect((provider as NetworkImage).url, endsWith('/attachments/media/chat-test-123.jpg'));
    });

    test('resolves base64 data URI to MemoryImage', () {
      final provider = ChatBubble.resolveImageProvider('data:image/jpeg;base64,/9j/2Q==');
      expect(provider, isA<MemoryImage>());
    });

    test('resolves asset path to AssetImage', () {
      final provider = ChatBubble.resolveImageProvider('assets/images/logo.png');
      expect(provider, isA<AssetImage>());
    });
  });
}
