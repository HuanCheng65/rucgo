/// 样本由 python-docx、python-pptx、openpyxl、reportlab 生成（test/fixtures/documents/）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:rucgo/documents/office.dart';
import 'package:rucgo/documents/pdf.dart';

void main() {
  File sample(String name) => File('test/fixtures/documents/$name');

  test('Word：段落、表格与图按顺序，同一张图只收一次', () {
    final doc = readDocx(sample('report.docx').readAsBytesSync());
    expect([for (final l in doc.lines) l.text], [
      '实验报告',
      '第一段',
      '[图片 1]',
      '图在这里[图片 2]后面还有字',
      '| 姓名 | 学号 |',
      '| 张三 | 2024 |',
      '再放一次[图片 1]',
    ]);
    expect(doc.lines[5].header, '| 姓名 | 学号 |');
    expect([for (final i in doc.images) i.number], [1, 2]);
    expect(img.decodeImage(doc.images[0].bytes)!.width, 200);
    expect(img.decodeImage(doc.images[1].bytes)!.width, 120);
  });

  test('PPT：一页一页，带图、图表数据、表格与备注，图的编号跨页连着', () {
    final pages = readPptx(sample('lecture.pptx').readAsBytesSync());
    expect([for (final p in pages) [for (final l in p.lines) l.text]], [
      ['第一讲', '[图片 1]', '备注：先讲定义'],
      ['人数', '[图表]', '|  | 本科 | 研究生 |', '| 2023 | 10 | 5 |', '| 2024 | 12 | 7 |', '| 甲 | 乙 |', '| 1 | 2 |'],
      ['备用页', '[图片 2]'],
    ]);
    expect([for (final p in pages) p.hidden], [false, false, true]);
    expect(pages[2].images.single.number, 2);
  });

  test('Excel：日期与时刻换成看得懂的写法，写成 CSV', () {
    final sheets = readXlsx(sample('exams.xlsx').readAsBytesSync());
    expect([for (final s in sheets) s.name], ['考试', '空']);
    expect(sheets[1].rows, isEmpty);
    expect(sheetCsv(sheets[0]), '课程,日期,时间,人数\n"高数, 上",2027-01-08,14:00,60\n英语,2027-01-09 09:30,,31.5\n');
  });

  test('Excel：问卷导出的表格里，没填的格子标成共用文字却没有编号，当作空格子', () {
    final zip = ZipDecoder().decodeBytes(sample('exams.xlsx').readAsBytesSync());
    const path = 'xl/worksheets/sheet1.xml';
    final xml = utf8.decode(zip.findFile(path)!.content);
    final blank = xml.replaceFirst('</row>', '<c r="E1" t="s"/><c r="F1" t="s"><v></v></c></row>');
    expect(blank, isNot(xml));
    zip.addFile(ArchiveFile.string(path, blank));
    expect(readXlsx(ZipEncoder().encode(zip)).first.rows.first, ['课程', '日期', '时间', '人数']);
  });

  test('PDF：扫描页、图表页附页面图，文字页与只有表格线的页不附', () async {
    final bytes = sample('mixed.pdf').readAsBytesSync();
    expect(await pdfPageCount(bytes), 4);
    final pages = await readPdf(bytes, images: true);
    expect([for (final p in pages) p.scanned], [false, true, false, false]);
    expect([for (final p in pages) p.image != null], [false, true, true, false]);
    final scan = img.decodeJpg(pages[1].image!)!;
    expect(scan.height, 1568);
    // 图里的椭圆是红的：颜色的次序没有弄反。
    final middle = scan.getPixel(scan.width ~/ 2, scan.height * 442 ~/ 842);
    expect(middle.r, greaterThan(200));
    expect(middle.b, lessThan(60));

    final some = await readPdf(bytes, first: 2, last: 3);
    expect([for (final p in some) p.number], [2, 3]);
    expect(some.every((p) => p.image == null), isTrue);
  });
}
