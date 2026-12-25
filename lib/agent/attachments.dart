/// 用户随消息发来的图片和文件：认是哪一种、放进对话的 /files、写成给模型看的那一段。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import '../documents/office.dart';
import '../documents/pdf.dart';
import '../workspace/file_tools.dart';
import 'campus/images.dart';
import 'results.dart';
import 'system_reminder.dart';

/// 单个文件最大多少。
const maxSentBytes = 50 * 1024 * 1024;

/// 一条消息最多带几个。
const maxSentFiles = 9;

enum SentKind { image, pdf, word, slides, sheet, text }

/// 随消息发来的一个文件。
@immutable
class SentFile {
  const SentFile({required this.name, required this.kind, required this.size, this.count, this.width, this.height});

  factory SentFile.fromJson(Map<String, dynamic> json) => SentFile(
        name: json['name'] as String,
        kind: SentKind.values.byName(json['type'] as String),
        size: json['size'] as int,
        count: json['count'] as int?,
        width: json['width'] as int?,
        height: json['height'] as int?,
      );

  /// 文件名，也是它在 /files 下的名字。
  final String name;
  final SentKind kind;
  final int size;

  /// PDF、PPT 有几页，Excel 有几个工作表。
  final int? count;

  /// 图片的宽高。
  final int? width;
  final int? height;

  /// 工作区里的路径。
  String get path => '/files/$name';

  SentFile named(String name) => SentFile(name: name, kind: kind, size: size, count: count, width: width, height: height);

  Map<String, Object?> toJson() => {
        'name': name,
        'type': kind.name,
        'size': size,
        'count': ?count,
        'width': ?width,
        'height': ?height,
      };
}

/// 一条消息带的几个文件，与它们在磁盘上的文件夹。
@immutable
class Sent {
  const Sent(this.folder, this.files);

  final String folder;
  final List<SentFile> files;

  File file(SentFile f) => File('$folder/${f.name}');
}

/// 选好、还没发出的一个文件。[source] 是它现在的位置。
typedef PickedFile = ({File source, SentFile info});

enum UnreadableFile { tooLarge, legacyOffice, unsupported, broken }

class UnreadableFileException implements Exception {
  const UnreadableFileException(this.reason, this.name);

  final UnreadableFile reason;
  final String name;

  @override
  String toString() => '$name：${reason.name}';
}

/// 看一个选来的文件是哪一种、有几页。读不了的抛 [UnreadableFileException]。
Future<PickedFile> inspectFile(File source, {required String name}) async {
  Never fail(UnreadableFile reason) => throw UnreadableFileException(reason, name);
  final size = await source.length();
  if (size > maxSentBytes) fail(UnreadableFile.tooLarge);
  final bytes = await source.readAsBytes();
  SentFile info(SentKind kind, {int? count}) => SentFile(name: name, kind: kind, size: size, count: count);
  try {
    switch (kindOf(bytes)) {
      case FileKind.image:
        final (:width, :height) = await imageSize(bytes);
        return (source: source, info: SentFile(name: name, kind: SentKind.image, size: size, width: width, height: height));
      case FileKind.pdf:
        return (source: source, info: info(SentKind.pdf, count: await pdfPageCount(bytes)));
      case FileKind.office:
        final (kind, count) = await Isolate.run(() {
          final office = _office(bytes);
          return (office.kind, office.count);
        });
        return (source: source, info: info(kind, count: count));
      case FileKind.text:
        if (bytes.isEmpty) fail(UnreadableFile.broken);
        return (source: source, info: info(SentKind.text));
      case FileKind.other:
        final legacy = bytes.length > 4 && bytes[0] == 0xD0 && bytes[1] == 0xCF && bytes[2] == 0x11 && bytes[3] == 0xE0;
        // 设了密码的新版文件也是这种外壳。
        final locked = legacy && RegExp(r'\.(docx|xlsx|pptx)$', caseSensitive: false).hasMatch(name);
        fail(locked ? UnreadableFile.broken : legacy ? UnreadableFile.legacyOffice : UnreadableFile.unsupported);
    }
  } on UnreadableFileException {
    rethrow;
  } on Object {
    fail(UnreadableFile.broken);
  }
}

/// 把选好的文件挪进 [folder]，重名的加编号。选来的都是缓存里的副本，与 [folder] 在同一个分区，改名就行；
/// 不在时才复制。
Sent storeFiles(List<PickedFile> picked, String folder) {
  final files = <SentFile>[];
  for (final (:source, :info) in picked) {
    final target = freshFile(folder, info.name);
    try {
      source.renameSync(target.path);
    } on FileSystemException {
      source.copySync(target.path);
    }
    files.add(info.named(target.uri.pathSegments.last));
  }
  return Sent(folder, files);
}

/// 查到的、还没有下载的一个文件（邮件附件、作业附件、课件）。工具给它一个 f_ 编号，web_fetch 按编号下载到 /files。
class RemoteFile {
  const RemoteFile({required this.name, required this.save});

  final String name;

  /// 下载到 [path]。
  final Future<void> Function(String path) save;
}

/// 在 [folder] 里按 [name] 给新文件定一个没被占用的路径，重名时加编号。往 /files 里放东西都从这里取名。
File freshFile(String folder, String name) {
  Directory(folder).createSync(recursive: true);
  final safe = _safeName(name);
  final dot = safe.lastIndexOf('.');
  final (stem, extension) = dot > 0 ? (safe.substring(0, dot), safe.substring(dot)) : (safe, '');
  var file = File('$folder/$safe');
  for (var n = 2; file.existsSync(); n++) {
    file = File('$folder/$stem-$n$extension');
  }
  return file;
}

/// 去掉路径与命令里有特殊意思的字符；太长的截短，留住扩展名。
String _safeName(String name) {
  var out = name.replaceAll(RegExp(r'[\x00-\x1F/\\:*?"<>|]'), '_').trim().replaceFirst(RegExp(r'^\.+'), '');
  if (out.isEmpty) out = 'file';
  // 文件系统按字节限长（255），汉字三个字节。
  final dot = out.lastIndexOf('.');
  final extension = dot > 0 && out.length - dot <= 10 ? out.substring(dot) : '';
  var stem = out.substring(0, out.length - extension.length);
  while (utf8.encode(stem).length > 200) {
    stem = stem.substring(0, stem.length - 1);
  }
  return '$stem$extension';
}

// ---------------------------------------------------------------------------
// 写给模型
// ---------------------------------------------------------------------------

/// 不超过这么多页的 PDF 附全文，扫描页、图表页附页面图。
const _fullPages = 10;

/// 不超过这么多字的附全文。
const _fullChars = 20000;

/// 一条消息里的几个文件，全文加起来至多这么多字，超出的只附开头。
const _messageChars = 40000;

/// 只附开头时附多少。
const _headChars = 2000;
const _headPages = 2;

/// 给模型看的 `<attachments>`，与要附上的图。[images] 为假时当前模型看不了图，图不附，写明。
///
/// 写好就固定下来：它随那条消息留在历史里，每次原样再发。
Future<({String block, List<ToolImage> images})> describeFiles(Sent sent, {required bool images}) async {
  final entries = <String>[];
  final shots = <ToolImage>[];
  final unseen = <String>[];
  var room = _messageChars;
  for (final f in sent.files) {
    final attributes = 'path="${f.path}" size="${sizeText(f.size)}"';
    final bytes = await sent.file(f).readAsBytes();
    if (f.kind == SentKind.image) {
      entries.add('<image $attributes/>');
      final pieces = images ? await _pieces(f.path, bytes) : const <ToolImage>[];
      pieces.isEmpty ? unseen.add(f.path) : shots.addAll(pieces);
      continue;
    }
    final limit = room < _fullChars ? room : _fullChars;
    final String text;
    if (f.kind == SentKind.pdf) {
      final total = f.count!;
      final pages = await readPdf(bytes, last: total <= _fullPages ? total : _headPages, images: images);
      var (text: body, :shown) = pdfText(pages, images: images);
      if (body.length > limit && shown.length > 1) (text: body, :shown) = pdfText(pages.sublist(0, 1), images: images);
      for (final p in shown) {
        if (p.image case final jpeg?) shots.add(ToolImage.file(path: f.path, jpeg: jpeg, piece: '第 ${p.number} 页'));
      }
      text = shown.length == total ? body : '（共 $total 页，以下是前 ${shown.length} 页）\n$body';
    } else {
      final body = f.kind == SentKind.text ? decodeText(bytes) : await Isolate.run(() => _office(bytes).text());
      text = body.length <= limit ? body : '（全文 ${body.length} 字，以下是开头）\n${body.substring(0, _headChars)}';
    }
    room = room > text.length ? room - text.length : 0;
    final count = switch ((f.kind, f.count)) {
      (SentKind.pdf || SentKind.slides, final n?) => ' pages="$n"',
      (SentKind.sheet, final n?) => ' sheets="$n"',
      _ => '',
    };
    entries.add('<file $attributes$count>\n${withoutReminders(text.trim())}\n</file>');
  }
  if (unseen.isNotEmpty) {
    entries.add('当前模型不支持图片理解，以下图片没有附上内容：${unseen.join('、')}。不要猜测图片内容。'
        '仍可以把它们填入表单、报修单和邮件的附件栏。');
  }
  return (block: '<attachments>\n${entries.join('\n')}\n</attachments>', images: shots);
}

/// 「82 KB」「1.2 MB」。
String sizeText(int bytes) => bytes < 1024 * 1024
    ? '${(bytes / 1024).ceil()} KB'
    : '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';

/// 一张图缩好的几段。解不开的为空。
Future<List<ToolImage>> _pieces(String path, Uint8List bytes) async {
  final shrunk = await shrinkImage(bytes);
  if (shrunk == null) return const [];
  final count = shrunk.pieces.length;
  return [
    for (final (i, jpeg) in shrunk.pieces.indexed)
      ToolImage.file(path: path, jpeg: jpeg, piece: count == 1 ? null : '第 ${i + 1}/$count 段'),
  ];
}

/// Office 文件是哪一种、几页（几个工作表）、写成文字是什么样。压缩包打不开的抛出；打得开、内容读不出来的照样
/// 收下，由模型用 python 打开。
({SentKind kind, int? count, String Function() text}) _office(Uint8List bytes) {
  try {
    return _parseOffice(bytes);
  } on Object {
    final zip = ZipDecoder().decodeBytes(bytes);
    for (final (path, kind) in const [
      ('word/document.xml', SentKind.word),
      ('ppt/presentation.xml', SentKind.slides),
      ('xl/workbook.xml', SentKind.sheet),
    ]) {
      // 解压一次：内容坏了的也算打不开。
      if (zip.findFile(path)?.content.isNotEmpty ?? false) {
        return (kind: kind, count: null, text: () => '没能提取出文字，用 python 打开这个文件。');
      }
    }
    rethrow;
  }
}

({SentKind kind, int? count, String Function() text}) _parseOffice(Uint8List bytes) {
  final names = latin1.decode(Uint8List.sublistView(bytes, bytes.length > 65536 ? bytes.length - 65536 : 0));
  if (names.contains('word/document.xml')) {
    final doc = readDocx(bytes);
    return (kind: SentKind.word, count: null, text: () => doc.lines.map((l) => l.text).join('\n'));
  }
  if (names.contains('ppt/presentation.xml')) {
    final pages = readPptx(bytes);
    return (
      kind: SentKind.slides,
      count: pages.length,
      text: () => [
            for (final (i, p) in pages.indexed) ['[第 ${i + 1} 页]', ...p.lines.map((l) => l.text)].join('\n'),
          ].join('\n\n'),
    );
  }
  final sheets = readXlsx(bytes);
  return (
    kind: SentKind.sheet,
    count: sheets.length,
    text: () => [for (final s in sheets) '[工作表 ${s.name}，${s.rows.length} 行]\n${sheetCsv(s)}'].join('\n'),
  );
}
