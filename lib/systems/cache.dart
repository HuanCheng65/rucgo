import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 一段存在磁盘上的 JSON，以及它是什么时候取回来的。
class Cached<T> {
  const Cached({required this.value, required this.fetchedAt});

  final T value;
  final DateTime fetchedAt;

  Cached<R> map<R>(R Function(T) f) =>
      Cached(value: f(value), fetchedAt: fetchedAt);
}

/// 把接口原样返回的那段 JSON 存到磁盘，下次没网时还能拿出来。
///
/// **不是给什么数据都用的。**门槛是两条同时成立：变化很慢，而且没有它这一页就
/// 什么都做不了。课表符合——一学期改不了几次，而最需要它的时刻恰恰是早上在教学楼
/// 里信号不好的时候。通知与预约反过来，一份过期的比没有更坏，不要缓存。
///
/// 校历也在此列，虽然它看着只是标注。没有那几条备注，十月一日那一格照样排着星期
/// 四的课，而没网的时候表还是会照常画出来——备注是这张表对不对的一部分，不是装饰。
///
/// **存的是接口的原始返回，不是解析后的对象。**解析规则改了，旧缓存跟着按新规则
/// 读；存成对象的话，模型每加一个字段就得同时管一次迁移。代价是旧版本写下的缓存
/// 若与新解析器不兼容，读的时候会抛——那时错误会照常显示出来，不会被当成「没有
/// 缓存」悄悄咽掉。
class JsonCache {
  JsonCache(this._dir);

  final Directory _dir;

  /// 按键串行写盘：同一份缓存并发写时不互相覆盖临时文件、也不出现重命名撞车。
  final _writes = <String, Future<void>>{};
  static var _seq = 0;

  /// 打开一个按名字分开的缓存目录，如 `graduate`。给了 [base] 就直接用，不再重复向
  /// 平台查应用目录。
  static Future<JsonCache> open(String name, {Directory? base}) async {
    final root = base ?? await getApplicationSupportDirectory();
    final dir = Directory('${root.path}/cache/$name');
    await dir.create(recursive: true);
    return JsonCache(dir);
  }

  File _file(String key) => File('${_dir.path}/$key.json');

  /// 读一份缓存。没存过返回 null。
  Future<Cached<Object?>?> read(String key) async {
    final file = _file(key);
    if (!await file.exists()) return null;

    final envelope = jsonDecode(await file.readAsString());
    if (envelope is! Map<String, dynamic>) {
      throw FormatException('缓存 $key 的顶层是 ${envelope.runtimeType}，不是对象');
    }
    final fetchedAt = DateTime.tryParse('${envelope['fetchedAt']}');
    if (fetchedAt == null) {
      throw FormatException('缓存 $key 里的 fetchedAt 读不出来：${envelope['fetchedAt']}');
    }
    return Cached(value: envelope['body'], fetchedAt: fetchedAt);
  }

  /// 写一份缓存，覆盖同名的旧份。
  ///
  /// 先写唯一的临时文件再改名，且按键排队：写到一半被杀掉留下的是完整的旧份，并发
  /// 写同一个键也不会争抢同一个临时文件。
  Future<void> write(String key, Object? body, {DateTime? at}) {
    final previous = _writes[key] ?? Future<void>.value();
    final next = previous.then((_) async {
      final envelope = jsonEncode({
        'fetchedAt': (at ?? DateTime.now()).toIso8601String(),
        'body': body,
      });

      final file = _file(key);
      final temp = File('${file.path}.$pid.${++_seq}.writing');
      try {
        await temp.writeAsString(envelope, flush: true);
        await temp.rename(file.path);
      } catch (_) {
        if (await temp.exists()) await temp.delete();
        rethrow;
      }
    });
    final settled = next.then((_) {}, onError: (Object _) {});
    _writes[key] = settled;
    settled.whenComplete(() {
      if (identical(_writes[key], settled)) _writes.remove(key);
    });
    return next;
  }

  /// 删掉一份。没存过就什么都不做。
  Future<void> remove(String key) async {
    final file = _file(key);
    if (await file.exists()) await file.delete();
  }

  /// 删掉这个目录下存的全部内容。换了身份时用：上一个身份的课表、校历留在
  /// 磁盘上，新身份打开时会先被当成「旧的」画出来。
  Future<void> clear() async {
    if (!await _dir.exists()) return;
    await for (final entry in _dir.list()) {
      await entry.delete(recursive: true);
    }
  }
}
