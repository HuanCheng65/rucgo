/// 助手回答里认的 Markdown：标题、列表、表格、引用、代码、分隔线，加粗与链接，外加来源标注（`[n_3]`，
/// 见 citations.dart）。别的按原样的文字排。
///
/// 只用 `markdown` 包的解析器，排版自己做：回答要按词淡入（见 streaming_text.dart），
/// 淡入按「排出来的文字」里的位置算，所以要能拿到每一块、每一段的纯文字。现成的
/// 渲染包把每块排成各自的控件、样式各自定，接不上这一套。
library;

import 'package:markdown/markdown.dart' as md;

import '../../agent/citations.dart';
import '../../agent/views.dart' show TextSegment, splitAnswer;

/// 一段同样式的文字，或一处来源标注。
class AnswerRun {
  const AnswerRun(this.text, {this.bold = false, this.code = false, this.link, this.cite});

  /// 一处来源标注：[cite] 是编号，文字固定是 [citeText]。
  const AnswerRun.cite(String ref, {bool bold = false}) : this(citeText, bold: bold, cite: ref);

  /// 标注在排出来的文字里占的两个字：一个不让折行的连接符（角标与前一个字粘在一起，
  /// 不会单独掉到下一行），一个占位符（角标本身）。
  static const citeText = '\u2060\uFFFC';

  final String text;
  final bool bold;

  /// 行内代码，用等宽字。
  final bool code;

  /// 链接地址；只认 http、https，别的写法当普通文字。
  final Uri? link;

  /// 来源标注的编号，如 n_3。不是标注的为空。
  final String? cite;
}

/// 一块是什么。[AnswerBlock.level]、[AnswerBlock.table] 只有对应的那种才有。
enum AnswerBlockKind { text, heading, code, table, rule }

/// 回答里的一块：一段话、列表的一项（以及项里接着的段落）、标题、表格、代码或分隔线。
class AnswerBlock {
  const AnswerBlock(
    this.runs, {
    this.kind = AnswerBlockKind.text,
    this.marker,
    this.indent = 0,
    this.quoted = false,
    this.level = 0,
    this.table,
  });

  AnswerBlock.table(AnswerTable table, {int indent = 0, bool quoted = false})
      : this([for (final row in table.rows) for (final cell in row) ...cell],
            kind: AnswerBlockKind.table, table: table, indent: indent, quoted: quoted);

  final AnswerBlockKind kind;

  /// 排出来的字。表格的是各格依次接起来。
  final List<AnswerRun> runs;

  /// 列表项的记号（「•」「1.」）；段落与项里接着的段落为 null。
  final String? marker;

  /// 缩进几级：顶层的段落与列表项为 0；项里接着的段落、嵌套的列表比项多 1。
  /// 带记号的块，字排在记号之后，与下一级的缩进对齐。
  final int indent;

  /// 在引用里。
  final bool quoted;

  /// 标题是第几级，从 1 起。
  final int level;

  final AnswerTable? table;

  String get text => runs.map((r) => r.text).join();

  /// 不带来源标注的字，表格一行一行、格子之间用 [cell] 隔开。
  String plain({String cell = '\t'}) {
    String words(List<AnswerRun> runs) => runs.where((r) => r.cite == null).map((r) => r.text).join();
    final table = this.table;
    if (table == null) return words(runs);
    final columns = table.columns((_) => false);
    return [
      for (final row in table.rows) [for (final i in columns) words(row[i])].join(cell),
    ].join('\n');
  }
}

/// 一张表。第一行是表头，每行的格数相同。
class AnswerTable {
  const AnswerTable(this.rows);

  final List<List<List<AnswerRun>>> rows;

  /// 要画的几列。整列只有来源标注、又一个都画不出来（[cited] 为假）的不画：剩下的只是一个空列。
  List<int> columns(bool Function(String ref) cited) => [
        for (var i = 0; i < rows.first.length; i++)
          if (!rows.skip(1).any((row) => row[i].any((r) => r.cite != null)) ||
              rows.skip(1).any((row) => row[i].any((r) => r.cite == null ? r.text.trim().isNotEmpty : cited(r.cite!))))
            i,
      ];
}

/// 把回答解析成一块块。[streaming] 为真时先把末尾没写完的标记收拾好（见
/// [settleTail]），让排出来的文字只往后长、不回头变。
List<AnswerBlock> parseAnswer(String text, {bool streaming = false}) {
  final source = normalizeCites(streaming ? settleTail(text) : text);
  final document = md.Document(
    blockSyntaxes: const [
      md.EmptyBlockSyntax(),
      md.FencedCodeBlockSyntax(),
      md.HeaderSyntax(),
      md.BlockquoteSyntax(),
      md.HorizontalRuleSyntax(),
      md.UnorderedListSyntax(),
      md.OrderedListSyntax(),
      md.TableSyntax(),
      md.ParagraphSyntax(),
    ],
    inlineSyntaxes: [md.EscapeSyntax(), md.CodeSyntax(), _CiteSyntax(), md.EmphasisSyntax.asterisk(), md.LinkSyntax()],
    withDefaultBlockSyntaxes: false,
    withDefaultInlineSyntaxes: false,
    encodeHtml: false,
  );
  final out = <AnswerBlock>[];
  _blocks(document.parse(source), 0, out);
  return out;
}

/// 去掉标记与来源标注以后的文字，照原来分行：复制、引用时用。
String answerText(String text) => [
      for (final b in parseAnswer(text))
        if (b.kind != AnswerBlockKind.rule) [?b.marker, b.plain()].join(' '),
    ].join('\n');

/// 排成一行、去掉标记的样子，给只占一两行的地方用。
String plainAnswer(String text) => [
      for (final b in parseAnswer(text))
        if (b.kind != AnswerBlockKind.rule) b.plain(cell: ' ').replaceAll('\n', ' '),
    ].join(' ');

/// 自成一块的标签。
const _blockTags = {'p', 'ul', 'ol', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'pre', 'table', 'blockquote', 'hr'};

void _blocks(List<md.Node> nodes, int indent, List<AnswerBlock> out, {bool quoted = false}) {
  for (final node in nodes) {
    switch (node) {
      case md.Element(tag: 'ul' || 'ol'):
        final ordered = node.tag == 'ol';
        final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
        for (final (i, item) in (node.children ?? const <md.Node>[]).indexed) {
          final before = out.length;
          _item(item is md.Element ? item.children ?? const [] : [item], indent + 1, out, quoted: quoted);
          final marker = ordered ? '${start + i}.' : '•';
          // 项的第一块带记号；空着的项（「- 」后面还没有字）也占一行。
          if (out.length > before &&
              out[before].kind == AnswerBlockKind.text &&
              out[before].marker == null &&
              out[before].indent == indent + 1) {
            out[before] = AnswerBlock(out[before].runs, marker: marker, indent: indent, quoted: quoted);
          } else {
            out.insert(before, AnswerBlock(const [], marker: marker, indent: indent, quoted: quoted));
          }
        }
      case md.Element(tag: 'p'):
        out.add(AnswerBlock(_runs(node.children ?? const []), indent: indent, quoted: quoted));
      case md.Element(tag: 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6'):
        final runs = _runs(node.children ?? const []);
        if (runs.isEmpty) continue;
        out.add(AnswerBlock(runs,
            kind: AnswerBlockKind.heading, level: int.parse(node.tag.substring(1)), indent: indent, quoted: quoted));
      case md.Element(tag: 'pre'):
        final code = node.textContent.trimRight();
        if (code.isEmpty) continue;
        out.add(AnswerBlock([AnswerRun(code, code: true)], kind: AnswerBlockKind.code, indent: indent, quoted: quoted));
      case md.Element(tag: 'table'):
        out.add(AnswerBlock.table(_table(node), indent: indent, quoted: quoted));
      case md.Element(tag: 'hr'):
        out.add(AnswerBlock(const [], kind: AnswerBlockKind.rule, indent: indent, quoted: quoted));
      case md.Element(tag: 'blockquote'):
        _blocks(node.children ?? const [], indent, out, quoted: true);
      default:
        out.add(AnswerBlock(_runs([node]), indent: indent, quoted: quoted));
    }
  }
}

/// 一个列表项里的东西：紧凑列表的项直接是行内内容，松散的是段落，中间可能夹着
/// 嵌套的列表。
void _item(List<md.Node> children, int indent, List<AnswerBlock> out, {required bool quoted}) {
  var inline = <md.Node>[];
  void flush() {
    if (inline.isEmpty) return;
    out.add(AnswerBlock(_runs(inline), indent: indent, quoted: quoted));
    inline = [];
  }

  for (final child in children) {
    if (child is md.Element && _blockTags.contains(child.tag)) {
      flush();
      _blocks([child], indent, out, quoted: quoted);
    } else {
      inline.add(child);
    }
  }
  flush();
}

AnswerTable _table(md.Element table) => AnswerTable([
      for (final part in table.children ?? const <md.Node>[])
        if (part is md.Element)
          for (final row in part.children ?? const <md.Node>[])
            if (row is md.Element)
              [
                for (final cell in row.children ?? const <md.Node>[])
                  _runs(cell is md.Element ? cell.children ?? const [] : [cell]),
              ],
    ]);

List<AnswerRun> _runs(List<md.Node> nodes) {
  final out = <AnswerRun>[];
  void walk(md.Node node, bool bold, Uri? link) {
    switch (node) {
      case md.Text(:final text):
        if (text.isEmpty) return;
        final last = out.lastOrNull;
        if (last != null && last.cite == null && !last.code && last.bold == bold && last.link == link) {
          out[out.length - 1] = AnswerRun(last.text + text, bold: bold, link: link);
        } else {
          out.add(AnswerRun(text, bold: bold, link: link));
        }
      case md.Element(tag: 'cite'):
        // 标注前面的空格去掉：角标贴着句末的字。
        if (out.lastOrNull case final AnswerRun last when last.cite == null && last.text.endsWith(' ')) {
          final trimmed = last.text.trimRight();
          if (trimmed.isEmpty) {
            out.removeLast();
          } else {
            out[out.length - 1] = AnswerRun(trimmed, bold: last.bold, link: last.link);
          }
        }
        for (final ref in (node.attributes['refs'] ?? '').split(' ')) {
          if (ref.isNotEmpty) out.add(AnswerRun.cite(ref, bold: bold));
        }
      case md.Element(tag: 'code'):
        if (node.textContent.isNotEmpty) out.add(AnswerRun(node.textContent, bold: bold, code: true, link: link));
      case md.Element(tag: 'strong'):
        for (final c in node.children ?? const <md.Node>[]) {
          walk(c, true, link);
        }
      case md.Element(tag: 'a'):
        final url = Uri.tryParse(node.attributes['href'] ?? '');
        final web = url != null && (url.scheme == 'http' || url.scheme == 'https') && url.host.isNotEmpty;
        for (final c in node.children ?? const <md.Node>[]) {
          walk(c, bold, web ? url : link);
        }
      case md.Element():
        // 斜体等没开放的，照文字排。
        for (final c in node.children ?? const <md.Node>[]) {
          walk(c, bold, link);
        }
      default:
        walk(md.Text(node.textContent), bold, link);
    }
  }

  for (final n in nodes) {
    walk(n, false, null);
  }
  return out;
}

/// 来源标注 `[n_3]`，见 citations.dart。
class _CiteSyntax extends md.InlineSyntax {
  _CiteSyntax() : super(citeMark.pattern);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.empty('cite')..attributes['refs'] = refsOf(match as RegExpMatch).join(' '));
    return true;
  }
}

/// 写了一半的来源标注（「[n_」「[n_3, l」「【n」）。
final _partialCite = RegExp(r'(?:\[\^?|【)\s*(?:[a-z]{1,3}(?:_\d*)?(?:\s*[,，、;；]\s*(?:[a-z]{1,3}(?:_\d*)?)?)*)?$');

/// 写了一半的裸编号：表格最后一格里的「n_12」，或括号里的「（n_12」。写完了是角标。
final _partialBareCite = RegExp(r'(?<=\|[ \t]*)[nlf](?:_[\d_nlf \t,，、;；/]*)?$|(?<!\])[（(]\s*(?:[nlf](?:_[\d_nlf \t,，、;；/]*)?)?$');

/// 只有记号的一行：列表记号或它的开头，标题、引用、分隔线、代码围栏的开头。
final _onlyMark = RegExp(r'^[ \t]*(?:[-*+]|\d{1,9}[.)]?|#{1,6}|>|[-*_][-*_ \t]+|`{1,3}\w*)?[ \t]*$');

final _fence = RegExp(r'^[ \t]*```', multiLine: true);

/// 流式途中末尾没写完的标记，照写完的样子先排：
///
/// - 最后一行只有记号（「-」「1.」「##」「>」）或记号的开头（「1」）的，先不排：它可能
///   是一项的开头，也可能不是，排早了下一刻就要改；
/// - 刚开头的表格先不排（见 [_withoutOpenTable]）；
/// - 结尾的一串「*」「`」先不排：可能是加粗、代码的开头或结尾；
/// - 写了一半的来源标注（「[n_」）先不排：写完了是一个角标，先露出的字会变没；
/// - 写了一半的链接（「[文字」「[文字]」「[文字](网址」）先只排「文字」，链接写完了
///   文字不变，只是变成可点；末尾写完的标注（「[n_3]」）照角标排；
/// - 没配对的「**」「`」在末尾补上另一半：加粗的字一出来就是粗的，不会先露出星号再
///   变粗。
String settleTail(String text) {
  var s = text;
  final lineStart = s.lastIndexOf('\n') + 1;
  if (_onlyMark.hasMatch(s.substring(lineStart))) s = s.substring(0, lineStart);
  // 还在代码块里：里面的星号、方括号都是代码。
  if (_fence.allMatches(s).length.isOdd) return s;
  s = _withoutOpenTable(s);
  s = s.replaceFirst(RegExp(r'[*`]+$'), '');

  // 只看最后一块：空行之后，或最后一个列表项、标题、表格的一行开头之后。加粗与链接都不跨块。
  final block = RegExp(r'\n[ \t]*\n|\n[ \t]*(?:(?:[-*+]|\d{1,9}[.)]|#{1,6})[ \t]|\|)');
  final from = block.allMatches(s).lastOrNull?.end ?? 0;
  var tail = s.substring(from);

  if (_partialCite.firstMatch(tail) case final m?) tail = tail.substring(0, m.start);
  // 表格的一行从「|」后面切开，带上它才认得出是格子。
  final row = from > 0 && s[from - 1] == '|' ? '|' : '';
  if (_partialBareCite.firstMatch('$row$tail') case final m?) tail = tail.substring(0, m.start - row.length);

  final open = tail.lastIndexOf('[');
  if (citeMark.allMatches(tail).lastOrNull?.end == tail.length) {
    // 末尾刚好是写完的标注：照标注排，不当链接的开头。
  } else if (open >= 0 && !tail.substring(open).contains(']')) {
    tail = tail.substring(0, open) + tail.substring(open + 1);
  } else if (RegExp(r'\[([^\[\]]*)\](\([^)]*)?$').firstMatch(tail) case final m?) {
    tail = tail.substring(0, m.start) + m[1]!;
  }

  for (final mark in const ['`', '**']) {
    if (mark.allMatches(tail).length.isOdd) {
      final trimmed = tail.trimRight();
      tail = '$trimmed$mark${tail.substring(trimmed.length)}';
    }
  }
  return s.substring(0, from) + tail;
}

/// 末尾的表格还没写完第一行内容的，先不排：分隔行写完才知道是表格，第一行内容写完才知道有没有
/// 只放来源的列。已经排出来的表格，刚写下「|」的新一行也先不排。
String _withoutOpenTable(String s) {
  final lines = s.split('\n');
  var end = lines.length;
  while (end > 0 && lines[end - 1].trim().isEmpty) {
    end--;
  }
  var start = end;
  while (start > 0 && lines[start - 1].trimLeft().startsWith('|')) {
    start--;
  }
  final rows = end - start;
  // 后面空了一行：写完了。
  if (rows == 0 || lines.length - end > 1) return s;
  final closed = lines.length > end;
  final table = rows == 1 || RegExp(r'^[ \t|:-]*$').hasMatch(lines[start + 1]);
  if (!table) return s;
  if (rows < 3 || rows == 3 && !closed) return lines.take(start).map((l) => '$l\n').join();
  if (!closed && lines[end - 1].trim() == '|') return lines.take(end - 1).map((l) => '$l\n').join();
  return s;
}

/// 整篇回答或文档去掉标签与标记，只留文字。
String plainText(String body) => answerText([
      for (final part in splitAnswer(body))
        if (part case TextSegment(:final text)) text,
    ].join('\n'));
