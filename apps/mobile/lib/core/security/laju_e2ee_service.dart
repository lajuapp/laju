import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import '../network/api_client.dart';
import '../network/api_endpoints.dart';
import '../network/media_url_resolver.dart';

class EncryptedPayloadResult {
  final String ciphertext;
  final String nonce;
  final bool isEncrypted;

  const EncryptedPayloadResult({
    required this.ciphertext,
    required this.nonce,
    required this.isEncrypted,
  });
}

class EncryptedMediaResult {
  final Uint8List encryptedBytes;
  final String keyBase64;
  final String nonceBase64;

  const EncryptedMediaResult({
    required this.encryptedBytes,
    required this.keyBase64,
    required this.nonceBase64,
  });
}

/// Real End-to-End Encryption engine for LAJU Messenger:
/// - Key Agreement: X25519 (Curve25519 ECDH), deterministically derived from
///   the user's portable 32-byte zero-knowledge identity secret via HKDF-SHA256.
/// - Message AEAD: AES-256-GCM with fresh 12-byte CSPRNG nonces and conversationId AAD.
/// - Group AEAD: Per-message random 256-bit AES-GCM content key individually wrapped
///   for each active member via X25519 + HKDF-SHA256 + AES-256-GCM.
/// - Media AEAD: Client-side AES-256-GCM encryption before SeaweedFS upload; key & nonce
///   travel strictly inside the E2EE-encrypted message envelope.
/// - Safety Number: Signal-style 60-digit iterated SHA-512 fingerprint of sorted X25519 keys.
class LajuE2eeService {
  LajuE2eeService._();
  static final LajuE2eeService instance = LajuE2eeService._();

  static const int protocolVersion = 1;
  static const String algorithmId = 'x25519-aes256gcm';
  static const int _gcmMacLength = 16;
  static const int _gcmNonceLength = 12;

  final X25519 _x25519 = X25519();
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final Sha512 _sha512 = Sha512();
  final Random _csprng = Random.secure();

  SimpleKeyPair? _identityKeyPair;
  String? _myPublicKeyBase64;
  String? _publishedForUserId;

  final Map<String, String> _peerPublicKeys = {};
  final Map<String, SecretKey> _dmKeyCache = {};
  final Map<String, String> _decryptedMediaPathCache = {};

  bool get isReady => _identityKeyPair != null && _myPublicKeyBase64 != null;
  String? get myPublicKeyBase64 => _myPublicKeyBase64;

  /// Deterministically derives the user's X25519 E2EE keypair from their 32-byte
  /// zero-knowledge identity secret so account restore on a new phone recovers the
  /// exact same E2EE keypair without the server ever knowing the private key.
  Future<String> initFromIdentitySecret(String identitySecret) async {
    final trimmed = identitySecret.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('identitySecret must not be empty');
    }
    final seedSecretKey = await _hkdf.deriveKey(
      secretKey: SecretKey(utf8.encode(trimmed)),
      nonce: utf8.encode('laju-e2ee-salt-v1'),
      info: utf8.encode('laju-e2ee-x25519-v1'),
    );
    final seedBytes = await seedSecretKey.extractBytes();
    final keyPair = await _x25519.newKeyPairFromSeed(seedBytes);
    final pubKey = await keyPair.extractPublicKey();
    final pubB64 = base64Encode(pubKey.bytes);

    _identityKeyPair = keyPair;
    _myPublicKeyBase64 = pubB64;
    _dmKeyCache.clear();
    return pubB64;
  }

  /// Publishes the derived X25519 public key to the backend profile once per user session.
  Future<void> publishPublicKeyIfNeeded({String? userId}) async {
    final pub = _myPublicKeyBase64;
    final uid = userId ?? ApiClient.instance.userId;
    if (pub == null || pub.isEmpty || uid == null || uid.isEmpty) return;
    if (ApiClient.instance.authToken == null) return;
    if (_publishedForUserId == '$uid:$pub') return;

    try {
      final res = await ApiClient.instance.patch(
        ApiEndpoints.currentUser,
        body: {'e2eePublicKey': pub},
      );
      if (res.isSuccess) {
        _publishedForUserId = '$uid:$pub';
        _peerPublicKeys[uid] = pub;
      }
    } catch (e) {
      debugPrint('[E2EE] publishPublicKeyIfNeeded failed: $e');
    }
  }

  void cachePeerPublicKey(String userId, String? publicKeyBase64) {
    if (userId.isEmpty || publicKeyBase64 == null) return;
    final clean = publicKeyBase64.trim();
    if (clean.isEmpty) return;
    if (_peerPublicKeys[userId] != clean) {
      _peerPublicKeys[userId] = clean;
      // Invalidate any cached shared keys derived from an older key for this peer
      _dmKeyCache.removeWhere((k, _) => k.contains(userId));
    }
  }

  void cacheMemberPublicKeys(Map<String, dynamic>? memberKeys) {
    if (memberKeys == null || memberKeys.isEmpty) return;
    memberKeys.forEach((uid, pk) {
      if (pk is String && pk.trim().isNotEmpty) {
        cachePeerPublicKey(uid, pk);
      }
    });
  }

  String? getCachedPeerPublicKey(String userId) => _peerPublicKeys[userId];

  Future<String?> fetchPeerPublicKey(String userId) async {
    if (userId.isEmpty) return null;
    final cached = _peerPublicKeys[userId];
    if (cached != null && cached.isNotEmpty) return cached;
    if (ApiClient.instance.authToken == null) return null;

    try {
      final res = await ApiClient.instance.get(ApiEndpoints.userById(userId));
      if (res.isSuccess && res.rawJson is Map) {
        final pk = res.rawJson['e2eePublicKey']?.toString();
        if (pk != null && pk.trim().isNotEmpty) {
          cachePeerPublicKey(userId, pk);
          return pk.trim();
        }
      }
    } catch (_) {}
    return null;
  }

  List<int> _randomBytes(int length) =>
      List<int>.generate(length, (_) => _csprng.nextInt(256));

  Future<SecretKey> _deriveConversationKey({
    required String conversationId,
    required String peerPublicKeyBase64,
    required String infoLabel,
  }) async {
    final keyPair = _identityKeyPair;
    if (keyPair == null) {
      throw StateError('LajuE2eeService not initialized');
    }
    final cacheKey = '$infoLabel|$conversationId|$peerPublicKeyBase64';
    final cached = _dmKeyCache[cacheKey];
    if (cached != null) return cached;

    final peerPubBytes = base64Decode(peerPublicKeyBase64);
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: keyPair,
      remotePublicKey: SimplePublicKey(peerPubBytes, type: KeyPairType.x25519),
    );
    final derived = await _hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: utf8.encode(conversationId),
      info: utf8.encode(infoLabel),
    );

    if (_dmKeyCache.length >= 256) {
      _dmKeyCache.remove(_dmKeyCache.keys.first);
    }
    _dmKeyCache[cacheKey] = derived;
    return derived;
  }

  /// Encrypts a 1-on-1 message using X25519 + HKDF-SHA256 + AES-256-GCM.
  Future<EncryptedPayloadResult> encryptDirect({
    required String conversationId,
    required String peerPublicKeyBase64,
    required String plaintext,
  }) async {
    if (!isReady || peerPublicKeyBase64.trim().isEmpty) {
      return EncryptedPayloadResult(
        ciphertext: plaintext,
        nonce: base64Encode(_randomBytes(_gcmNonceLength)),
        isEncrypted: false,
      );
    }

    final dmKey = await _deriveConversationKey(
      conversationId: conversationId,
      peerPublicKeyBase64: peerPublicKeyBase64.trim(),
      infoLabel: 'laju-dm-aes256gcm-v1',
    );
    final nonce = _randomBytes(_gcmNonceLength);
    final box = await _aesGcm.encrypt(
      utf8.encode(plaintext),
      secretKey: dmKey,
      nonce: nonce,
      aad: utf8.encode(conversationId),
    );

    final nonceB64 = base64Encode(nonce);
    final envelope = jsonEncode({
      'v': protocolVersion,
      'alg': algorithmId,
      'mode': 'dm',
      'sp': _myPublicKeyBase64,
      'rp': peerPublicKeyBase64.trim(),
      'n': nonceB64,
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    });

    return EncryptedPayloadResult(
      ciphertext: envelope,
      nonce: nonceB64,
      isEncrypted: true,
    );
  }

  /// Encrypts a group message with a fresh 256-bit content key wrapped individually
  /// for each member's X25519 public key (including sender for history recovery).
  Future<EncryptedPayloadResult> encryptGroup({
    required String conversationId,
    required Map<String, String> memberPublicKeys,
    required String plaintext,
    String? myUserId,
  }) async {
    if (!isReady) {
      return EncryptedPayloadResult(
        ciphertext: plaintext,
        nonce: base64Encode(_randomBytes(_gcmNonceLength)),
        isEncrypted: false,
      );
    }

    final recipients = Map<String, String>.from(memberPublicKeys);
    final uid = myUserId ?? ApiClient.instance.userId;
    if (uid != null && uid.isNotEmpty && _myPublicKeyBase64 != null) {
      recipients[uid] = _myPublicKeyBase64!;
    }
    recipients.removeWhere((k, v) => k.isEmpty || v.trim().isEmpty);

    if (recipients.isEmpty) {
      return EncryptedPayloadResult(
        ciphertext: plaintext,
        nonce: base64Encode(_randomBytes(_gcmNonceLength)),
        isEncrypted: false,
      );
    }

    final contentKeyBytes = _randomBytes(32);
    final contentKey = SecretKey(contentKeyBytes);
    final nonce = _randomBytes(_gcmNonceLength);
    final box = await _aesGcm.encrypt(
      utf8.encode(plaintext),
      secretKey: contentKey,
      nonce: nonce,
      aad: utf8.encode(conversationId),
    );

    final wrappedKeys = <String, String>{};
    for (final entry in recipients.entries) {
      try {
        final wrapKey = await _deriveConversationKey(
          conversationId: conversationId,
          peerPublicKeyBase64: entry.value.trim(),
          infoLabel: 'laju-grp-wrap-v1',
        );
        final wrapNonce = _randomBytes(_gcmNonceLength);
        final wrapBox = await _aesGcm.encrypt(
          contentKeyBytes,
          secretKey: wrapKey,
          nonce: wrapNonce,
          aad: utf8.encode('$conversationId:${entry.key}'),
        );
        final combined = <int>[
          ...wrapNonce,
          ...wrapBox.cipherText,
          ...wrapBox.mac.bytes,
        ];
        wrappedKeys[entry.key] = base64Encode(combined);
      } catch (e) {
        debugPrint('[E2EE] Failed wrapping group key for ${entry.key}: $e');
      }
    }

    final nonceB64 = base64Encode(nonce);
    final envelope = jsonEncode({
      'v': protocolVersion,
      'alg': algorithmId,
      'mode': 'grp',
      'sp': _myPublicKeyBase64,
      'n': nonceB64,
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
      'keys': wrappedKeys,
    });

    return EncryptedPayloadResult(
      ciphertext: envelope,
      nonce: nonceB64,
      isEncrypted: true,
    );
  }

  /// Checks whether [rawCiphertext] is a LAJU E2EE v1 encrypted envelope.
  bool isE2eeEnvelope(String rawCiphertext) {
    if (!rawCiphertext.startsWith('{')) return false;
    return rawCiphertext.contains('"alg":"$algorithmId"') ||
        rawCiphertext.contains('"alg": "$algorithmId"');
  }

  /// Decrypts a LAJU E2EE v1 envelope (DM or Group).
  /// Returns legacy plaintext messages unchanged for full backward compatibility.
  Future<String> decryptMessage({
    required String conversationId,
    required String rawCiphertext,
    String? myUserId,
    String? peerPublicKeyFallback,
  }) async {
    if (!isE2eeEnvelope(rawCiphertext)) {
      return rawCiphertext;
    }
    if (!isReady) {
      return rawCiphertext;
    }

    try {
      final decoded = jsonDecode(rawCiphertext);
      if (decoded is! Map<String, dynamic>) return rawCiphertext;
      if (decoded['alg'] != algorithmId) return rawCiphertext;

      final mode = decoded['mode']?.toString() ?? 'dm';
      final nonce = base64Decode(decoded['n'].toString());
      final cipherText = base64Decode(decoded['ct'].toString());
      final macBytes = base64Decode(decoded['mac'].toString());
      final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));

      if (mode == 'dm') {
        final sp = decoded['sp']?.toString();
        final rp = decoded['rp']?.toString();
        // If we are the sender (sp == myPub), use rp (recipient pubkey); otherwise use sp (sender pubkey).
        String? remotePub;
        if (sp != null && sp == _myPublicKeyBase64) {
          remotePub = rp ?? peerPublicKeyFallback;
        } else {
          remotePub = sp ?? peerPublicKeyFallback;
        }
        if (remotePub == null || remotePub.isEmpty) {
          return rawCiphertext;
        }

        final dmKey = await _deriveConversationKey(
          conversationId: conversationId,
          peerPublicKeyBase64: remotePub,
          infoLabel: 'laju-dm-aes256gcm-v1',
        );
        final clearBytes = await _aesGcm.decrypt(
          secretBox,
          secretKey: dmKey,
          aad: utf8.encode(conversationId),
        );
        return utf8.decode(clearBytes);
      }

      if (mode == 'grp') {
        final uid = myUserId ?? ApiClient.instance.userId;
        final sp = decoded['sp']?.toString();
        final keysMap = decoded['keys'];
        if (uid == null || sp == null || keysMap is! Map) {
          return rawCiphertext;
        }
        final wrappedB64 = keysMap[uid]?.toString();
        if (wrappedB64 == null || wrappedB64.isEmpty) {
          return rawCiphertext;
        }
        final wrapped = base64Decode(wrappedB64);
        if (wrapped.length <= _gcmNonceLength + _gcmMacLength) {
          return rawCiphertext;
        }
        final wrapNonce = wrapped.sublist(0, _gcmNonceLength);
        final wrapMac = wrapped.sublist(wrapped.length - _gcmMacLength);
        final wrapCt = wrapped.sublist(_gcmNonceLength, wrapped.length - _gcmMacLength);

        final wrapKey = await _deriveConversationKey(
          conversationId: conversationId,
          peerPublicKeyBase64: sp,
          infoLabel: 'laju-grp-wrap-v1',
        );
        final contentKeyBytes = await _aesGcm.decrypt(
          SecretBox(wrapCt, nonce: wrapNonce, mac: Mac(wrapMac)),
          secretKey: wrapKey,
          aad: utf8.encode('$conversationId:$uid'),
        );
        final clearBytes = await _aesGcm.decrypt(
          secretBox,
          secretKey: SecretKey(contentKeyBytes),
          aad: utf8.encode(conversationId),
        );
        return utf8.decode(clearBytes);
      }
    } catch (e) {
      debugPrint('[E2EE] Decryption failed for conv=$conversationId: $e');
    }
    return rawCiphertext;
  }

  /// Encrypts raw attachment bytes client-side with a fresh 256-bit AES-GCM key.
  Future<EncryptedMediaResult> encryptMediaBytes(Uint8List plainBytes) async {
    final keyBytes = _randomBytes(32);
    final nonceBytes = _randomBytes(_gcmNonceLength);
    final box = await _aesGcm.encrypt(
      plainBytes,
      secretKey: SecretKey(keyBytes),
      nonce: nonceBytes,
    );
    final combined = Uint8List(box.cipherText.length + box.mac.bytes.length);
    combined.setRange(0, box.cipherText.length, box.cipherText);
    combined.setRange(box.cipherText.length, combined.length, box.mac.bytes);

    return EncryptedMediaResult(
      encryptedBytes: combined,
      keyBase64: base64Encode(keyBytes),
      nonceBase64: base64Encode(nonceBytes),
    );
  }

  /// Decrypts AES-256-GCM encrypted media bytes using [keyBase64] and [nonceBase64].
  Future<Uint8List> decryptMediaBytes({
    required Uint8List encryptedBytes,
    required String keyBase64,
    required String nonceBase64,
  }) async {
    if (encryptedBytes.length < _gcmMacLength) {
      throw StateError('Encrypted media blob is too short');
    }
    final cipherText = encryptedBytes.sublist(0, encryptedBytes.length - _gcmMacLength);
    final macBytes = encryptedBytes.sublist(encryptedBytes.length - _gcmMacLength);
    final clear = await _aesGcm.decrypt(
      SecretBox(
        cipherText,
        nonce: base64Decode(nonceBase64),
        mac: Mac(macBytes),
      ),
      secretKey: SecretKey(base64Decode(keyBase64)),
    );
    return Uint8List.fromList(clear);
  }

  /// Downloads an encrypted media blob from SeaweedFS/API, decrypts it locally
  /// into app temp cache, and returns the decrypted local file path.
  Future<String?> downloadAndDecryptMedia({
    required String mediaUrl,
    required String keyBase64,
    required String nonceBase64,
    String? originalFileName,
  }) async {
    final cacheKey = '$mediaUrl|$keyBase64';
    final cachedPath = _decryptedMediaPathCache[cacheKey];
    if (cachedPath != null && await File(cachedPath).exists()) {
      return cachedPath;
    }

    try {
      final ext = (originalFileName != null && originalFileName.contains('.'))
          ? originalFileName.split('.').last.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
          : 'bin';
      final dir = Directory('${Directory.systemTemp.path}/laju_decrypted_media');
      final hash = await _sha512.hash(utf8.encode(cacheKey));
      final fileName = hash.bytes.take(12).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final outFile = File('${dir.path}/$fileName.$ext');

      // Reuse already-decrypted file on disk across app restarts without re-downloading
      if (await outFile.exists() && await outFile.length() > 0) {
        _decryptedMediaPathCache[cacheKey] = outFile.path;
        return outFile.path;
      }

      final resolvedUrl = resolveMediaUrl(mediaUrl);
      if (resolvedUrl.isEmpty) return null;
      final uri = Uri.parse(resolvedUrl);
      final client = ApiClient.instance.createHttpClient(timeout: const Duration(seconds: 15));
      try {
        final req = await client.getUrl(uri).timeout(const Duration(seconds: 30));
        final token = ApiClient.instance.authToken;
        if (token != null && token.isNotEmpty) {
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        final res = await req.close().timeout(const Duration(seconds: 30));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          await res.drain<void>().catchError((_) {});
          return null;
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in res) {
          builder.add(chunk);
        }
        final encBytes = builder.toBytes();
        final plainBytes = await decryptMediaBytes(
          encryptedBytes: encBytes,
          keyBase64: keyBase64,
          nonceBase64: nonceBase64,
        );

        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        await outFile.writeAsBytes(plainBytes, flush: true);
        _decryptedMediaPathCache[cacheKey] = outFile.path;
        return outFile.path;
      } finally {
        client.close(force: false);
      }
    } catch (e) {
      debugPrint('[E2EE] downloadAndDecryptMedia failed: $e');
      return null;
    }
  }

  /// Computes a Signal-style 60-digit cryptographic Safety Number from both parties'
  /// X25519 public keys (sorted lexicographically so Alice & Bob see the exact same digits).
  Future<String?> computeSafetyNumber(String peerPublicKeyBase64) async {
    final myPub = _myPublicKeyBase64;
    if (myPub == null || peerPublicKeyBase64.trim().isEmpty) return null;

    try {
      final a = base64Decode(myPub);
      final b = base64Decode(peerPublicKeyBase64.trim());
      final sorted = [a, b]..sort((x, y) {
        final len = min(x.length, y.length);
        for (int i = 0; i < len; i++) {
          if (x[i] != y[i]) return x[i].compareTo(y[i]);
        }
        return x.length.compareTo(y.length);
      });

      // 5200 iterations of SHA-512 over sorted public keys (matching Signal numeric fingerprint)
      List<int> digest = [...sorted[0], ...sorted[1]];
      for (int i = 0; i < 5200; i++) {
        final h = await _sha512.hash([...digest, ...sorted[0], ...sorted[1]]);
        digest = h.bytes;
      }

      // Convert first 60 bytes -> 12 groups of 5 digits (60 digits total)
      final groups = <String>[];
      for (int g = 0; g < 12; g++) {
        final off = g * 5;
        final chunk = ((digest[off] & 0xff) << 32) |
            ((digest[off + 1] & 0xff) << 24) |
            ((digest[off + 2] & 0xff) << 16) |
            ((digest[off + 3] & 0xff) << 8) |
            (digest[off + 4] & 0xff);
        groups.add((chunk % 100000).toString().padLeft(5, '0'));
      }
      return groups.join(' ');
    } catch (e) {
      debugPrint('[E2EE] computeSafetyNumber failed: $e');
      return null;
    }
  }

  void clear() {
    _identityKeyPair = null;
    _myPublicKeyBase64 = null;
    _publishedForUserId = null;
    _peerPublicKeys.clear();
    _dmKeyCache.clear();
    _decryptedMediaPathCache.clear();
  }
}
