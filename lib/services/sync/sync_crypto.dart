import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

/// Exception thrown when cloud sync encryption/decryption fails (e.g. wrong
/// passphrase or corrupted ciphertext).
class SyncCryptoException implements Exception {
  const SyncCryptoException(this.message, {this.isWrongPassphrase = false});

  final String message;
  final bool isWrongPassphrase;

  @override
  String toString() => message;
}

/// Pure-Dart end-to-end encryption & hashing helpers for cloud sync.
///
/// Binary envelope format (`DFENC1`):
/// - Bytes 0..5   : ASCII magic `DFENC1` (6 bytes)
/// - Byte  6      : version `0x01` (1 byte)
/// - Byte  7      : flags (`0x01` = gzipped plaintext)
/// - Bytes 8..11  : PBKDF2 iteration count (uint32 big-endian)
/// - Bytes 12..27 : random salt (16 bytes)
/// - Bytes 28..39 : random AES-GCM nonce (12 bytes)
/// - Bytes 40..55 : AES-GCM authentication tag / MAC (16 bytes)
/// - Bytes 56..   : ciphertext
class SyncCrypto {
  const SyncCrypto._();

  static final List<int> _magic = utf8.encode('DFENC1');
  static const int _version = 1;
  static const int _flagGzipped = 1;
  static const int _saltLength = 16;
  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static const int _headerLength =
      6 + 1 + 1 + 4 + _saltLength + _nonceLength + _macLength;

  /// Strong default PBKDF2-HMAC-SHA256 iterations (fast enough on mobile &
  /// desktop while raising offline brute-force cost substantially).
  static const int defaultPbkdf2Iterations = 120000;

  /// Hard upper bound on PBKDF2 iterations accepted from remote envelopes to
  /// prevent CPU DoS via tampered headers.
  static const int maxPbkdf2Iterations = 600000;

  /// Hard upper bound on decompressed payload size to prevent gzip bombs.
  static const int maxDecompressedBytes = 64 * 1024 * 1024; // 64 MiB

  static const int _isolateGzipThresholdBytes = 32 * 1024;

  static final AesGcm _aesGcm = AesGcm.with256bits();
  static final Sha256 _sha256 = Sha256();
  static final Random _secureRandom = Random.secure();

  static Uint8List randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _secureRandom.nextInt(256);
    }
    return out;
  }

  /// Computes lowercase hex SHA-256 digest of [bytes].
  static Future<String> sha256Hex(List<int> bytes) async {
    final hash = await _sha256.hash(bytes);
    final sb = StringBuffer();
    for (final b in hash.bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// Computes RFC 7636 PKCE `S256` code_challenge from [codeVerifier].
  static Future<String> pkceCodeChallengeS256(String codeVerifier) async {
    final hash = await _sha256.hash(ascii.encode(codeVerifier));
    return base64UrlEncode(hash.bytes).replaceAll('=', '');
  }

  /// Generates a high-entropy URL-safe PKCE code_verifier.
  static String generatePkceVerifier() {
    return base64UrlEncode(randomBytes(32)).replaceAll('=', '');
  }

  /// Generates a random OAuth `state` nonce.
  static String generateStateToken() {
    return base64UrlEncode(randomBytes(24)).replaceAll('=', '');
  }

  /// Returns true if [bytes] begins with the `DFENC1` encrypted envelope magic.
  static bool isEncryptedEnvelope(List<int> bytes) {
    if (bytes.length < _headerLength) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) return false;
    }
    return true;
  }

  /// Compresses [plainBytes] with gzip (when [gzipCompress] is true) and
  /// encrypts using PBKDF2-HMAC-SHA256 + AES-256-GCM.
  ///
  /// Runs in a background isolate on native platforms so heavy PBKDF2 + gzip
  /// work never blocks the UI thread.
  static Future<Uint8List> encryptBytes({
    required List<int> plainBytes,
    required String passphrase,
    bool gzipCompress = true,
    int iterations = defaultPbkdf2Iterations,
  }) async {
    final trimmed = passphrase.trim();
    if (trimmed.isEmpty) {
      throw const SyncCryptoException('端到端加密口令不能为空');
    }
    if (iterations < 1000 || iterations > maxPbkdf2Iterations) {
      throw const SyncCryptoException('加密迭代参数超出允许范围');
    }

    final input = plainBytes is Uint8List
        ? plainBytes
        : Uint8List.fromList(plainBytes);
    final salt = randomBytes(_saltLength);
    final nonce = randomBytes(_nonceLength);

    if (kIsWeb) {
      return _encryptCore(
        plainBytes: input,
        passphrase: trimmed,
        gzipCompress: gzipCompress,
        iterations: iterations,
        salt: salt,
        nonce: nonce,
      );
    }
    return Isolate.run(
      () => _encryptCore(
        plainBytes: input,
        passphrase: trimmed,
        gzipCompress: gzipCompress,
        iterations: iterations,
        salt: salt,
        nonce: nonce,
      ),
    );
  }

  static Future<Uint8List> _encryptCore({
    required Uint8List plainBytes,
    required String passphrase,
    required bool gzipCompress,
    required int iterations,
    required Uint8List salt,
    required Uint8List nonce,
  }) async {
    final payload = gzipCompress ? gzip.encode(plainBytes) : plainBytes;
    final secretKey = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      iterations: iterations,
    );

    final box = await _aesGcm.encrypt(
      payload,
      secretKey: secretKey,
      nonce: nonce,
      aad: _buildAad(
        flags: gzipCompress ? _flagGzipped : 0,
        iterations: iterations,
        salt: salt,
      ),
    );

    final out = BytesBuilder(copy: false);
    out.add(_magic);
    out.addByte(_version);
    out.addByte(gzipCompress ? _flagGzipped : 0);
    final iterData = ByteData(4)..setUint32(0, iterations, Endian.big);
    out.add(iterData.buffer.asUint8List());
    out.add(salt);
    out.add(nonce);
    out.add(box.mac.bytes);
    out.add(box.cipherText);
    return out.toBytes();
  }

  /// Decrypts a `DFENC1` envelope using [passphrase].
  ///
  /// Runs in a background isolate on native platforms and enforces strict
  /// iteration and decompressed size caps against tampered envelopes.
  static Future<Uint8List> decryptBytes({
    required List<int> encryptedBytes,
    required String passphrase,
  }) async {
    final trimmed = passphrase.trim();
    if (trimmed.isEmpty) {
      throw const SyncCryptoException(
        '云端数据已加密，请先填写端到端加密口令',
        isWrongPassphrase: true,
      );
    }
    if (!isEncryptedEnvelope(encryptedBytes)) {
      throw const SyncCryptoException('加密数据格式无效或已损坏');
    }

    final version = encryptedBytes[6];
    if (version != _version) {
      throw SyncCryptoException('不支持的加密数据版本：v$version');
    }
    final flags = encryptedBytes[7];
    final iterBytes = Uint8List.fromList(encryptedBytes.sublist(8, 12));
    final iterations = ByteData.sublistView(iterBytes).getUint32(0, Endian.big);
    if (iterations < 1000 || iterations > maxPbkdf2Iterations) {
      throw const SyncCryptoException('加密参数异常，无法解密');
    }

    final input = encryptedBytes is Uint8List
        ? encryptedBytes
        : Uint8List.fromList(encryptedBytes);

    if (kIsWeb) {
      return _decryptCore(
        encryptedBytes: input,
        passphrase: trimmed,
        flags: flags,
        iterations: iterations,
      );
    }
    return Isolate.run(
      () => _decryptCore(
        encryptedBytes: input,
        passphrase: trimmed,
        flags: flags,
        iterations: iterations,
      ),
    );
  }

  static Future<Uint8List> _decryptCore({
    required Uint8List encryptedBytes,
    required String passphrase,
    required int flags,
    required int iterations,
  }) async {
    final salt = encryptedBytes.sublist(12, 28);
    final nonce = encryptedBytes.sublist(28, 40);
    final macBytes = encryptedBytes.sublist(40, 56);
    final cipherText = encryptedBytes.sublist(56);

    final secretKey = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      iterations: iterations,
    );

    List<int> decrypted;
    try {
      decrypted = await _aesGcm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
        secretKey: secretKey,
        aad: _buildAad(flags: flags, iterations: iterations, salt: salt),
      );
    } on SecretBoxAuthenticationError {
      throw const SyncCryptoException(
        '解密失败：端到端加密口令不正确或云端数据已被篡改',
        isWrongPassphrase: true,
      );
    } catch (e) {
      throw SyncCryptoException('解密云端数据失败：$e');
    }

    if ((flags & _flagGzipped) != 0) {
      try {
        return gunzipBounded(decrypted);
      } on SyncCryptoException {
        rethrow;
      } catch (e) {
        throw SyncCryptoException('解压解密后的数据失败：$e');
      }
    }
    return Uint8List.fromList(decrypted);
  }

  /// Compresses raw UTF-8 JSON bytes (plaintext sync) or encrypts them (E2EE).
  static Future<Uint8List> encodePayload({
    required List<int> utf8Bytes,
    required bool encrypt,
    String? passphrase,
    int iterations = defaultPbkdf2Iterations,
  }) async {
    if (encrypt) {
      return encryptBytes(
        plainBytes: utf8Bytes,
        passphrase: passphrase ?? '',
        gzipCompress: true,
        iterations: iterations,
      );
    }
    final input = utf8Bytes is Uint8List
        ? utf8Bytes
        : Uint8List.fromList(utf8Bytes);
    if (!kIsWeb && input.length >= _isolateGzipThresholdBytes) {
      return Isolate.run(() => Uint8List.fromList(gzip.encode(input)));
    }
    return Uint8List.fromList(gzip.encode(input));
  }

  /// Decodes a downloaded payload (either `DFENC1` encrypted or plain gzip/JSON).
  static Future<Uint8List> decodePayload({
    required List<int> wireBytes,
    String? passphrase,
  }) async {
    if (isEncryptedEnvelope(wireBytes)) {
      return decryptBytes(
        encryptedBytes: wireBytes,
        passphrase: passphrase ?? '',
      );
    }
    // Plain gzip magic: 0x1F 0x8B
    if (wireBytes.length >= 2 && wireBytes[0] == 0x1F && wireBytes[1] == 0x8B) {
      final input = wireBytes is Uint8List
          ? wireBytes
          : Uint8List.fromList(wireBytes);
      if (!kIsWeb && input.length >= _isolateGzipThresholdBytes) {
        return Isolate.run(() => gunzipBounded(input));
      }
      return gunzipBounded(input);
    }
    return Uint8List.fromList(wireBytes);
  }

  /// Decompresses gzip bytes while enforcing [maxBytes] to guard against
  /// malformed or malicious gzip bombs.
  static Uint8List gunzipBounded(
    List<int> compressed, {
    int maxBytes = maxDecompressedBytes,
  }) {
    final sink = _BoundedBytesSink(maxBytes);
    final conversion = ZLibDecoder().startChunkedConversion(sink);
    conversion.add(compressed);
    conversion.close();
    return sink.takeBytes();
  }

  static Future<SecretKey> _deriveKey({
    required String passphrase,
    required List<int> salt,
    required int iterations,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(
      password: passphrase,
      nonce: salt,
    );
  }

  static List<int> _buildAad({
    required int flags,
    required int iterations,
    required List<int> salt,
  }) {
    final iterData = ByteData(4)..setUint32(0, iterations, Endian.big);
    return <int>[
      ..._magic,
      _version,
      flags,
      ...iterData.buffer.asUint8List(),
      ...salt,
    ];
  }
}

class _BoundedBytesSink implements Sink<List<int>> {
  _BoundedBytesSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _total = 0;

  @override
  void add(List<int> data) {
    _total += data.length;
    if (_total > maxBytes) {
      throw const SyncCryptoException('云端数据解压后超过大小限制，已中止读取');
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}
