import 'dart:io';

import 'package:flutter/services.dart';

/// 放进系统「下载」目录里的一个文件。
class PublicDownload {
  const PublicDownload({required this.uri, required this.name, this.mime});

  /// MediaStore 给的 content:// 地址，打开文件靠它。
  final String uri;

  /// 落盘后的文件名。重名时系统会改成「名字 (1).pdf」这样，与原名不一定相同。
  final String name;
  final String? mime;
}

/// 系统的「下载」目录（安卓 10 起经 MediaStore，不需要存储权限），原生一侧见
/// android/.../DownloadsChannel.kt。
class PublicDownloads {
  const PublicDownloads._();

  static const _channel = MethodChannel('rucgo/downloads');

  /// 把已经下好的 [file] 复制进「下载」，名为 [name]。
  ///
  /// 安卓 10 以下或不是安卓时返回 null，调用方把文件留在原处。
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
      uri: saved['uri']!,
      name: saved['name'] ?? name,
      mime: saved['mime'],
    );
  }

  /// 交给系统里能打开它的应用。没有这样的应用时返回 false。
  static Future<bool> open(PublicDownload download) async =>
      await _channel.invokeMethod<bool>('open', {
        'uri': download.uri,
        'mime': download.mime,
      }) ??
      false;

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
