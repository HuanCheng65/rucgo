/// 附件的文字：PDF、docx、xlsx。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:xml/xml.dart';

import 'lines.dart';

/// 附件的种类，按内容类型与文件名判断。
enum DocumentKind { pdf, docx, xlsx, unreadable }

DocumentKind documentKind(String contentType, String name) {
  final type = contentType.toLowerCase();
  final lower = name.toLowerCase().trim();
  if (type.contains('pdf') || lower.endsWith('.pdf')) return DocumentKind.pdf;
  if (type.contains('wordprocessingml') || lower.endsWith('.docx')) return DocumentKind.docx;
  if (type.contains('spreadsheetml') || lower.endsWith('.xlsx')) return DocumentKind.xlsx;
  return DocumentKind.unreadable;
}

// ---------------------------------------------------------------------------
// PDF
// ---------------------------------------------------------------------------

Future<void>? _pdfium;

/// PDF 引擎，用之前等它准备好。
Future<void> pdfReady() async {
  try {
    await (_pdfium ??= pdfrxInitialize(tmpPath: Directory.systemTemp.path));
  } on Object {
    // 首次初始化失败时清空缓存，避免后续重试一直拿到同一个已失败的 Future。
    _pdfium = null;
    rethrow;
  }
}

/// 每页的文字，一行一个 [TextLine]，页与页之间有「第 N 页」。扫描件（取出的字平均每页
/// 不到 20 个）返回 null。
Future<List<TextLine>?> pdfLines(Uint8List bytes) async {
  await pdfReady();
  final doc = await PdfDocument.openData(bytes);
  try {
    final lines = <TextLine>[];
    var chars = 0;
    for (final page in doc.pages) {
      final text = await page.loadText();
      if (text == null) throw StateError('PDF 第 ${page.pageNumber} 页没有加载出来');
      lines.add(TextLine('# 第 ${page.pageNumber} 页'));
      for (final raw in text.fullText.split(RegExp(r'\r?\n'))) {
        final t = raw.trim();
        if (t.isEmpty) continue;
        chars += t.length;
        lines.add(TextLine(t));
      }
    }
    if (doc.pages.isNotEmpty && chars < 20 * doc.pages.length) return null;
    return lines;
  } finally {
    await doc.dispose();
  }
}

// ---------------------------------------------------------------------------
// docx、xlsx：压缩包里的 XML
// ---------------------------------------------------------------------------

Archive _zip(List<int> bytes, String what) {
  try {
    return ZipDecoder().decodeBytes(bytes);
  } on Object catch (e) {
    throw FormatException('$what 不是有效的压缩包：$e');
  }
}

Iterable<XmlElement> _children(XmlElement e, String local) => e.childElements.where((c) => c.name.local == local);

Iterable<XmlElement> _all(XmlNode e, String local) => e.descendantElements.where((c) => c.name.local == local);

/// 在后台 isolate 解压并解析 docx，避免大附件阻塞界面线程。
Future<List<TextLine>> docxLinesAsync(Uint8List bytes) => Isolate.run(() => docxLines(bytes));

/// 在后台 isolate 解压并解析 xlsx，避免大表格阻塞界面线程。
Future<List<TextLine>> xlsxLinesAsync(Uint8List bytes) => Isolate.run(() => xlsxLines(bytes));

/// docx 的段落与表格，按文档里的顺序。表格一行一条，带表头。
List<TextLine> docxLines(List<int> bytes) {
  final zip = _zip(bytes, 'docx');
  final doc = _xmlUtf8(zip, 'word/document.xml');
  final body = _all(doc, 'body').firstOrNull;
  if (body == null) throw const FormatException('docx 里没有正文（w:body）');
  final lines = <TextLine>[];
  for (final block in body.childElements) {
    switch (block.name.local) {
      case 'p':
        final t = _paragraph(block);
        if (t.isNotEmpty) lines.add(TextLine(t));
      case 'tbl':
        String? header;
        for (final row in _children(block, 'tr')) {
          final cells = [for (final c in _children(row, 'tc')) _all(c, 'p').map(_paragraph).where((t) => t.isNotEmpty).join(' ')];
          if (cells.every((c) => c.isEmpty)) continue;
          final line = '| ${cells.join(' | ')} |';
          header ??= line;
          lines.add(TextLine(line, header: header));
        }
    }
  }
  return lines;
}

String _paragraph(XmlElement p) {
  final b = StringBuffer();
  for (final e in p.descendantElements) {
    switch (e.name.local) {
      case 't':
        b.write(e.innerText);
      case 'tab' || 'br':
        b.write(' ');
    }
  }
  return b.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// xlsx 每个工作表：标题行写明表名与行数，之后一行一条，第一行当表头。
List<TextLine> xlsxLines(List<int> bytes) {
  final zip = _zip(bytes, 'xlsx');
  final shared = zip.findFile('xl/sharedStrings.xml') == null
      ? const <String>[]
      : [for (final si in _all(_xmlUtf8(zip, 'xl/sharedStrings.xml'), 'si')) _all(si, 't').map((t) => t.innerText).join()];
  final workbook = _xmlUtf8(zip, 'xl/workbook.xml');
  final rels = {
    for (final r in _all(_xmlUtf8(zip, 'xl/_rels/workbook.xml.rels'), 'Relationship'))
      ?r.getAttribute('Id'): ?r.getAttribute('Target'),
  };
  final lines = <TextLine>[];
  for (final sheet in _all(workbook, 'sheet')) {
    final name = sheet.getAttribute('name') ?? '';
    final rid = sheet.attributes.where((a) => a.name.local == 'id').firstOrNull?.value;
    if (rid == null) throw FormatException('工作表「$name」缺少关系编号');
    final target = rels[rid] ?? (throw FormatException('工作表「$name」在 workbook.xml.rels 里没有 $rid'));
    final path = target.startsWith('/') ? target.substring(1) : 'xl/$target';
    final rows = <String>[];
    for (final row in _all(_xmlUtf8(zip, path), 'row')) {
      final cells = <String>[];
      for (final c in _children(row, 'c')) {
        final col = _column(c.getAttribute('r'));
        while (col != null && cells.length < col) {
          cells.add('');
        }
        cells.add(_cell(c, shared));
      }
      while (cells.isNotEmpty && cells.last.isEmpty) {
        cells.removeLast();
      }
      if (cells.isEmpty) continue;
      rows.add('| ${cells.join(' | ')} |');
    }
    lines.add(TextLine('# 工作表 $name（${rows.length} 行）'));
    final header = rows.firstOrNull;
    for (final r in rows) {
      lines.add(TextLine(r, header: header));
    }
  }
  return lines;
}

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

String _cell(XmlElement c, List<String> shared) {
  final type = c.getAttribute('t');
  final v = _children(c, 'v').firstOrNull?.innerText ?? '';
  String raw;
  switch (type) {
    case 's':
      final index = int.tryParse(v);
      raw = index != null && index >= 0 && index < shared.length ? shared[index] : '';
    case 'inlineStr':
      raw = _all(c, 't').map((t) => t.innerText).join();
    case 'b':
      raw = v == '1' ? 'TRUE' : 'FALSE';
    default:
      raw = v;
  }
  return raw.replaceAll(RegExp(r'\s+'), ' ').trim();
}

XmlDocument _xmlUtf8(Archive zip, String path) {
  final file = zip.findFile(path);
  if (file == null) throw FormatException('文件里缺少 $path');
  return XmlDocument.parse(const Utf8Decoder().convert(file.content));
}
