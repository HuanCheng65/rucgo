/// 存在本机的日程与待办：读、改、存盘。规则在 `agenda/book.dart`，这里只管次序与落盘。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agenda/book.dart';
import '../agenda/book_json.dart';
import '../systems/cache.dart';

/// 存在哪。
abstract interface class AgendaStore {
  /// 没存过是空的；存着却读不懂要抛，不能当成空的。
  Future<AgendaBook> read();
  Future<void> write(AgendaBook book);
  Future<void> clear();
}

class FileAgendaStore implements AgendaStore {
  FileAgendaStore(this._files);

  final JsonCache _files;

  static const _key = 'book';

  @override
  Future<AgendaBook> read() async {
    final stored = await _files.read(_key);
    return stored == null ? const AgendaBook() : decodeBook(stored.value);
  }

  @override
  Future<void> write(AgendaBook book) => _files.write(_key, encodeBook(book));

  @override
  Future<void> clear() => _files.clear();
}

class MemoryAgendaStore implements AgendaStore {
  MemoryAgendaStore([this.book = const AgendaBook()]);

  AgendaBook book;

  @override
  Future<AgendaBook> read() async => book;

  @override
  Future<void> write(AgendaBook book) async => this.book = book;

  @override
  Future<void> clear() async => book = const AgendaBook();
}

/// 正式运行时由 `services.dart` 换成磁盘上的；没换（测试里）只在内存中。
final agendaStoreProvider = Provider<AgendaStore>((ref) => MemoryAgendaStore(), name: 'agendaStore');

final agendaBookProvider = AsyncNotifierProvider<AgendaBookController, AgendaBook>(
  AgendaBookController.new,
  name: 'agendaBook',
  // 文件读坏了，重试也还是坏的。
  retry: (_, _) => null,
);

class AgendaBookController extends AsyncNotifier<AgendaBook> {
  Future<void> _tail = Future.value();

  @override
  Future<AgendaBook> build() => ref.watch(agendaStoreProvider).read();

  /// 一个接一个地改：上一次存完才轮到下一次，不会互相盖掉。
  ///
  /// 先存盘、再改界面上的：存不下去就抛，界面停在原来的样子。读坏了的时候一律改不了，
  /// 免得用一份空的把原来的盖掉。
  Future<T> _edit<T>(T Function(AgendaBook book) edit, AgendaBook Function(T result) bookOf) {
    final done = _tail.then((_) async {
      await future;
      // 从盘上的改起：自动任务在后台的那份容器里也会改，这里存着的可能旧了。
      final old = await ref.read(agendaStoreProvider).read();
      final result = edit(old);
      final next = bookOf(result);
      if (!identical(next, old)) {
        await ref.read(agendaStoreProvider).write(next);
        if (ref.mounted) state = AsyncData(next);
      }
      return result;
    });
    _tail = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  /// 回到前台时重读一遍：App 没开着时，后台的自动任务可能改过。
  Future<void> reread() {
    final done = _tail.then((_) async {
      final now = await ref.read(agendaStoreProvider).read();
      if (ref.mounted) state = AsyncData(now);
    });
    _tail = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  /// 做完 [changes]，全部生效或全部不生效。
  Future<AgendaResult> change(List<AgendaChange> changes, {required StartsOf starts}) =>
      _edit((book) => book.apply(changes, now: DateTime.now(), starts: starts), (r) => r.book);

  /// 课调走以后，跟着日程走的截止重新算过，存下来：那一刻过去以后要停在最后算出的时刻。
  Future<void> refreshDues(AgendaBook Function(AgendaBook book) refresh) => _edit<AgendaBook>(refresh, (book) => book);
}
