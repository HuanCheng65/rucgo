/// Word、PPT、Excel 的内容：都是压缩包里的 XML，在手机上直接读。排版（箭头、相对位置）还原不了。
///
/// 几个入口都是同步的，调用方放到另一个 isolate 里跑。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// 一行：一个段落，或表格的一行（带它所在表格的表头 [header]）。文中的图写成 `[图片 N]`。
class OfficeLine {
  const OfficeLine(this.text, {this.header});

  final String text;
  final String? header;
}

/// 文中的一张图。[number] 与文字里的 `[图片 N]` 对应。
class OfficeImage {
  const OfficeImage({required this.number, required this.bytes});

  final int number;

  /// 原样取出来的，格式不一定认得（如 EMF）。
  final Uint8List bytes;
}

/// Word 的正文，或 PPT 的一页。
class OfficeText {
  const OfficeText({required this.lines, required this.images, this.hidden = false});

  final List<OfficeLine> lines;
  final List<OfficeImage> images;

  /// PPT 里放映时跳过的页。
  final bool hidden;
}

/// Excel 的一个工作表。空行去掉，每行末尾的空格子去掉。
class OfficeSheet {
  const OfficeSheet({required this.name, required this.rows});

  final String name;
  final List<List<String>> rows;
}

/// 写成表格的一行。
String tableRow(Iterable<String> cells) => '| ${cells.join(' | ')} |';

/// 工作表写成 CSV。
String sheetCsv(OfficeSheet sheet) {
  final b = StringBuffer();
  for (final row in sheet.rows) {
    b.writeln([
      for (final cell in row) cell.contains(RegExp('[",\n]')) ? '"${cell.replaceAll('"', '""')}"' : cell,
    ].join(','));
  }
  return b.toString();
}

// ---------------------------------------------------------------------------
// Word
// ---------------------------------------------------------------------------

/// docx 的段落、表格与图，按文档里的顺序。
OfficeText readDocx(List<int> bytes) {
  final zip = _Package(bytes, 'docx');
  const path = 'word/document.xml';
  final body = _all(zip.xml(path), 'body').firstOrNull;
  if (body == null) throw const FormatException('docx 里没有正文（w:body）');
  final out = _Collector(zip, path);
  out.blocks(body);
  return OfficeText(lines: out.lines, images: out.images);
}

// ---------------------------------------------------------------------------
// PPT
// ---------------------------------------------------------------------------

/// pptx 的各页，按放映顺序：文字、表格、图表、图，末尾是备注。
List<OfficeText> readPptx(List<int> bytes) {
  final zip = _Package(bytes, 'pptx');
  const path = 'ppt/presentation.xml';
  final rels = zip.relations(path);
  final pages = <OfficeText>[];
  // 图的编号在整份文件里连着，按页读几次也不会重。
  var numbered = 0;
  for (final id in _all(zip.xml(path), 'sldId')) {
    final slide = rels[_relation(id, 'id')]?.path ?? (throw const FormatException('pptx 里有一页找不到内容'));
    final root = zip.xml(slide).rootElement;
    final out = _Collector(zip, slide, numbered: numbered);
    if (_all(root, 'spTree').firstOrNull case final tree?) out.blocks(tree);
    final notes = zip.relations(slide).values.where((r) => r.type.endsWith('/notesSlide')).firstOrNull;
    if (notes != null) {
      final said = _Collector(zip, notes.path);
      for (final shape in _all(zip.xml(notes.path), 'sp')) {
        if (_all(shape, 'ph').firstOrNull?.getAttribute('type') == 'body') said.blocks(shape);
      }
      if (said.lines.isNotEmpty) out.lines.add(OfficeLine('备注：${said.lines.map((l) => l.text).join('\n')}'));
    }
    numbered += out.images.length;
    pages.add(OfficeText(lines: out.lines, images: out.images, hidden: root.getAttribute('show') == '0'));
  }
  return pages;
}

/// 沿着一块 XML 往下走，按出现的顺序收段落、表格、图表与图。Word 与 PPT 的写法只差命名空间，
/// 元素的本名相同。
class _Collector {
  _Collector(this.zip, this.path, {this.numbered = 0}) : rels = zip.relations(path);

  final _Package zip;
  final String path;
  final Map<String?, _Relation> rels;

  /// 前面已经编到第几张图。
  final int numbered;

  final lines = <OfficeLine>[];
  final images = <OfficeImage>[];
  final _numbers = <String, int>{};

  /// PPT 每页都有的页码、日期、页脚，不算内容。
  static const _furniture = {'sldNum', 'dt', 'ftr', 'hdr'};

  void blocks(XmlElement root) {
    for (final e in root.childElements) {
      switch (e.name.local) {
        case 'p':
          _add(_paragraph(e));
        case 'tbl':
          _table(e);
        case 'chart':
          _chart(e);
        case 'relIds':
          _diagram(e);
        case 'pic':
          _add(_picture(e));
        case 'sp' when _furniture.contains(_all(e, 'ph').firstOrNull?.getAttribute('type')):
        // 同一样东西给旧版软件看的另一份。
        case 'Fallback':
          break;
        default:
          blocks(e);
      }
    }
  }

  void _add(String text) {
    if (text.isNotEmpty) lines.add(OfficeLine(text));
    if (_later.isEmpty) return;
    final later = [..._later];
    _later.clear();
    for (final e in later) {
      switch (e.name.local) {
        case 'chart':
          _chart(e);
        case 'relIds':
          _diagram(e);
        default:
          blocks(e);
      }
    }
  }

  void _table(XmlElement table) {
    String? header;
    for (final row in _children(table, 'tr')) {
      final cells = [
        for (final cell in _children(row, 'tc'))
          _all(cell, 'p').map(_paragraph).where((t) => t.isNotEmpty).join(' '),
      ];
      if (cells.every((c) => c.isEmpty)) continue;
      final line = tableRow(cells);
      header ??= line;
      lines.add(OfficeLine(line, header: header));
    }
    _add('');
  }

  /// 一段的文字，其中的图写成 `[图片 N]`。图表与文本框的内容不在这一段的字里，接在它后面。
  String _paragraph(XmlElement p) {
    final b = StringBuffer();
    final after = <XmlElement>[];
    void walk(XmlElement e) {
      for (final c in e.childElements) {
        switch (c.name.local) {
          case 't':
            b.write(c.innerText);
          case 'tab' || 'br':
            b.write(' ');
          case 'pic' || 'pict' || 'object':
            b.write(_picture(c));
            _all(c, 'txbxContent').forEach(after.add);
          case 'chart' || 'relIds' || 'txbxContent':
            after.add(c);
          case 'Fallback':
            break;
          default:
            walk(c);
        }
      }
    }

    walk(p);
    _later.addAll(after);
    return b.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 段落里的图表与文本框，等这一段写下以后再写。
  final _later = <XmlElement>[];

  /// 图表：缓存在文件里的数据写成表格，第一列是横轴。
  void _chart(XmlElement e) {
    final target = rels[_relation(e, 'id')];
    if (target == null) return;
    final chart = zip.xml(target.path);
    final series = _all(chart, 'ser').toList();
    if (series.isEmpty) return;
    List<String> points(XmlElement s, List<String> of) {
      final holder = of.expand((n) => _children(s, n)).firstOrNull;
      if (holder == null) return const [];
      final out = <String>[];
      for (final pt in _all(holder, 'pt')) {
        final at = int.tryParse(pt.getAttribute('idx') ?? '') ?? out.length;
        // 分级的横轴同一个序号出现几次，只留第一次（最细的一级）。
        if (at < out.length && out[at].isNotEmpty) continue;
        while (out.length <= at) {
          out.add('');
        }
        out[at] = _children(pt, 'v').firstOrNull?.innerText.trim() ?? '';
      }
      return out;
    }

    final title = _children(_all(chart, 'chart').first, 'title').firstOrNull;
    lines.add(OfficeLine('[图表${title == null ? '' : '：${_all(title, 't').map((t) => t.innerText).join()}'}]'));
    final names = [for (final s in series) points(s, const ['tx']).firstOrNull ?? ''];
    final axis = points(series.first, const ['cat', 'xVal']);
    final values = [for (final s in series) points(s, const ['val', 'yVal'])];
    final header = tableRow(['', ...names]);
    lines.add(OfficeLine(header, header: header));
    final count = [axis.length, for (final v in values) v.length].reduce((a, b) => a > b ? a : b);
    for (var i = 0; i < count; i++) {
      lines.add(OfficeLine(
        tableRow([axis.elementAtOrNull(i) ?? '', for (final v in values) v.elementAtOrNull(i) ?? '']),
        header: header,
      ));
    }
  }

  /// SmartArt：各个框里的字。
  void _diagram(XmlElement e) {
    final target = rels[_relation(e, 'dm')];
    if (target == null) return;
    for (final p in _all(zip.xml(target.path), 'p')) {
      _add(_all(p, 't').map((t) => t.innerText).join().trim());
    }
  }

  /// 图在文中的位置写 `[图片 N]`，内容另收。同一张图放了几次只收一次。
  String _picture(XmlElement e) {
    final id = _all(e, 'blip').map((b) => _relation(b, 'embed')).nonNulls.firstOrNull ??
        _all(e, 'imagedata').map((b) => _relation(b, 'id')).nonNulls.firstOrNull;
    final target = rels[id];
    if (target == null || target.external) return '';
    final number = _numbers[target.path] ??= () {
      final bytes = zip.bytes(target.path);
      if (bytes == null) return 0;
      images.add(OfficeImage(number: numbered + images.length + 1, bytes: bytes));
      return numbered + images.length;
    }();
    return number == 0 ? '' : '[图片 $number]';
  }
}

// ---------------------------------------------------------------------------
// Excel
// ---------------------------------------------------------------------------

/// xlsx 的各个工作表。日期换成看得懂的写法：文件里存的是从 1900 年起的天数。
List<OfficeSheet> readXlsx(List<int> bytes) {
  final zip = _Package(bytes, 'xlsx');
  const path = 'xl/workbook.xml';
  final workbook = zip.xml(path);
  final rels = zip.relations(path);
  final shared = zip.has('xl/sharedStrings.xml')
      ? [for (final si in _all(zip.xml('xl/sharedStrings.xml'), 'si')) _phonetic(si)]
      : const <String>[];
  final formats = zip.has('xl/styles.xml') ? _dateStyles(zip.xml('xl/styles.xml')) : const <int, _DateParts>{};
  final from1904 = switch (_all(workbook, 'workbookPr').firstOrNull?.getAttribute('date1904')) {
    '1' || 'true' => true,
    _ => false,
  };
  return [
    for (final sheet in _all(workbook, 'sheet'))
      () {
        final name = sheet.getAttribute('name') ?? '';
        final id = _relation(sheet, 'id') ?? (throw FormatException('工作表「$name」缺少关系编号'));
        final target = rels[id] ?? (throw FormatException('工作表「$name」在 workbook.xml.rels 里没有 $id'));
        final rows = <List<String>>[];
        for (final row in _all(zip.xml(target.path), 'row')) {
          final cells = <String>[];
          for (final c in _children(row, 'c')) {
            final column = _column(c.getAttribute('r'));
            while (column != null && cells.length < column) {
              cells.add('');
            }
            cells.add(_cell(c, shared, formats, from1904));
          }
          while (cells.isNotEmpty && cells.last.isEmpty) {
            cells.removeLast();
          }
          if (cells.isNotEmpty) rows.add(cells);
        }
        return OfficeSheet(name: name, rows: rows);
      }(),
  ];
}

/// 一条共用文字，去掉给日文注音的那部分。
String _phonetic(XmlElement si) => [
      for (final t in _all(si, 't'))
        if (t.parentElement?.name.local != 'rPh') t.innerText,
    ].join();

/// 单元格引用（如 `C12`）里的列号，从 0 起。
int? _column(String? ref) {
  if (ref == null) return null;
  final letters = RegExp(r'^[A-Z]+').firstMatch(ref)?[0];
  if (letters == null) return null;
  var n = 0;
  for (final c in letters.codeUnits) {
    n = n * 26 + (c - 64);
  }
  return n - 1;
}

/// 一种格式里有没有日期、有没有时刻。
typedef _DateParts = ({bool date, bool time});

/// 哪几种单元格样式是日期或时刻。
Map<int, _DateParts> _dateStyles(XmlDocument styles) {
  final custom = {
    for (final f in _all(styles, 'numFmt'))
      ?int.tryParse(f.getAttribute('numFmtId') ?? ''): f.getAttribute('formatCode') ?? '',
  };
  _DateParts? parts(int id) {
    if (custom[id] case final code?) {
      // 引号里的字、方括号里的颜色与条件不算格式。
      final bare = code.replaceAll(RegExp(r'"[^"]*"|\\.|\[(?![hms]+\])[^\]]*\]', caseSensitive: false), '').toLowerCase();
      if (bare.contains('general')) return null;
      final time = bare.contains('h') || bare.contains('s');
      final date = bare.contains('y') || bare.contains('d') || (bare.contains('m') && !time);
      return date || time ? (date: date, time: time) : null;
    }
    return switch (id) {
      >= 14 && <= 17 || >= 27 && <= 31 || 36 || >= 50 && <= 54 || 57 || 58 => (date: true, time: false),
      22 => (date: true, time: true),
      >= 18 && <= 21 || >= 32 && <= 35 || >= 45 && <= 47 || 55 || 56 => (date: false, time: true),
      _ => null,
    };
  }

  final cells = _all(styles, 'cellXfs').firstOrNull;
  if (cells == null) return const {};
  return {
    for (final (i, xf) in _children(cells, 'xf').indexed)
      i: ?parts(int.tryParse(xf.getAttribute('numFmtId') ?? '') ?? 0),
  };
}

String _cell(XmlElement c, List<String> shared, Map<int, _DateParts> formats, bool from1904) {
  final v = _children(c, 'v').firstOrNull?.innerText ?? '';
  final raw = switch (c.getAttribute('t')) {
    // 问卷导出的表格里，没填的格子也标成共用文字，却没有编号。
    's' => switch (int.tryParse(v)) { final at? when at >= 0 => shared.elementAtOrNull(at) ?? '', _ => '' },
    'inlineStr' => _all(c, 't').map((t) => t.innerText).join(),
    'b' => v == '1' ? 'TRUE' : 'FALSE',
    'str' || 'e' || 'd' => v,
    _ => switch ((num.tryParse(v), formats[int.tryParse(c.getAttribute('s') ?? '') ?? 0])) {
        (final days?, final parts?) when days >= 0 => _date(days, parts, from1904),
        _ => v,
      },
  };
  return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _date(num days, _DateParts parts, bool from1904) {
  final at = (from1904 ? DateTime.utc(1904) : DateTime.utc(1899, 12, 30))
      .add(Duration(seconds: (days * Duration.secondsPerDay).round()));
  String two(int n) => '$n'.padLeft(2, '0');
  final time = '${two(at.hour)}:${two(at.minute)}${at.second == 0 ? '' : ':${two(at.second)}'}';
  // 只有时刻的格式里超过一天的是时长，照原来的数给。
  if (!parts.date) return days < 1 ? time : '$days';
  final date = '${at.year}-${two(at.month)}-${two(at.day)}';
  return parts.time ? '$date $time' : date;
}

// ---------------------------------------------------------------------------
// 压缩包与 XML
// ---------------------------------------------------------------------------

/// 一条关系：指向包里的哪个文件，[external] 是指向外面的网址。
typedef _Relation = ({String path, String type, bool external});

class _Package {
  _Package(List<int> bytes, String what) : _zip = _open(bytes, what);

  final Archive _zip;

  static Archive _open(List<int> bytes, String what) {
    try {
      return ZipDecoder().decodeBytes(bytes);
    } on Object catch (e) {
      throw FormatException('$what 不是有效的压缩包：$e');
    }
  }

  bool has(String path) => _zip.findFile(path) != null;

  Uint8List? bytes(String path) => _zip.findFile(path)?.content;

  XmlDocument xml(String path) =>
      XmlDocument.parse(const Utf8Decoder().convert(bytes(path) ?? (throw FormatException('文件里缺少 $path'))));

  /// [path] 引用的其他文件，按关系编号。
  Map<String?, _Relation> relations(String path) {
    final slash = path.lastIndexOf('/');
    final folder = path.substring(0, slash + 1);
    final at = '${folder}_rels/${path.substring(slash + 1)}.rels';
    if (!has(at)) return const {};
    return {
      for (final r in _all(xml(at), 'Relationship'))
        r.getAttribute('Id'): (
          path: _resolve(folder, r.getAttribute('Target') ?? ''),
          type: r.getAttribute('Type') ?? '',
          external: r.getAttribute('TargetMode') == 'External',
        ),
    };
  }

  static String _resolve(String folder, String target) {
    if (target.startsWith('/')) return target.substring(1);
    final parts = <String>[];
    for (final part in '$folder$target'.split('/')) {
      if (part == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else if (part != '.') {
        parts.add(part);
      }
    }
    return parts.join('/');
  }
}

Iterable<XmlElement> _children(XmlElement e, String local) => e.childElements.where((c) => c.name.local == local);

Iterable<XmlElement> _all(XmlNode e, String local) => e.descendantElements.where((c) => c.name.local == local);

/// 带命名空间前缀的关系编号（如 `r:id`、`r:embed`）。前缀各家写法不一，只看本名；`p:sldId` 同时有
/// 不带前缀的 `id`，那个不是。
String? _relation(XmlElement e, String local) =>
    e.attributes.where((a) => a.name.local == local && a.name.prefix != null).firstOrNull?.value;
