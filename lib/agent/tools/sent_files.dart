/// 把对话的 /files 里的文件（用户发来的，或 web_fetch 下载的）交给表单、报修单和邮件的附件栏。
library;

import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:image/image.dart' as img;

import '../tool.dart';

const _root = '/files/';

/// 附件栏的值：一个路径或几个路径。空着的给空数组。
List<String> filePaths(Object? value, String name) => switch (value) {
  null || '' => const [],
  final String s => [s.trim()],
  final List l when l.every((e) => e is String) => [for (final e in l) (e as String).trim()],
  _ => throw ToolArgumentError('$name的值应是 /files/ 下的路径，或路径的数组'),
};

/// 看上去是附件栏的值。
bool looksLikeFiles(Object? value) => switch (value) {
  final String s => s.trim().startsWith(_root),
  final List l => l.isNotEmpty && l.every((e) => e is String && e.trim().startsWith(_root)),
  _ => false,
};

/// [path] 是 /files 里的哪个文件。找不到时抛 [ToolArgumentError]，列出现有的。
File sentFile(ToolContext context, String path) {
  final folder = context.workspace?.filesPath;
  final name = path.startsWith(_root) ? path.substring(_root.length) : '';
  if (folder != null && name.isNotEmpty && !name.contains('/') && name != '..') {
    final file = File('$folder/$name');
    if (file.existsSync()) return file;
  }
  final have = [
    if (folder != null && Directory(folder).existsSync())
      for (final e in Directory(folder).listSync())
        if (e is File) '$_root${e.uri.pathSegments.last}',
  ]..sort();
  throw ToolArgumentError('没有「$path」这个文件。${have.isEmpty ? '用户还没有发来文件，附件栏请留空。' : '/files 中的文件有：${have.join('、')}'}');
}

/// 交给学校系统的照片：重新编码，去掉拍摄时间、地点这些附带的信息，方向摆正；HEIC 这类
/// 学校系统不认的换成 JPEG。长边超过 [edge] 的缩小。其他文件原样。
///
/// 换过的放在临时文件夹里，由系统清理。
Future<({File file, String name})> forSchool(File file, {int? edge}) async {
  final name = file.uri.pathSegments.last;
  final dot = name.lastIndexOf('.');
  final extension = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  if (!const {'jpg', 'jpeg', 'heic', 'heif', 'webp', 'avif'}.contains(extension)) return (file: file, name: name);
  final bytes = await file.readAsBytes();
  final jpeg = await Isolate.run(() => _reencode(bytes, edge)) ?? await _viaSystem(bytes, edge);
  if (jpeg == null) throw ToolArgumentError('「$name」打不开，换一张照片');
  final to = '${name.substring(0, dot)}.${extension == 'jpeg' ? extension : 'jpg'}';
  final folder = await Directory.systemTemp.createTemp('remi-photo-');
  return (file: await File('${folder.path}/$to').writeAsBytes(jpeg), name: to);
}

Uint8List? _reencode(Uint8List bytes, int? edge) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  var image = img.bakeOrientation(decoded);
  if (edge != null && (image.width > edge || image.height > edge)) {
    image = img.copyResize(
      image,
      width: image.width >= image.height ? edge : null,
      height: image.width >= image.height ? null : edge,
      interpolation: img.Interpolation.average,
    );
  }
  image.exif = img.ExifData();
  return img.encodeJpg(image, quality: 90);
}

/// image 包不认的（HEIC）交给系统解码。
Future<Uint8List?> _viaSystem(Uint8List bytes, int? edge) async {
  final Uint8List png;
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    codec.dispose();
    png = data!.buffer.asUint8List();
  } on Object {
    return null;
  }
  return Isolate.run(() => _reencode(png, edge));
}
