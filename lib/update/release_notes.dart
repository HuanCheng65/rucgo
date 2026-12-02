import 'package:flutter/foundation.dart';

/// 分组的更新说明：几组，每组几条，每条一个短标题加一句说明。
///
/// 写在 `docs/release-notes/<版本名>.md` 里，只认三种行（空行与别的行都跳过）：
///
/// ```markdown
/// ## 分组名
/// - **要点** 一句说明
/// - 不带要点的一句话
/// ```
///
/// 发布时 `tool/publish_update.sh` 把它转成 `latest.json` 的 `sections`；应用也把这份
/// 文件打进包里，关于页的「本次更新」读的就是它。
@immutable
class ReleaseNoteSection {
  const ReleaseNoteSection({required this.title, required this.items});

  final String title;
  final List<ReleaseNoteItem> items;

  /// 读 `latest.json` 的 `sections`。格式不对就当没有（返回 null），退回逐行的
  /// `notes`：排版多一层少一层，不值得挡住更新。
  static List<ReleaseNoteSection>? fromJson(Object? raw) {
    try {
      return _fromJson(raw);
    } on _Malformed {
      return null;
    }
  }

  static List<ReleaseNoteSection>? _fromJson(Object? raw) {
    if (raw is! List<Object?>) return null;
    final sections = <ReleaseNoteSection>[];
    for (final section in raw) {
      if (section is! Map<String, Object?>) return null;
      final title = section['title'];
      final items = section['items'];
      if (title is! String || items is! List<Object?>) return null;
      final parsed = <ReleaseNoteItem>[];
      for (final item in items) {
        if (item is! Map<String, Object?>) return null;
        final itemTitle = item['title'];
        final body = item['body'];
        if (body is! String) return null;
        final String? heading = switch (itemTitle) {
          null => null,
          final String s when s.trim().isEmpty => null,
          final String s => s,
          _ => throw const _Malformed(),
        };
        parsed.add(ReleaseNoteItem(title: heading, body: body));
      }
      if (parsed.isNotEmpty) sections.add(ReleaseNoteSection(title: title, items: parsed));
    }
    return sections.isEmpty ? null : sections;
  }

  /// 读 `docs/release-notes/<版本名>.md`。一组也没读出来时是空表。
  static List<ReleaseNoteSection> parseMarkdown(String source) {
    final sections = <ReleaseNoteSection>[];
    String? title;
    var items = <ReleaseNoteItem>[];
    void flush() {
      if (title != null && items.isNotEmpty) {
        sections.add(ReleaseNoteSection(title: title, items: items));
      }
      items = [];
    }

    for (final raw in source.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('## ')) {
        flush();
        title = line.substring(3).trim();
      } else if (line.startsWith('- ') && title != null) {
        final rest = line.substring(2).trim();
        final bold = _bold.firstMatch(rest);
        if (bold != null) {
          final body = rest.substring(bold.end).trim();
          items.add(ReleaseNoteItem(title: bold.group(1)!.trim(), body: body));
        } else if (rest.isNotEmpty) {
          items.add(ReleaseNoteItem(body: rest));
        }
      }
    }
    flush();
    return sections;
  }

  static final _bold = RegExp(r'^\*\*(.+?)\*\*');
}

class _Malformed implements Exception {
  const _Malformed();
}

@immutable
class ReleaseNoteItem {
  const ReleaseNoteItem({this.title, required this.body});

  /// 短标题（「代办更多事项」）；只有一句话的条目没有。
  final String? title;
  final String body;
}

/// 打进包里的那份说明的路径。版本名去掉 `+提交号`。
String releaseNotesAsset(String version) => 'docs/release-notes/${version.split('+').first}.md';
