/// 一段文字里要收成卡片的长内容：给用户的回答、单独办的事交来的结果，认法一样。
library;

/// 单独一行、整行加粗的标题，或 Markdown 的标题。
final _title = RegExp(r'^\s*(?:\*\*([^*\n]+)\*\*|#{1,3}\s+(\S[^\n]*?))\s*$');

/// 一段回答分成两截：[lead] 留在气泡里，[body] 是要收成卡片的长内容，标题单独拿出来。
typedef LongAnswer = ({String lead, String title, String body});

/// [text] 里要收成卡片的长内容；没有的为空。说明要求长内容的第一行单独写标题（`chat_style`），从那一行起
/// 都是。没写标题的多长都留在气泡里：收起来看不出是什么。
LongAnswer? longAnswer(String text) {
  final lines = text.split('\n');
  for (final (i, line) in lines.indexed) {
    final match = _title.firstMatch(line);
    if (match == null) continue;
    final body = lines.skip(i + 1).join('\n').trim();
    if (body.isEmpty) return null;
    return (lead: lines.take(i).join('\n').trim(), title: (match[1] ?? match[2]!).trim(), body: body);
  }
  return null;
}

/// 标题、列表、表格、引用、代码、分隔线开头的，都不是一段话。
final _marked = RegExp(r'^\s*(?:#|[-*+]\s|\d+[.、)]\s?|\||>|```|---)');

/// 全文另放在卡片里时，气泡与通知里写的那几句：标题前面的话，或正文的第一段。没有长内容的是原文。
String briefOf(String text) {
  final long = longAnswer(text);
  if (long == null) return text;
  if (long.lead.isNotEmpty) return long.lead;
  final first = long.body.split(RegExp(r'\n\s*\n')).first.trim();
  return _marked.hasMatch(first) || _title.hasMatch(first) ? long.title : first.replaceAll('**', '');
}
