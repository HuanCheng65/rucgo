/// 「有什么是新的」：一类会更新的东西（成绩，以后可能是通知、考试安排），与某个
/// 时刻记下的样子比，找出新增与变化。
///
/// 不同的用处各记各的**游标**：「新成绩」磁贴用 `seen`（打开成绩页时前移），以后
/// 的出分推送用 `notified`（推送过就前移）。比较的办法是同一套，只是游标不同。
///
/// 游标里只存每一项的键与内容指纹（内容的哈希），**不存内容本身**：成绩这类东西
/// 不该因为要比较就落在磁盘上。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 被比较的一项：认人用的键，与代表内容的指纹。
abstract interface class Watched {
  /// 同一项在前后两次取回时的同一个键，如「2026-2027-1|数据结构|首修」。
  String get watchKey;

  /// 决定「变没变」的那部分内容，如成绩那一栏。
  String get watchContent;
}

/// 内容指纹：取 SHA-1 的前 16 个十六进制字符，足够分辨，又不可读回原文。
String fingerprint(String content) =>
    sha1.convert(utf8.encode(content)).toString().substring(0, 16);

/// 某个时刻记下的样子：键 → 指纹。
typedef WatchCursor = Map<String, String>;

WatchCursor cursorOf(Iterable<Watched> items) =>
    {for (final item in items) item.watchKey: fingerprint(item.watchContent)};

/// 与游标比出来的：新出现的，与内容变了的。
class Changes<T extends Watched> {
  const Changes({required this.added, required this.changed});

  const Changes.none()
      : added = const [],
        changed = const [];

  final List<T> added;
  final List<T> changed;

  List<T> get all => [...added, ...changed];
  bool get isEmpty => added.isEmpty && changed.isEmpty;
}

/// [items] 与 [cursor] 比。游标里有、现在没有的不算变化：撤下的东西不需要提醒。
Changes<T> diff<T extends Watched>(List<T> items, WatchCursor cursor) {
  final added = <T>[];
  final changed = <T>[];
  for (final item in items) {
    final before = cursor[item.watchKey];
    if (before == null) {
      added.add(item);
    } else if (before != fingerprint(item.watchContent)) {
      changed.add(item);
    }
  }
  return Changes(added: added, changed: changed);
}

/// 游标存在哪：按「来源.游标」存一份。
abstract interface class WatchStore {
  /// 没记过返回 null——那是第一次，见 [WatchedSource.changes]。
  WatchCursor? read(String source, String cursor);
  Future<void> write(String source, String cursor, WatchCursor value);
}

/// 一个被盯着的来源：名字，与它在 [store] 里的游标。
class WatchedSource<T extends Watched> {
  const WatchedSource(this.name, this.store);

  /// 如 `grades`。
  final String name;
  final WatchStore store;

  /// [items] 相对游标 [cursor] 的变化。
  ///
  /// **第一次（没有游标）把现在的样子当作起点**，返回没有变化：不然一装上就把
  /// 历年的成绩全当成新出的。
  Future<Changes<T>> changes(List<T> items, String cursor) async {
    final saved = store.read(name, cursor);
    if (saved == null) {
      await store.write(name, cursor, cursorOf(items));
      return const Changes.none();
    }
    return diff(items, saved);
  }

  /// 还没有游标时，把 [items] 现在的样子记成起点；有了就不动。
  ///
  /// 平时由 [changes] 在第一次比较时顺手记下。只看不写的地方（[peek]）要靠别处
  /// 先记下起点，不然打开对应页面之前什么变化都看不出来。
  Future<void> start(List<T> items, String cursor) async {
    if (store.read(name, cursor) == null) await store.write(name, cursor, cursorOf(items));
  }

  /// 同 [changes]，但只看不写：没有游标时当作没有变化，也不把现在的样子记成起点。
  /// 给建造途中要用、不能等的地方。
  Changes<T> peek(List<T> items, String cursor) => switch (store.read(name, cursor)) {
        final saved? => diff(items, saved),
        null => const Changes.none(),
      };

  /// 把游标前移到 [items] 现在的样子（看过了、推送过了）。
  Future<void> advance(List<T> items, String cursor) =>
      store.write(name, cursor, cursorOf(items));
}
