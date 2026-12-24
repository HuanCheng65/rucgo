import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../net/http_client.dart';

/// 把文件下载到应用私有目录。
///
/// 通知附件与网页里点出来的下载都走这里。用本应用的 HTTP 客户端而不是让系统去
/// 下：Cookie 罐是同一个，需要登录态的文件也取得到。
class Downloads {
  Downloads(this._http);

  final RucHttp _http;

  /// 下载 [url]，落盘为 [name]，返回该文件。已经下过就直接返回，不重复下载。
  ///
  /// [name] 由调用方给定且必须是安全的磁盘文件名——服务端给的显示名里常有全角
  /// 冒号、斜杠一类不能做文件名的字符，那种名字只用于界面显示。
  ///
  /// [referer] 是点下载的那一页，见 [RucHttp.download]。
  ///
  /// [onProgress] 收到已下载与总共的字节数；服务端没给长度时总数为 -1。
  Future<File> fetch(Uri url,
      {required String name,
      Uri? referer,
      void Function(int received, int total)? onProgress}) async {
    final dir = await _dir();
    await dir.create(recursive: true);

    final target = File('${dir.path}/$name');
    if (await target.exists()) return target;

    await _http.download(url, target.path, onProgress: onProgress, referer: referer);
    return target;
  }

  /// [name] 这个文件是否已经下过。
  Future<bool> has(String name) async =>
      File('${(await _dir()).path}/$name').exists();

  /// 删掉下载过的全部文件。清理缓存、退出登录时用。
  Future<void> clear() async {
    final dir = await _dir();
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  static Future<Directory> _dir() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/downloads');

  /// 给网页里点出来的下载起一个磁盘文件名。
  ///
  /// 这类下载只有服务端建议的显示名可用，而它既可能带非法字符也可能重名。用地址
  /// 的哈希作主体保证不撞车，只从建议名里取扩展名——系统靠扩展名决定用什么打开。
  static String diskNameFor(Uri url, String? suggested) {
    final dot = (suggested ?? '').lastIndexOf('.');
    final extension = dot < 0 ? '' : suggested!.substring(dot);
    return '${url.toString().hashCode.toRadixString(16)}$extension';
  }
}
