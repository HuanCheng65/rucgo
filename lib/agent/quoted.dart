import 'package:flutter/foundation.dart' show immutable;

/// 用户这句话回复的是对话里的哪一条。
@immutable
class QuotedMessage {
  const QuotedMessage(this.text, {this.name, this.agent});

  /// 那一条的原文。只有文件的写文件名。
  final String text;

  /// 那一条说的是单独办的哪件事：名字，与接着找它时写的编号。
  final String? name;
  final String? agent;

  /// 写给模型的样子。
  String get block => '<replying_to${_attribute('agent', agent)}${_attribute('name', name)}>\n$text\n</replying_to>';

  static String _attribute(String key, String? value) =>
      value == null ? '' : ' $key="${value.replaceAll('"', '').replaceAll('\n', ' ')}"';

  Map<String, Object?> toJson() => {'text': text, 'name': ?name, 'agent': ?agent};

  static QuotedMessage? fromJson(Object? json) => switch (json) {
        {'text': final String text} => QuotedMessage(text, name: json['name'] as String?, agent: json['agent'] as String?),
        _ => null,
      };
}
