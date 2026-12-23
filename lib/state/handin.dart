/// 存在本机的要交的材料：读、改、存盘，以及正在发出的那几封。规则在 `handin/`。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agenda/agenda.dart';
import '../agent/mail_draft.dart';
import '../handin/handin.dart';
import '../handin/handin_book.dart';
import '../systems/cache.dart';
import 'agenda.dart' show TodoSource;
import 'assistant.dart' show assistantClockProvider;
import 'mail.dart';

/// 存在哪。
abstract interface class HandinStore {
  /// 没存过是空的；存着却读不懂要抛，不能当成空的。
  Future<HandinBook> read();
  Future<void> write(HandinBook book);
  Future<void> clear();
}

class FileHandinStore implements HandinStore {
  FileHandinStore(this._files);

  final JsonCache _files;

  static const _key = 'book';

  @override
  Future<HandinBook> read() async {
    final stored = await _files.read(_key);
    return stored == null ? const HandinBook() : decodeHandins(stored.value);
  }

  @override
  Future<void> write(HandinBook book) => _files.write(_key, encodeHandins(book));

  @override
  Future<void> clear() => _files.clear();
}

class MemoryHandinStore implements HandinStore {
  MemoryHandinStore([this.book = const HandinBook()]);

  HandinBook book;

  @override
  Future<HandinBook> read() async => book;

  @override
  Future<void> write(HandinBook book) async => this.book = book;

  @override
  Future<void> clear() async => book = const HandinBook();
}

/// 正式运行时由 `services.dart` 换成磁盘上的；没换（测试里）只在内存中。
final handinStoreProvider = Provider<HandinStore>((ref) => MemoryHandinStore(), name: 'handinStore');

final handinBookProvider = AsyncNotifierProvider<HandinBookController, HandinBook>(
  HandinBookController.new,
  name: 'handinBook',
  // 文件读坏了，重试也还是坏的。
  retry: (_, _) => null,
);

class HandinBookController extends AsyncNotifier<HandinBook> {
  Future<void> _tail = Future.value();

  @override
  Future<HandinBook> build() => ref.watch(handinStoreProvider).read();

  /// 一个接一个地改：先存盘、再改界面上的，存不下去就抛。每次从盘上的改起，因为分享窗口
  /// 在另一份容器里也会加。
  Future<HandinBook> _edit(HandinBook Function(HandinBook book) edit) {
    final done = _tail.then((_) async {
      await future;
      final old = await ref.read(handinStoreProvider).read();
      final next = edit(old);
      if (!identical(next, old)) await ref.read(handinStoreProvider).write(next);
      if (ref.mounted) state = AsyncData(next);
      return next;
    });
    _tail = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  /// 回到前台时重读一遍：分享窗口可能加过。
  Future<void> reread() => _edit((book) => book);

  /// 加一件，交回编号。
  Future<String> add(Handin Function(String id) make) async => (await _edit((book) => book.add(make))).handins.keys.last;

  /// 改一件；已经删掉的不管。
  Future<void> change(String id, Handin Function(Handin handin) edit) => _edit((book) => switch (book.handins[id]) {
        final h? => book.put(edit(h)),
        null => book,
      });

  /// 删一件，交回删掉的那份，撤销时用 [restore] 放回来。
  Future<Handin?> remove(String id) async {
    Handin? removed;
    await _edit((book) {
      removed = book.handins[id];
      return removed == null ? book : book.remove(id);
    });
    return removed;
  }

  Future<void> restore(Handin handin) => _edit((book) => book.put(handin));
}

/// 没交的在待办页各占一行，交了归到已完成。
final handinTodoSource = TodoSource(
  id: AgendaSource.handin,
  todos: _todosProvider,
  stored: _todosProvider,
  failed: (l10n) => l10n.handinTodosFailed,
  retry: (container) => container.invalidate(handinBookProvider),
  moveDues: (container, dues) async {
    final book = container.read(handinBookProvider.notifier);
    for (final MapEntry(:key, :value) in dues.entries) {
      await book.change(key.substring(AgendaSource.handin.length + 1), (h) => h.copyWith(due: () => value));
    }
  },
);

/// [Handin.id] 在待办里的编号。
String handinTodoId(String handin) => '${AgendaSource.handin}:$handin';

final _todosProvider = Provider<AsyncValue<List<AgendaTodo>>>(
  (ref) => ref.watch(handinBookProvider).whenData((book) => [
        for (final h in book.handins.values)
          AgendaTodo(
            id: handinTodoId(h.id),
            title: h.title,
            source: AgendaSource.handin,
            about: [?h.course],
            open: AgendaSource.handin,
            openId: h.id,
            can: const {AgendaCan.hide},
            due: h.due,
            doneAt: h.records.lastOrNull?.at,
            origin: h.origin,
          ),
      ]),
  name: 'handinTodos',
);

/// 按了发送的几封，按 [Handin.id]。离开提交页也照样发完，发出后在这里记一笔。
final handinSendsProvider = Provider<HandinSends>(HandinSends.new, name: 'handinSends');

class HandinSends {
  HandinSends(this._ref);

  final Ref _ref;
  late final _drafts = MailDrafts(_ref.read(mailDeskProvider));
  final _current = <String, MailDraft>{};

  /// 正在倒数或正在发出的那一封。
  MailDraft? of(String id) => switch (_current[id]) {
        final d? when d.state == MailDraftState.waiting || d.state == MailDraftState.sending => d,
        _ => null,
      };

  /// 用户按了发送：开始倒数。只由提交页调。
  MailDraft send(HandinDraft ready, {required String account}) {
    final id = ready.handin.id;
    if (of(id) case final going?) return going;
    final draft = _drafts.create(
      account: account,
      to: ready.to,
      cc: ready.cc,
      subject: ready.subject,
      body: ready.body,
    );
    ready.files.forEach(draft.attach);
    late final void Function() watch;
    watch = () {
      if (draft.state != MailDraftState.sent) return;
      draft.removeListener(watch);
      final record = HandinRecord(
        at: _ref.read(assistantClockProvider)(),
        account: account,
        to: draft.to,
        cc: draft.cc,
        subject: draft.subject,
        files: [for (final f in draft.files) (name: f.name, size: f.size)],
      );
      unawaited(_ref
          .read(handinBookProvider.notifier)
          .change(id, (h) => h.copyWith(records: [...h.records, record])));
    };
    draft.addListener(watch);
    _current[id] = draft;
    return draft..send();
  }
}
