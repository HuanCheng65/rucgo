/// 用工具对用户说话：模型直接写的字用户看不到，用 `tell_user` 发出的才是一条消息，用 `react` 给用户的
/// 消息加一个表情。这里只管从调用的参数里读出说了什么，工具本身见 `tools/tell_user.dart`。
///
/// 参数还没写完也读得出来：消息边写边显示。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;

const tellUserName = 'tell_user';
const reactName = 'react';

/// 一条消息下面至多几个按钮。
const maxTellOptions = 3;

/// 是不是对用户说话的工具。它们的调用不算过程里的一步。
bool isSpeech(String tool) => tool == tellUserName || tool == reactName;

/// 对用户说的一条。
@immutable
class SaidMessage {
  const SaidMessage(this.text, {this.options = const [], this.open = false});

  final String text;

  /// 用户可能的回答，显示成按钮。
  final List<String> options;

  /// 还没写完。
  final bool open;

  Map<String, Object?> toJson() => {'text': text, if (options.isNotEmpty) 'options': options};

  factory SaidMessage.fromJson(Map<String, dynamic> json) =>
      SaidMessage(json['text'] as String, options: (json['options'] as List?)?.cast<String>() ?? const []);

  /// 读一次 `tell_user` 的参数。[open] 是还在写：按钮等写完再出来。没有字的为空。
  static SaidMessage? read(String arguments, {bool open = false}) {
    if (open) {
      final text = partialString(arguments, 'message')?.trimLeft() ?? '';
      return text.isEmpty ? null : SaidMessage(text, open: true);
    }
    return switch (_decode(arguments)) {
      {'message': final String text} && final args when text.trim().isNotEmpty =>
        SaidMessage(text.trim(), options: readOptions(args['options'])),
      _ => null,
    };
  }

  static List<String> readOptions(Object? options) => [
        if (options is List)
          for (final o in options)
            if (o is String && o.trim().isNotEmpty) o.trim(),
      ].take(maxTellOptions).toList();
}

/// 几条连成一份文字：记录、搜索、通知用。
String joinSaid(Iterable<SaidMessage> messages) => messages.map((m) => m.text).join('\n\n');

/// 一次 `react` 加的表情，读不出来为空。
String? readReaction(String arguments) => switch (_decode(arguments)) {
      {'emoji': final String emoji} => emoji.trim(),
      _ => null,
    };

Map<String, dynamic>? _decode(String arguments) {
  try {
    return switch (jsonDecode(arguments)) { final Map<String, dynamic> m => m, _ => null };
  } on FormatException {
    return null;
  }
}

/// 从没写完的 JSON 对象里读最外层 [key] 的字符串，写到哪读到哪；还没写到它为空。半个转义字符先不读。
String? partialString(String json, String key) {
  var i = json.indexOf('{') + 1;
  if (i == 0) return null;
  var depth = 0;
  String? name;
  while (i < json.length) {
    final c = json[i];
    if (c == '"') {
      final (:text, :end) = _string(json, i + 1);
      if (depth == 0 && name == key) return text;
      if (end == null) return null;
      i = end;
      if (depth == 0) name = name == null ? text : null;
      continue;
    }
    if (c == '{' || c == '[') depth++;
    if (c == '}' || c == ']') depth--;
    if (c == ',' && depth == 0) name = null;
    i++;
  }
  return null;
}

/// 从 [from]（开头引号之后）读一个字符串。[end] 是结尾引号之后的位置，没写完为空。
({String text, int? end}) _string(String json, int from) {
  final out = StringBuffer();
  var i = from;
  while (i < json.length) {
    final c = json[i];
    if (c == '"') return (text: '$out', end: i + 1);
    if (c != r'\') {
      out.write(c);
      i++;
      continue;
    }
    if (i + 1 >= json.length) break;
    final escape = json[i + 1];
    if (escape == 'u') {
      final code = i + 6 > json.length ? null : int.tryParse(json.substring(i + 2, i + 6), radix: 16);
      if (code == null) break;
      // 一个表情写成两半的，等后一半到了一起读。
      if (code >= 0xD800 && code < 0xDC00) {
        final low = i + 12 > json.length ? null : int.tryParse(json.substring(i + 8, i + 12), radix: 16);
        if (low == null) break;
        out.write(String.fromCharCodes([code, low]));
        i += 12;
        continue;
      }
      out.writeCharCode(code);
      i += 6;
      continue;
    }
    out.write(switch (escape) { 'n' => '\n', 't' => '\t', 'r' => '\r', 'b' => '\b', 'f' => '\f', _ => escape });
    i += 2;
  }
  return (text: '$out', end: null);
}
