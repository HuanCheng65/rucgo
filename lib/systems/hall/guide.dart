/// 办事指南：事项的 `explain`，一段从富文本编辑器里出来的 HTML，拆成段落。
///
/// 实测八十三项的指南只用到 `p`、`span`、`br`、`strong`、`a`、`pre`、`img`，满是
/// 「仿宋 21px」之类的内联样式。样式一律丢掉，按本应用的字体排；只留下段落、
/// 加粗、链接与图片——这几样丢了会改变意思。
///
/// 不认识的标签直接报错，不当成普通文字吞掉：哪天指南里出现了表格或列表，按
/// 段落硬排会把内容排乱，而用户以为看到的就是全部。
library;

/// 指南里的一块：一段文字，或一张图。
sealed class GuideBlock {
  const GuideBlock();
}

class GuideParagraph extends GuideBlock {
  const GuideParagraph(this.runs);

  final List<GuideRun> runs;

  String get text => runs.map((r) => r.text).join();
}

class GuideImage extends GuideBlock {
  const GuideImage(this.url);

  final Uri url;
}

/// 一段文字里样式相同的一截。
class GuideRun {
  const GuideRun(this.text, {this.bold = false, this.link});

  final String text;
  final bool bold;

  /// 这一截是链接时，指向哪里。
  final Uri? link;
}

/// 只改样式、不分段的标签：里面的字照常接在当前段落里。
const _inline = {'span', 'font', 'em', 'i', 'u', 'b', 'strong', 'a', 'sub', 'sup'};

/// 分段的标签：开始与结束都另起一段。
const _blocks = {'p', 'div', 'pre', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

final _token = RegExp(r'<!--.*?-->|<(/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>|([^<]+)', dotAll: true);
final _attr = RegExp(r'''([a-zA-Z\-]+)\s*=\s*("([^"]*)"|'([^']*)')''');

List<GuideBlock> parseGuide(String html, {required Uri base}) {
  final blocks = <GuideBlock>[];
  var runs = <GuideRun>[];
  var bold = 0;
  var preformatted = 0;
  final links = <Uri?>[];

  void flush() {
    final paragraph = _trimmed(runs, preformatted > 0);
    if (paragraph.isNotEmpty) blocks.add(GuideParagraph(paragraph));
    runs = [];
  }

  for (final m in _token.allMatches(html)) {
    final text = m[4];
    if (text != null) {
      final decoded = _decode(text);
      final value = preformatted > 0 ? decoded : decoded.replaceAll(RegExp(r'\s+'), ' ');
      if (value.isNotEmpty) {
        runs.add(GuideRun(value, bold: bold > 0, link: links.lastOrNull));
      }
      continue;
    }
    if (m[2] == null) continue; // 注释
    final closing = m[1] == '/';
    final tag = m[2]!.toLowerCase();
    final attrs = {for (final a in _attr.allMatches(m[3]!)) a[1]!.toLowerCase(): _decode(a[3] ?? a[4]!)};

    if (tag == 'br') {
      runs.add(const GuideRun('\n'));
    } else if (tag == 'img') {
      final src = attrs['src'];
      if (src == null || src.isEmpty) throw const FormatException('指南里有一张没有 src 的图');
      flush();
      blocks.add(GuideImage(base.resolve(src.trim())));
    } else if (_blocks.contains(tag)) {
      flush();
      if (tag == 'pre') preformatted += closing ? -1 : 1;
    } else if (_inline.contains(tag)) {
      if (tag == 'strong' || tag == 'b') bold += closing ? -1 : 1;
      if (tag == 'a') {
        if (closing) {
          if (links.isNotEmpty) links.removeLast();
        } else {
          final href = attrs['href']?.trim();
          links.add(href == null || href.isEmpty ? null : base.resolve(href));
        }
      }
    } else {
      throw FormatException('指南里有不认识的标签 <$tag>');
    }
  }
  flush();
  return blocks;
}

/// 去掉段首段尾的空白（指南爱用一串 `&nbsp;` 顶出首行缩进），全空的段落不要。
List<GuideRun> _trimmed(List<GuideRun> runs, bool preformatted) {
  final out = [...runs];
  while (out.isNotEmpty && out.first.text.trim().isEmpty) {
    out.removeAt(0);
  }
  while (out.isNotEmpty && out.last.text.trim().isEmpty) {
    out.removeLast();
  }
  if (out.isEmpty) return out;
  GuideRun copy(GuideRun r, String text) => GuideRun(text, bold: r.bold, link: r.link);
  out[0] = copy(out[0], out[0].text.trimLeft());
  out[out.length - 1] = copy(out.last, out.last.text.trimRight());
  return out;
}

final _entity = RegExp(r'&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);');
const _named = {'nbsp': ' ', 'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'ldquo': '“', 'rdquo': '”', 'lsquo': '‘', 'rsquo': '’', 'mdash': '—', 'hellip': '…', 'middot': '·'};

String _decode(String text) => text.replaceAllMapped(_entity, (m) {
      final name = m[1]!;
      if (name.startsWith('#x')) return String.fromCharCode(int.parse(name.substring(2), radix: 16));
      if (name.startsWith('#')) return String.fromCharCode(int.parse(name.substring(1)));
      return _named[name] ?? (throw FormatException('指南里有不认识的字符实体 &$name;'));
    });
