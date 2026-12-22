/// GB18030 解码（GBK、GB2312 是它的子集），照 WHATWG Encoding 标准的 gb18030 解码器写。
///
/// 学校的老系统还有 GBK 编码的页面，迷你应用的 `new TextDecoder('gbk')` 用这个。
library;

import 'gb18030_table.dart';

/// 一次解码的结果：文字，以及 [bytes] 末尾没解完、要留到下一段的字节数（只在流式时非 0）。
typedef Gb18030Decoded = ({String text, int pending});

/// 解码 [bytes]。[stream] 为 true 时末尾不完整的字节留着（见 [Gb18030Decoded.pending]），
/// 否则当作错误。[fatal] 为 true 时遇到错误抛 [FormatException]，否则换成 U+FFFD。
Gb18030Decoded decodeGb18030(List<int> bytes, {bool stream = false, bool fatal = false}) {
  final out = StringBuffer();
  var i = 0;

  void error(int at) {
    if (fatal) throw FormatException('不是合法的 GB18030 编码', bytes, at);
    out.writeCharCode(0xFFFD);
  }

  while (i < bytes.length) {
    final b = bytes[i];
    if (b < 0x80) {
      out.writeCharCode(b);
      i++;
      continue;
    }
    if (b == 0x80) {
      out.writeCharCode(0x20AC);
      i++;
      continue;
    }
    if (b == 0xFF) {
      error(i);
      i++;
      continue;
    }
    // 领头字节 0x81–0xFE。
    if (i + 1 >= bytes.length) {
      if (stream) return (text: out.toString(), pending: bytes.length - i);
      error(i);
      i++;
      continue;
    }
    final b2 = bytes[i + 1];
    if (b2 >= 0x30 && b2 <= 0x39) {
      // 四字节。
      if (i + 2 >= bytes.length) {
        if (stream) return (text: out.toString(), pending: bytes.length - i);
        error(i);
        i = bytes.length;
        continue;
      }
      final b3 = bytes[i + 2];
      if (b3 < 0x81 || b3 > 0xFE) {
        // 标准：报错，第二、三字节重新当开头处理。
        error(i);
        i++;
        continue;
      }
      if (i + 3 >= bytes.length) {
        if (stream) return (text: out.toString(), pending: bytes.length - i);
        error(i);
        i = bytes.length;
        continue;
      }
      final b4 = bytes[i + 3];
      if (b4 < 0x30 || b4 > 0x39) {
        error(i);
        i++;
        continue;
      }
      final pointer = (((b - 0x81) * 10 + (b2 - 0x30)) * 126 + (b3 - 0x81)) * 10 + (b4 - 0x30);
      final cp = _rangesCodePoint(pointer);
      if (cp == null) {
        error(i);
      } else {
        out.writeCharCode(cp);
      }
      i += 4;
      continue;
    }
    // 两字节。
    final offset = b2 < 0x7F ? 0x40 : 0x41;
    if ((b2 >= 0x40 && b2 <= 0x7E) || (b2 >= 0x80 && b2 <= 0xFE)) {
      final cp = gb18030Index.codeUnitAt((b - 0x81) * 190 + (b2 - offset));
      if (cp != 0xFFFD) {
        out.writeCharCode(cp);
        i += 2;
        continue;
      }
    }
    // 标准：第二字节是 ASCII 时它自己留下来重新处理。
    error(i);
    i += b2 < 0x80 ? 1 : 2;
  }
  return (text: out.toString(), pending: 0);
}

int? _rangesCodePoint(int pointer) {
  if ((pointer > 39419 && pointer < 189000) || pointer > 1237575) return null;
  if (pointer >= 189000) return 0x10000 + pointer - 189000;
  // 最后一个起点不大于 pointer 的区间。
  var lo = 0, hi = gb18030Ranges.length ~/ 2 - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) ~/ 2;
    if (gb18030Ranges[mid * 2] <= pointer) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return gb18030Ranges[lo * 2 + 1] + pointer - gb18030Ranges[lo * 2];
}
