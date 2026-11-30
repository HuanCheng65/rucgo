/// 回答末尾的「接着问」建议。
///
/// 模型在回答正文之后另起一行写 `<suggestions>["换一个时段","约后天的"]</suggestions>`
/// （写法见系统提示）。历史里照原样留着这一段，发回模型时一字不差；界面上从正文里
/// 拿掉，放到输入框上方做成一排可点的建议。
library;

import 'dart:convert';

const _open = '<suggestions>';
const _close = '</suggestions>';

/// 最多显示几条建议。
const maxSuggestions = 2;

/// 流式显示时正文该显示到哪：建议那一段一出现就截掉，连它刚吐出半个开头（`<sugg`）
/// 也先不显示，免得闪一下尖括号。
String visibleAnswer(String text) {
  final at = text.indexOf(_open);
  if (at >= 0) return text.substring(0, at);
  for (var k = _open.length - 1; k > 0; k--) {
    if (text.length >= k && _open.startsWith(text.substring(text.length - k))) {
      return text.substring(0, text.length - k);
    }
  }
  return text;
}

/// 把答完的回答拆成正文与建议。
///
/// 模型没写建议，或者写的不是一个字符串数组，就没有建议：界面上那一排本来就是可有
/// 可无的，认不出来不该挡住回答。正文照样截到建议开头为止。
({String text, List<String> suggestions}) splitSuggestions(String text) {
  final at = text.indexOf(_open);
  if (at < 0) return (text: text, suggestions: const []);
  final body = text.substring(0, at);
  final end = text.indexOf(_close, at);
  final raw = text.substring(at + _open.length, end < 0 ? text.length : end).trim();
  List<String> suggestions;
  try {
    final json = jsonDecode(raw);
    suggestions = json is List
        ? [
            for (final s in json)
              if (s is String && s.trim().isNotEmpty) s.trim(),
          ].take(maxSuggestions).toList()
        : const [];
  } on FormatException {
    suggestions = const [];
  }
  return (text: body, suggestions: suggestions);
}
