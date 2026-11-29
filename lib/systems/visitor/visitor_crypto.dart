/// 人大通的字段加密，照网页的做法：每张表单现造一把 AES 钥匙，访客的手机号、证件号
/// 用它加密；钥匙本身用服务端给的 RSA 公钥加密后随表单一起发。
///
/// 网页里是 JSEncrypt（RSA PKCS#1 v1.5）与 CryptoJS（AES-128-CBC、PKCS7，密文转
/// 十六进制）。钥匙与向量都是 16 个 [a-z0-9] 字符，按 UTF-8 直接当字节用。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

class VisitorCipher {
  VisitorCipher._(this.key, this.iv, this._publicKey, this._random);

  /// [publicKey] 是 `getPublicKey` 回的 base64（X.509 SubjectPublicKeyInfo）。
  factory VisitorCipher(String publicKey, {Random? random}) {
    final r = random ?? Random.secure();
    return VisitorCipher._(_token(r), _token(r), _parse(publicKey), r);
  }

  /// 明文的钥匙与向量。解历史访客的回包也用它们。
  final String key;
  final String iv;

  final RSAPublicKey _publicKey;
  final Random _random;

  static const _alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

  static String _token(Random r) =>
      String.fromCharCodes([for (var i = 0; i < 16; i++) _alphabet.codeUnitAt(r.nextInt(_alphabet.length))]);

  /// RSA 加密后的钥匙，表单里的 `aesKey`。
  String get encryptedKey => _rsa(key);

  /// RSA 加密后的向量，表单里的 `aesIv`。
  String get encryptedIv => _rsa(iv);

  String _rsa(String plain) {
    final engine = PKCS1Encoding(RSAEngine())
      ..init(
        true,
        ParametersWithRandom(
          PublicKeyParameter<RSAPublicKey>(_publicKey),
          _seeded(),
        ),
      );
    return base64Encode(engine.process(Uint8List.fromList(utf8.encode(plain))));
  }

  SecureRandom _seeded() => FortunaRandom()
    ..seed(KeyParameter(Uint8List.fromList([for (var i = 0; i < 32; i++) _random.nextInt(256)])));

  PaddedBlockCipher _aes({required bool forEncryption}) =>
      PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))
        ..init(
          forEncryption,
          PaddedBlockCipherParameters<ParametersWithIV<KeyParameter>, Null>(
            ParametersWithIV(
              KeyParameter(Uint8List.fromList(utf8.encode(key))),
              Uint8List.fromList(utf8.encode(iv)),
            ),
            null,
          ),
        );

  /// 加密一个字段，十六进制小写。
  String encrypt(String plain) {
    final out = _aes(forEncryption: true).process(Uint8List.fromList(utf8.encode(plain)));
    return [for (final b in out) b.toRadixString(16).padLeft(2, '0')].join();
  }

  /// 解开服务端用同一把钥匙加密的字段（历史访客的手机号、证件号）。
  String decrypt(String hex) {
    if (hex.length.isOdd) throw FormatException('密文长度是奇数：${hex.length}');
    final bytes = Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
    ]);
    return utf8.decode(_aes(forEncryption: false).process(bytes));
  }

  static RSAPublicKey _parse(String base64Key) {
    final spki = ASN1Parser(base64Decode(base64Key)).nextObject() as ASN1Sequence;
    final bits = spki.elements![1] as ASN1BitString;
    final rsa = ASN1Parser(Uint8List.fromList(bits.stringValues!)).nextObject() as ASN1Sequence;
    final modulus = (rsa.elements![0] as ASN1Integer).integer!;
    final exponent = (rsa.elements![1] as ASN1Integer).integer!;
    return RSAPublicKey(modulus, exponent);
  }
}
