import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:laju_mobile/core/security/laju_e2ee_service.dart';

void main() {
  final e2ee = LajuE2eeService.instance;

  const aliceSecret =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const bobSecret =
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  const eveSecret =
      'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';

  tearDown(() {
    e2ee.clear();
  });

  test('derives deterministic X25519 keypair from identitySecret for zero-knowledge restore', () async {
    final pub1 = await e2ee.initFromIdentitySecret(aliceSecret);
    e2ee.clear();
    final pub2 = await e2ee.initFromIdentitySecret(aliceSecret);
    expect(pub1, equals(pub2));
    expect(base64Decode(pub1).length, equals(32));
  });

  test('encrypts and decrypts 1-on-1 DM messages for both recipient and sender, rejecting tampering', () async {
    final bobPub = await e2ee.initFromIdentitySecret(bobSecret);
    final alicePub = await e2ee.initFromIdentitySecret(aliceSecret);
    expect(alicePub, isNot(equals(bobPub)));

    const convId = 'conv-dm-123';
    const secretText = 'Halo Bob, ini pesan rahasia E2EE LAJU!';

    // Alice encrypts for Bob
    final enc = await e2ee.encryptDirect(
      conversationId: convId,
      peerPublicKeyBase64: bobPub,
      plaintext: secretText,
    );
    expect(enc.isEncrypted, isTrue);
    expect(enc.ciphertext.contains(secretText), isFalse);
    expect(e2ee.isE2eeEnvelope(enc.ciphertext), isTrue);

    // Sender (Alice) can decrypt her own sent message
    final aliceDec = await e2ee.decryptMessage(
      conversationId: convId,
      rawCiphertext: enc.ciphertext,
    );
    expect(aliceDec, equals(secretText));

    // Recipient (Bob) can decrypt Alice's message
    await e2ee.initFromIdentitySecret(bobSecret);
    final bobDec = await e2ee.decryptMessage(
      conversationId: convId,
      rawCiphertext: enc.ciphertext,
    );
    expect(bobDec, equals(secretText));

    // Eavesdropper (Eve) CANNOT decrypt Alice->Bob message
    await e2ee.initFromIdentitySecret(eveSecret);
    final eveDec = await e2ee.decryptMessage(
      conversationId: convId,
      rawCiphertext: enc.ciphertext,
    );
    expect(eveDec, isNot(equals(secretText)));

    // Wrong conversationId AAD fails decryption even for Bob
    await e2ee.initFromIdentitySecret(bobSecret);
    final wrongConvDec = await e2ee.decryptMessage(
      conversationId: 'conv-other',
      rawCiphertext: enc.ciphertext,
    );
    expect(wrongConvDec, isNot(equals(secretText)));
  });

  test('encrypts and decrypts multi-member Group envelopes while blocking outsiders', () async {
    final bobPub = await e2ee.initFromIdentitySecret(bobSecret);
    final alicePub = await e2ee.initFromIdentitySecret(aliceSecret);

    const groupId = 'grp-secret-1';
    const msg = 'Rapat rahasia jam 19:00 WIB';

    final enc = await e2ee.encryptGroup(
      conversationId: groupId,
      myUserId: 'alice',
      memberPublicKeys: {
        'alice': alicePub,
        'bob': bobPub,
      },
      plaintext: msg,
    );
    expect(enc.isEncrypted, isTrue);
    expect(enc.ciphertext.contains(msg), isFalse);

    // Bob decrypts
    await e2ee.initFromIdentitySecret(bobSecret);
    final bobPlain = await e2ee.decryptMessage(
      conversationId: groupId,
      rawCiphertext: enc.ciphertext,
      myUserId: 'bob',
    );
    expect(bobPlain, equals(msg));

    // Eve (not in group) cannot decrypt
    await e2ee.initFromIdentitySecret(eveSecret);
    final evePlain = await e2ee.decryptMessage(
      conversationId: groupId,
      rawCiphertext: enc.ciphertext,
      myUserId: 'eve',
    );
    expect(evePlain, isNot(equals(msg)));
  });

  test('encrypts and decrypts media bytes client-side with AES-256-GCM and rejects tampering', () async {
    final original = Uint8List.fromList(utf8.encode('FAKE-JPEG-BINARY-DATA-0123456789'));
    final enc = await e2ee.encryptMediaBytes(original);
    expect(enc.encryptedBytes, isNot(equals(original)));

    final decrypted = await e2ee.decryptMediaBytes(
      encryptedBytes: enc.encryptedBytes,
      keyBase64: enc.keyBase64,
      nonceBase64: enc.nonceBase64,
    );
    expect(decrypted, equals(original));

    // Flip 1 byte -> GCM authentication tag verification must fail
    final tampered = Uint8List.fromList(enc.encryptedBytes);
    tampered[0] ^= 0xFF;
    expect(
      () => e2ee.decryptMediaBytes(
        encryptedBytes: tampered,
        keyBase64: enc.keyBase64,
        nonceBase64: enc.nonceBase64,
      ),
      throwsA(anything),
    );
  });

  test('computes identical 60-digit Safety Number independently on Alice and Bob devices', () async {
    final bobPub = await e2ee.initFromIdentitySecret(bobSecret);
    final alicePub = await e2ee.initFromIdentitySecret(aliceSecret);

    final aliceSn = await e2ee.computeSafetyNumber(bobPub);
    await e2ee.initFromIdentitySecret(bobSecret);
    final bobSn = await e2ee.computeSafetyNumber(alicePub);

    expect(aliceSn, isNotNull);
    expect(aliceSn, equals(bobSn));
    expect(aliceSn!.split(' ').length, equals(12));
    expect(aliceSn.replaceAll(' ', '').length, equals(60));
  });

  test('passes legacy plaintext messages through unchanged for backward compatibility', () async {
    await e2ee.initFromIdentitySecret(aliceSecret);
    const legacy = 'Pesan lama sebelum E2EE';
    final res = await e2ee.decryptMessage(
      conversationId: 'conv-legacy',
      rawCiphertext: legacy,
    );
    expect(res, equals(legacy));
  });
}
