/// 助手回答里认的 Markdown：加粗、列表、链接，外加来源标注（`[n_3]`，见
/// citations.dart），别的（标题、表格、代码、引用、斜体）都按原样的文字排。
///
/// 只用 `markdown` 包的解析器，排版自己做：回答要按词淡入（见 streaming_text.dart），
/// 淡入按「排出来的文字」里的位置算，所以要能拿到每一块、每一段的纯文字。现成的
/// 渲染包把每块排成各自的控件、样式各自定，接不上这一套。
library;

import 'package:markdown/markdown.dart' as md;

import '../../agent/citations.dart';

/// 一段同样式的文字，或一处来源标注。
class AnswerRun {
  const AnswerRun(this.text, {this.bold = false, this.link, this.cite});

  /// 一处来源标注：[cite] 是编号，文字固定是 [citeText]。
  const AnswerRun.cite(String ref, {bool bold = false}) : this(citeText, bold: bold, cite: ref);

  /// 标注在排出来的文字里占的两个字：一个不让折行的连接符（角标与前一个字粘在一起，
  /// 不会单独掉到下一行），一个占位符（角标本身）。
  static const citeText = '\u2060\uFFFC';

  final String text;
  final bool bold;

  /// 链接地址；只认 http、https，别的写法当普通文字。
  final Uri? link;

  /// 来源标注的编号，如 n_3。不是标注的为空。
  final String? cite;
}

/// 回答里的一块：一段话，或列表的一项（以及项里接着的段落）。
class AnswerBlock {
  const AnswerBlock(this.runs, {this.marker, this.indent = 0});

  final List<AnswerRun> runs;

  /// 列表项的记号（「•」「1.」）；段落与项里接着的段落为 null。
  final String? marker;

  /// 缩进几级：顶层的段落与列表项为 0；项里接着的段落、嵌套的列表比项多 1。
  /// 带记号的块，字排在记号之后，与下一级的缩进对齐。
  final int indent;

  String get text => runs.map((r) => r.text).join();
}

/// 把回答解析成一块块。[streaming] 为真时先把末尾没写完的标记收拾好（见
/// [settleTail]），让排出来的文字只往后长、不回头变。
List<AnswerBlock> parseAnswer(String text, {bool streaming = false}) {
  final source = streaming ? settleTail(text) : text;
  final document = md.Document(
    blockSyntaxes: const [
      md.EmptyBlockSyntax(),
      md.UnorderedListSyntax(),
      md.OrderedListSyntax(),
      md.ParagraphSyntax(),
    ],
    inlineSyntaxes: [md.EscapeSyntax(), _CiteSyntax(), md.EmphasisSyntax.asterisk(), md.LinkSyntax()],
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
      for (final b in parseAnswer(text)) [?b.marker, b.text.replaceAll(AnswerRun.citeText, '')].join(' '),
    ].join('\n');

/// 去掉代码与标题的记号，留下字。没被要求只用三种 Markdown 的模型（写应用的）常带着它们。
String withoutCodeMarks(String text) => text.replaceAll(RegExp(r'^[ \t]*(#+[ \t]*|```.*$)|`', multiLine: true), '');

/// 排成一行、去掉标记的样子，给只占一两行的地方用。
String plainAnswer(String text) => [for (final b in parseAnswer(withoutCodeMarks(text))) b.text].join(' ');

void _blocks(List<md.Node> nodes, int indent, List<AnswerBlock> out) {
  for (final node in nodes) {
    switch (node) {
      case md.Element(tag: 'ul' || 'ol'):
        final ordered = node.tag == 'ol';
        final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
        for (final (i, item) in (node.children ?? const <md.Node>[]).indexed) {
          final before = out.length;
          _item(item is md.Element ? item.children ?? const [] : [item], indent + 1, out);
          final marker = ordered ? '${start + i}.' : '•';
          // 项的第一块带记号；空着的项（「- 」后面还没有字）也占一行。
          if (out.length > before && out[before].marker == null && out[before].indent == indent + 1) {
            out[before] = AnswerBlock(out[before].runs, marker: marker, indent: indent);
          } else {
            out.insert(before, AnswerBlock(const [], marker: marker, indent: indent));
          }
        }
      case md.Element(tag: 'p'):
        out.add(AnswerBlock(_runs(node.children ?? const []), indent: indent));
      default:
        out.add(AnswerBlock(_runs([node]), indent: indent));
    }
  }
}

/// 一个列表项里的东西：紧凑列表的项直接是行内内容，松散的是段落，中间可能夹着
/// 嵌套的列表。
void _item(List<md.Node> children, int indent, List<AnswerBlock> out) {
  var inline = <md.Node>[];
  void flush() {
    if (inline.isEmpty) return;
    out.add(AnswerBlock(_runs(inline), indent: indent));
    inline = [];
  }

  for (final child in children) {
    if (child is md.Element && const {'p', 'ul', 'ol'}.contains(child.tag)) {
      flush();
      _blocks([child], indent, out);
    } else {
      inline.add(child);
    }
  }
  flush();
}

List<AnswerRun> _runs(List<md.Node> nodes) {
  final out = <AnswerRun>[];
  void walk(md.Node node, bool bold, Uri? link) {
    switch (node) {
      case md.Text(:final text):
        if (text.isEmpty) return;
        final last = out.lastOrNull;
        if (last != null && last.cite == null && last.bold == bold && last.link == link) {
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

/// 流式途中末尾没写完的标记，照写完的样子先排：
///
/// - 最后一行只有列表记号（「-」「1.」）或记号的开头（「1」）的，先不排：它可能
///   是一项的开头，也可能不是，排早了下一刻就要改；
/// - 结尾的一串「*」先不排：可能是加粗的开头或结尾；
/// - 写了一半的来源标注（「[n_」）先不排：写完了是一个角标，先露出的字会变没；
/// - 写了一半的链接（「[文字」「[文字]」「[文字](网址」）先只排「文字」，链接写完了
///   文字不变，只是变成可点；末尾写完的标注（「[n_3]」）照角标排；
/// - 没配对的「**」在末尾补上另一半：加粗的字一出来就是粗的，不会先露出星号再
///   变粗。
String settleTail(String text) {
  var s = text;
  final lineStart = s.lastIndexOf('\n') + 1;
  if (RegExp(r'^[ \t]*([-*+]|\d{1,9}[.)]?)?[ \t]*$').hasMatch(s.substring(lineStart))) {
    s = s.substring(0, lineStart);
  }
  s = s.replaceFirst(RegExp(r'\*+$'), '');

  // 只看最后一块：空行之后，或最后一个列表项开头之后。加粗与链接都不跨块。
  final block = RegExp(r'\n[ \t]*\n|\n[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]');
  final from = block.allMatches(s).lastOrNull?.end ?? 0;
  var tail = s.substring(from);

  if (_partialCite.firstMatch(tail) case final m?) tail = tail.substring(0, m.start);

  final open = tail.lastIndexOf('[');
  if (citeMark.allMatches(tail).lastOrNull?.end == tail.length) {
    // 末尾刚好是写完的标注：照标注排，不当链接的开头。
  } else if (open >= 0 && !tail.substring(open).contains(']')) {
    tail = tail.substring(0, open) + tail.substring(open + 1);
  } else if (RegExp(r'\[([^\[\]]*)\](\([^)]*)?$').firstMatch(tail) case final m?) {
    tail = tail.substring(0, m.start) + m[1]!;
  }

  if ('**'.allMatches(tail).length.isOdd) {
    final trimmed = tail.trimRight();
    tail = '$trimmed**${tail.substring(trimmed.length)}';
  }
  return s.substring(0, from) + tail;
}
