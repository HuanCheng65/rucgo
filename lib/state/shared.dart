import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 别的应用经「问 Remi」分享来的文件，由安卓的 AskRemiActivity 复制在缓存里，按分享时的先后。
///
/// [id] 只认数字：打开 App 的地址别的应用也能拼，不能让它指到别的文件夹。
Future<List<({File file, String name})>> sharedFiles(String id, {Directory? cache}) async {
  if (!RegExp(r'^\d+$').hasMatch(id)) return const [];
  final folder = Directory('${(cache ?? await getTemporaryDirectory()).path}/shared/$id');
  final files = <({File file, String name})>[];
  for (var i = 0; i < 9; i++) {
    final one = Directory('${folder.path}/$i');
    if (!await one.exists()) continue;
    await for (final f in one.list(followLinks: false)) {
      if (f is File) files.add((file: f, name: f.uri.pathSegments.last));
    }
  }
  return files;
}
