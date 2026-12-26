/// 下载过的图片存在手机上，下次打开 App 不用再下（[NetworkImage] 只留在内存里）。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

import 'traffic.dart';

/// 存图片的文件夹，一张一个文件，名字由网址算出。放在临时文件夹里，手机空间不够时系统会清。
class ImageFiles {
  ImageFiles(this._directory, {this.limit = 100 * 1024 * 1024});

  final Future<Directory> Function() _directory;

  /// 总共最多占这么多，超出时先删存得最早的。
  final int limit;

  /// 过了这么久再下一次：同一个网址的图偶尔会换。
  static const maxAge = Duration(days: 14);

  var _tidied = false;

  Future<File> _file(Uri url) async =>
      File('${(await _directory()).path}/${sha1.convert(url.toString().codeUnits)}');

  /// 存着的图片。[stale] 为真时过了期的也给，取不到新的时候用。
  Future<Uint8List?> read(Uri url, {bool stale = false}) async {
    try {
      final file = await _file(url);
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      if (!stale && DateTime.now().difference(stat.modified) > maxAge) return null;
      return await file.readAsBytes();
    } on Exception {
      return null;
    }
  }

  /// 存不下来就算了，图片照样显示。
  Future<void> write(Uri url, Uint8List bytes) async {
    try {
      final file = await _file(url);
      await file.parent.create(recursive: true);
      // 写完再改名，中途停下不会留半张图。
      final part = File('${file.path}.part');
      await part.writeAsBytes(bytes);
      await part.rename(file.path);
      if (_tidied) return;
      _tidied = true;
      await _tidy(file.parent);
    } on Exception {
      return;
    }
  }

  Future<void> remove(Uri url) async {
    try {
      await (await _file(url)).delete();
    } on Exception {
      return;
    }
  }

  Future<void> _tidy(Directory directory) async {
    final files = [
      await for (final entry in directory.list())
        if (entry is File) (file: entry, stat: await entry.stat()),
    ]..sort((a, b) => b.stat.modified.compareTo(a.stat.modified));
    var total = 0;
    for (final (:file, :stat) in files) {
      total += stat.size;
      if (total > limit) await file.delete();
    }
  }
}

final imageFiles = ImageFiles(() async => Directory('${(await getTemporaryDirectory()).path}/images'));

/// 与 [NetworkImage] 用法相同，先看手机上有没有存着。
@immutable
class DiskNetworkImage extends ImageProvider<DiskNetworkImage> {
  const DiskNetworkImage(this.url, {this.files});

  final Uri url;
  final ImageFiles? files;

  static final _client = HttpClient()..autoUncompress = false;

  /// 正在下的：同一张图的缩略图和大图一起要时只下一次。
  static final _loading = <Uri, Future<Uint8List>>{};

  @override
  Future<DiskNetworkImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(DiskNetworkImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
        codec: _load(decode),
        scale: 1,
        debugLabel: url.toString(),
      );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final files = this.files ?? imageFiles;
    Future<ui.Codec> show(Uint8List bytes) async => decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    try {
      if (await files.read(url) case final kept?) {
        try {
          return await show(kept);
        } on Exception {
          await files.remove(url);
        }
      }
      final Uint8List bytes;
      try {
        bytes = await (_loading[url] ??= _download().whenComplete(() {
          // 不能把取出来的那个 Future 交回去：它就是自己，会一直等。
          _loading.remove(url);
        }));
      } on Exception {
        if (await files.read(url, stale: true) case final old?) return await show(old);
        rethrow;
      }
      // 解得开才存：要登录时有的网站照样回 200，给的是一张网页。
      final codec = await show(bytes);
      unawaited(files.write(url, bytes));
      return codec;
    } on Object {
      // 与 NetworkImage 一样，失败的不留在内存里，下次还会再取。
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  Future<Uint8List> _download() async {
    var client = _client;
    assert(() {
      if (debugNetworkImageHttpClientProvider case final provided?) client = provided();
      return true;
    }());
    final response = await (await client.getUrl(url)).close();
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw NetworkImageLoadException(statusCode: response.statusCode, uri: url);
    }
    final bytes = await consolidateHttpClientResponseBytes(response);
    if (bytes.isEmpty) throw Exception('图片是空的：$url');
    unawaited(trafficLog.add(TrafficUse.picture, sent: 0, received: bytes.length));
    return bytes;
  }

  @override
  bool operator ==(Object other) => other is DiskNetworkImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}
