/// 存在本机的那份 OBE 记录：读、改、存盘。内容见 `courses/obe_book.dart`。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../courses/obe_book.dart';
import '../systems/cache.dart';

/// 存在哪。
abstract interface class ObeStore {
  /// 没存过是空的；存着却读不懂要抛，不能当成空的。
  Future<ObeBook> read();
  Future<void> write(ObeBook book);
  Future<void> clear();
}

class FileObeStore implements ObeStore {
  FileObeStore(this._files);

  final JsonCache _files;

  static const _key = 'book';

  @override
  Future<ObeBook> read() async {
    final stored = await _files.read(_key);
    return stored == null ? const ObeBook() : ObeBook.fromJson(stored.value);
  }

  @override
  Future<void> write(ObeBook book) => _files.write(_key, book.toJson());

  @override
  Future<void> clear() => _files.clear();
}

class MemoryObeStore implements ObeStore {
  MemoryObeStore([this.book = const ObeBook()]);

  ObeBook book;

  @override
  Future<ObeBook> read() async => book;

  @override
  Future<void> write(ObeBook book) async => this.book = book;

  @override
  Future<void> clear() async => book = const ObeBook();
}

/// 正式运行时由 `services.dart` 换成磁盘上的；没换（测试里）只在内存中。
final obeStoreProvider = Provider<ObeStore>((ref) => MemoryObeStore(), name: 'obeStore');

final obeBookProvider = AsyncNotifierProvider<ObeBookController, ObeBook>(
  ObeBookController.new,
  name: 'obeBook',
  // 文件读坏了，重试也还是坏的。
  retry: (_, _) => null,
);

class ObeBookController extends AsyncNotifier<ObeBook> {
  Future<void> _tail = Future.value();

  @override
  Future<ObeBook> build() => ref.watch(obeStoreProvider).read();

  /// 一个接一个地改：先存盘、再改界面上的，存不下去就抛。
  Future<void> edit(ObeBook Function(ObeBook book) change) {
    final done = _tail.then((_) async {
      final old = await future;
      final next = change(old);
      if (identical(next, old)) return;
      await ref.read(obeStoreProvider).write(next);
      if (ref.mounted) state = AsyncData(next);
    });
    _tail = done.then((_) {}, onError: (Object _) {});
    return done;
  }
}
