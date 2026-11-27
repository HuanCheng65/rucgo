import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// 校园卡系统（smartcard.ruc.edu.cn）给请求与响应套的那层壳。
///
/// 业务字段一律装在 `{"datajson": "<16 位前缀><base64 密文>"}` 里：GET 放查询串，
/// POST 放 JSON 体，响应也是同一个形状。密文是 AES-128-ECB、PKCS7 填充。
///
/// **这是混淆，不是加密。**密钥就藏在前缀里：发送方随机取 16 个字母数字作密钥
/// `k`，前缀是 `reverse(k[10:] + k[:10])`；接收方把前缀倒过来，再把前 6 位挪到
/// 末尾，就还原出 `k`。服务端回包用的是同一套规则，各自取各自的随机密钥。
/// 算法照抄前端包 `index.<hash>.js` 里的 `aesEncrypt`／`aesDecrypt`／`handleKey`。
class Datajson {
  Datajson([Random? random]) : _random = random ?? Random.secure();

  final Random _random;

  static const _alphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

  /// 把业务字段装进壳里，返回 `datajson` 的值。
  String encode(Map<String, Object?> payload, {String? key}) {
    final k = key ?? _randomKey();
    if (k.length != 16) {
      throw ArgumentError.value(k, 'key', '密钥必须是 16 个字符');
    }
    final prefix = _reverse(k.substring(10) + k.substring(0, 10));
    final cipher = _cipher(k, forEncryption: true)
        .process(Uint8List.fromList(utf8.encode(jsonEncode(payload))));
    return prefix + base64.encode(cipher);
  }

  /// 拆壳，返回里面的 JSON。
  ///
  /// 解不开时直接抛出：密钥规则一旦变了，解出来的是乱码，当成空数据往下传只会
  /// 变成「这个月没有流水」。
  static Object? decode(String datajson) {
    if (datajson.length <= 16) {
      throw FormatException('datajson 只有 ${datajson.length} 个字符，装不下 16 位前缀');
    }
    final reversed = _reverse(datajson.substring(0, 16));
    final k = reversed.substring(6) + reversed.substring(0, 6);
    final plain = _cipher(k, forEncryption: false)
        .process(base64.decode(datajson.substring(16)));
    return jsonDecode(utf8.decode(plain));
  }

  String _randomKey() => String.fromCharCodes([
        for (var i = 0; i < 16; i++)
          _alphabet.codeUnitAt(_random.nextInt(_alphabet.length)),
      ]);

  static String _reverse(String s) => String.fromCharCodes(s.codeUnits.reversed);

  static PaddedBlockCipher _cipher(String key, {required bool forEncryption}) =>
      PaddedBlockCipherImpl(PKCS7Padding(), ECBBlockCipher(AESEngine()))
        ..init(
          forEncryption,
          PaddedBlockCipherParameters<KeyParameter, Null>(
            KeyParameter(Uint8List.fromList(utf8.encode(key))),
            null,
          ),
        );
}
