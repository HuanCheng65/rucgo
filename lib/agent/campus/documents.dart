/// 网页附件的文字：PDF、docx、xlsx，排成一行行的 [TextLine]。
library;

import 'dart:isolate';
import 'dart:typed_data';

import '../../documents/office.dart';
import '../../documents/pdf.dart';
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

/// 每页的文字，一行一个 [TextLine]，页与页之间有「第 N 页」。扫描的页写明没有取出文字；整份都是扫描的
/// 返回 null。
Future<List<TextLine>?> pdfLines(Uint8List bytes) async {
  final pages = await readPdf(bytes);
  if (pages.isNotEmpty && pages.every((p) => p.scanned)) return null;
  return [
    for (final page in pages) ...[
      TextLine('# 第 ${page.number} 页'),
      for (final line in page.lines) TextLine(line),
      if (page.scanned) const TextLine('（这一页是图片，没有取出文字）'),
    ],
  ];
}

/// 在后台 isolate 解压并解析 docx，避免大附件阻塞界面线程。
Future<List<TextLine>> docxLinesAsync(Uint8List bytes) => Isolate.run(() => docxLines(bytes));

/// 在后台 isolate 解压并解析 xlsx，避免大表格阻塞界面线程。
Future<List<TextLine>> xlsxLinesAsync(Uint8List bytes) => Isolate.run(() => xlsxLines(bytes));

/// docx 的段落与表格，按文档里的顺序。表格一行一条，带表头。
List<TextLine> docxLines(List<int> bytes) =>
    [for (final line in readDocx(bytes).lines) TextLine(line.text, header: line.header)];

/// xlsx 每个工作表：标题行写明表名与行数，之后一行一条，第一行当表头。
List<TextLine> xlsxLines(List<int> bytes) => [
      for (final sheet in readXlsx(bytes)) ...[
        TextLine('# 工作表 ${sheet.name}（${sheet.rows.length} 行）'),
        for (final row in sheet.rows) TextLine(tableRow(row), header: tableRow(sheet.rows.first)),
      ],
    ];
