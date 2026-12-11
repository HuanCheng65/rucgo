import 'dart:io';

import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';

/// 放进系统「下载」目录里的一个文件。
class PublicDownload {
  const PublicDownload({this.uri, this.path, required this.name, this.mime});

  /// 安卓 10 起 MediaStore 给的 content:// 地址，打开文件靠它。
  final String? uri;

  /// 安卓 9 及以下直接写进 Download 文件夹，只有路径。
  final String? path;

  /// 列表里去重用。
  String get key => uri ?? path!;

  /// 落盘后的文件名。重名时系统会改成「名字 (1).pdf」这样，与原名不一定相同。
  final String name;
  final String? mime;
}

/// 系统的「下载」目录，原生一侧见 android/.../DownloadsChannel.kt。安卓 10 起经
/// MediaStore，不需要存储权限；更早的系统第一次保存时申请存储权限。
class PublicDownloads {
  const PublicDownloads._();

  static const _channel = MethodChannel('rucgo/downloads');

  /// 把已经下好的 [file] 复制进「下载」，名为 [name]。
  ///
  /// 不是安卓、或安卓 9 及以下用户没给存储权限时返回 null，调用方把文件留在原处。
  static Future<PublicDownload?> save(
    File file, {
    required String name,
    String? mime,
  }) async {
    if (!Platform.isAndroid) return null;
    final saved = await _channel.invokeMapMethod<String, String>('save', {
      'path': file.path,
      'name': name,
      'mime': mime,
    });
    if (saved == null) return null;
    return PublicDownload(
      uri: saved['uri'],
      path: saved['path'],
      name: saved['name'] ?? name,
      mime: saved['mime'],
    );
  }

  /// 交给系统里能打开它的应用。没有这样的应用时返回 false。
  static Future<bool> open(PublicDownload download) async {
    final uri = download.uri;
    if (uri == null) {
      final result = await OpenFilex.open(download.path!, type: download.mime);
      return result.type == ResultType.done;
    }
    return await _channel.invokeMethod<bool>('open', {
          'uri': uri,
          'mime': download.mime,
        }) ??
        false;
  }

  /// 服务端建议的文件名里不能做文件名的字符换掉，空名给个兜底。
  static String safeName(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim();
    return cleaned.isEmpty || cleaned == '.' || cleaned == '..'
        ? 'download'
        : cleaned;
  }
}
