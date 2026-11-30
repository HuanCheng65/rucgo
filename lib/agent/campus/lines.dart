/// 交给模型的网页、附件都先变成一行行的 [TextLine]，再按 find、part 取出一部分写成文本。
library;

/// 一行。[depth] 是缩进层级；表格行的 [header] 是它所在表格的表头那一行，find 只命中
/// 这一行时把表头一并带上。
class TextLine {
  const TextLine(this.text, {this.depth = 0, this.header});

  final String text;
  final int depth;
  final String? header;

  String get rendered => '${'  ' * depth}$text';

  TextLine indent(int by) => TextLine(text, depth: depth + by, header: header);
}

/// 一次大约交给模型多少字。
const partChars = 3000;

/// 按行分段，每段不超过 [max] 个字；单独一行就超过的照样成一段，不从行中间切开。
List<List<TextLine>> splitParts(List<TextLine> lines, {int max = partChars}) {
  final parts = <List<TextLine>>[];
  var current = <TextLine>[];
  var size = 0;
  for (final line in lines) {
    final n = line.rendered.length + 1;
    if (current.isNotEmpty && size + n > max) {
      parts.add(current);
      current = [];
      size = 0;
    }
    current.add(line);
    size += n;
  }
  if (current.isNotEmpty) parts.add(current);
  return parts;
}

/// find 的关键词：按空白拆开，一行含其中任一个就算命中。
List<String> findTerms(String find) => find.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();

/// 只留含关键词的行。表格行前面带上它的表头（同一张表只带一次）。
List<TextLine> filterLines(List<TextLine> lines, List<String> terms) {
  final out = <TextLine>[];
  String? lastHeader;
  for (final line in lines) {
    final lower = line.text.toLowerCase();
    if (!terms.any((t) => lower.contains(t.toLowerCase()))) continue;
    final header = line.header;
    if (header == line.text) {
      lastHeader = header;
    } else if (header != null && header != lastHeader) {
      out.add(TextLine('表头：$header', depth: 0));
      lastHeader = header;
    }
    out.add(TextLine(line.text, depth: 0, header: header));
  }
  return out;
}

/// 取第 [part] 段（从 1 起）写成文本，末尾写明一共几段、后面还有什么、怎么接着看。
///
/// [part] 超出范围时抛 [RangeError]，由调用方换成给模型的话。
({String text, int part, int parts}) renderPart(List<TextLine> lines, int part) {
  final parts = splitParts(lines);
  if (parts.isEmpty) return (text: '', part: 1, parts: 1);
  if (part < 1 || part > parts.length) {
    throw RangeError('part 应在 1 到 ${parts.length} 之间');
  }
  final body = parts[part - 1].map((l) => l.rendered).join('\n');
  if (parts.length == 1) return (text: body, part: 1, parts: 1);
  final buffer = StringBuffer(body)..write('\n\n');
  buffer.write('（第 $part 段，共 ${parts.length} 段。');
  if (part < parts.length) {
    final last = parts[part - 1].last.text;
    buffer.write('截在「${_clip(last, 20)}」这一行之后');
    final ahead = _outlineOf(parts.skip(part).expand((p) => p));
    if (ahead.isNotEmpty) buffer.write('，后面还有：${ahead.join('；')}');
    buffer.write('。用 part=${part + 1} 看下一段，用 find 只看含关键词的行，用 scope 只看某一块。）');
  } else {
    buffer.write('这是最后一段。）');
  }
  return (text: buffer.toString(), part: part, parts: parts.length);
}

/// 后面几段里的标题；没有标题就取最外层的前几行。
List<String> _outlineOf(Iterable<TextLine> lines) {
  final list = lines.toList();
  final headings = [for (final l in list) if (l.text.startsWith('#')) _clip(l.text.replaceFirst(RegExp(r'^#+\s*'), ''), 24)];
  if (headings.isNotEmpty) return [...headings.take(6), if (headings.length > 6) '等 ${headings.length} 个标题'];
  if (list.isEmpty) return const [];
  final top = list.map((l) => l.depth).reduce((a, b) => a < b ? a : b);
  final outer = [for (final l in list) if (l.depth == top) _clip(l.text, 24)];
  return [...outer.take(4), if (outer.length > 4) '共 ${list.length} 行'];
}

String _clip(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}…';
