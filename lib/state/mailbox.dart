/// 用户自己看的邮箱：各文件夹取到的邮件、标记与移动、写信用的几项设置。
///
/// 与给 Remi 用的 `MailDesk.search` 分开：文件夹、时间范围、不查看的发件人是限制 Remi 的，不限制
/// 用户自己。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mailbox.dart';
import '../systems/cache.dart';
import 'dependencies.dart' show preferencesProvider;
import 'mail.dart';

// ---------------------------------------------------------------------------
// 设置
// ---------------------------------------------------------------------------

abstract final class MailboxKeys {
  static const prefs = 'mail.prefs';

  /// 各邮箱通知到了哪一封，后台用。
  static const notified = 'mail.notified';

  static const all = {prefs, notified};
}

@immutable
class MailPrefs {
  const MailPrefs({
    this.sender,
    this.signature = '',
    this.todo,
    this.fold = true,
    this.waiting = true,
    this.translate = false,
    this.notify = const {},
    this.searches = const [],
    this.kept = const [],
    this.left = const {},
  });

  factory MailPrefs.decode(String? text) {
    if (text == null) return const MailPrefs();
    final json = jsonDecode(text) as Map<String, dynamic>;
    return MailPrefs(
      sender: json['sender'] as String?,
      signature: json['signature'] as String? ?? '',
      todo: json['todo'] as bool?,
      fold: json['fold'] as bool? ?? true,
      waiting: json['waiting'] as bool? ?? true,
      translate: json['translate'] as bool? ?? false,
      notify: (json['notify'] as Map<String, dynamic>? ?? const {}).cast<String, bool>(),
      searches: (json['searches'] as List? ?? const []).cast<String>(),
      kept: (json['kept'] as List? ?? const []).cast<String>(),
      left: (json['left'] as Map<String, dynamic>? ?? const {}).map((k, v) => MapEntry(k, DateTime.parse(v as String))),
    );
  }

  /// 新邮件默认从哪个邮箱发（[MailAccount.id]）。没选过为空。
  final String? sender;
  final String signature;

  /// 列出待处理的邮件。要把新邮件的内容发给模型，先问过用户；还没问为空。
  final bool? todo;

  /// 订阅收成一行。
  final bool fold;

  /// 标出还没有回复的。
  final bool waiting;

  /// 打开外文邮件就翻译。要把正文发给模型，默认关。
  final bool translate;

  /// 用户动过开关的邮箱。没动过的见 [notifies]。
  final Map<String, bool> notify;

  /// 最近搜过的，新的在前。
  final List<String> searches;

  /// 用户说不算订阅的发件地址，小写。
  final List<String> kept;

  /// 退订过的（[MailSender.key]）与退订的时刻。
  final Map<String, DateTime> left;

  /// 这一封算不算订阅。
  bool subscribed(MailSummary mail) => mail.bulk && !kept.contains(mail.from.address.toLowerCase());

  /// 新邮件要不要通知：默认只有学校邮箱要。
  bool notifies(MailAccount account) => notify[account.id] ?? account.kind == MailKind.ruc;

  MailPrefs copyWith({String? sender, String? signature, bool? todo, bool? fold, bool? waiting, bool? translate, Map<String, bool>? notify, List<String>? searches, List<String>? kept, Map<String, DateTime>? left}) =>
      MailPrefs(
        sender: sender ?? this.sender,
        signature: signature ?? this.signature,
        todo: todo ?? this.todo,
        fold: fold ?? this.fold,
        waiting: waiting ?? this.waiting,
        translate: translate ?? this.translate,
        notify: notify ?? this.notify,
        searches: searches ?? this.searches,
        kept: kept ?? this.kept,
        left: left ?? this.left,
      );

  String encode() => jsonEncode({
        'sender': ?sender,
        'signature': signature,
        'todo': ?todo,
        'fold': fold,
        'waiting': waiting,
        'translate': translate,
        'notify': notify,
        'searches': searches,
        'kept': kept,
        'left': {for (final e in left.entries) e.key: e.value.toIso8601String()},
      });
}

final mailPrefsProvider = NotifierProvider<MailPrefsNotifier, MailPrefs>(MailPrefsNotifier.new, name: 'mailPrefs');

class MailPrefsNotifier extends Notifier<MailPrefs> {
  @override
  MailPrefs build() => MailPrefs.decode(ref.watch(preferencesProvider).getString(MailboxKeys.prefs));

  void change(MailPrefs Function(MailPrefs prefs) edit) {
    state = edit(state);
    unawaited(ref.read(preferencesProvider).setString(MailboxKeys.prefs, state.encode()));
  }
}

/// 按设置登记或撤掉后台查新邮件。正式运行时由 `services.dart` 换成真的，测试里什么也不做。
final mailWatchSchedulerProvider = Provider<Future<void> Function(MailPrefs prefs, List<MailAccount> accounts)>(
  (ref) => (_, _) async {},
  name: 'mailWatchScheduler',
);

// ---------------------------------------------------------------------------
// 存盘
// ---------------------------------------------------------------------------

/// 各文件夹最近的几十封存在本机：打开时先显示上次的，再去服务器取。
abstract interface class MailStore {
  Future<Object?> read(String key);
  Future<void> write(String key, Object? json);
  Future<void> clear();
}

class FileMailStore implements MailStore {
  FileMailStore(this._files);

  final JsonCache _files;

  @override
  Future<Object?> read(String key) async => (await _files.read(key))?.value;

  @override
  Future<void> write(String key, Object? json) => _files.write(key, json);

  @override
  Future<void> clear() => _files.clear();
}

class MemoryMailStore implements MailStore {
  final all = <String, String>{};

  @override
  Future<Object?> read(String key) async => switch (all[key]) { final text? => jsonDecode(text), null => null };

  @override
  Future<void> write(String key, Object? json) async => all[key] = jsonEncode(json);

  @override
  Future<void> clear() async => all.clear();
}

final mailStoreProvider = Provider<MailStore>((ref) => MemoryMailStore(), name: 'mailStore');

// ---------------------------------------------------------------------------
// 邮件
// ---------------------------------------------------------------------------

/// 一个文件夹取到的。
@immutable
class MailBox {
  const MailBox({this.mails = const [], this.more = false, this.loaded = false, this.loading = false, this.error, this.limit = pageSize});

  static const pageSize = 50;

  final List<MailSummary> mails;

  /// 服务器上还有更早的。
  final bool more;

  /// 这次打开以后从服务器取到过。为假时 [mails] 是上次存下的。
  final bool loaded;
  final bool loading;
  final Object? error;
  final int limit;

  MailBox copyWith({List<MailSummary>? mails, bool? more, bool? loaded, bool? loading, Object? Function()? error, int? limit}) => MailBox(
        mails: mails ?? this.mails,
        more: more ?? this.more,
        loaded: loaded ?? this.loaded,
        loading: loading ?? this.loading,
        error: error == null ? this.error : error(),
        limit: limit ?? this.limit,
      );
}

/// 一个邮箱里的一个文件夹。
typedef MailBoxId = ({String account, String path, bool starred});

@immutable
class MailboxState {
  const MailboxState({this.folders = const {}, this.boxes = const {}, this.away = const {}});

  /// 各邮箱的文件夹，还没取到的只有收件箱。
  final Map<String, List<MailFolder>> folders;
  final Map<MailBoxId, MailBox> boxes;

  /// 正在移走、还能撤销的：先从列表里拿掉。
  final Set<String> away;

  List<MailFolder> foldersOf(String account) => folders[account] ?? const [MailFolder.inbox];

  MailFolder? folder(String account, MailRole role) => foldersOf(account).where((f) => f.role == role).firstOrNull;

  MailboxState copyWith({Map<String, List<MailFolder>>? folders, Map<MailBoxId, MailBox>? boxes, Set<String>? away}) =>
      MailboxState(folders: folders ?? this.folders, boxes: boxes ?? this.boxes, away: away ?? this.away);
}

final mailboxProvider = NotifierProvider<Mailbox, MailboxState>(Mailbox.new, name: 'mailbox');

/// 移走以后还能反悔的一次。
class MailLeave {
  MailLeave._(this._commit, this._undo);

  final Future<void> Function() _commit;
  final void Function() _undo;
  bool _settled = false;

  void undo() {
    if (_settled) return;
    _settled = true;
    _undo();
  }

  /// 不再反悔，去服务器上做。做不成时邮件放回列表，抛出原因。
  Future<void> commit() async {
    if (_settled) return;
    _settled = true;
    await _commit();
  }
}

class Mailbox extends Notifier<MailboxState> {
  final _leaves = <MailLeave>{};

  @override
  MailboxState build() {
    ref.listen(mailAccountsProvider, (old, now) {
      final ids = {for (final a in now.value ?? const <MailAccount>[]) a.id};
      if (old?.value?.every((a) => ids.contains(a.id)) ?? true) return;
      // 移除了一个邮箱：它的邮件不能还留在列表与盘上。
      state = MailboxState(
        folders: {for (final e in state.folders.entries) if (ids.contains(e.key)) e.key: e.value},
        boxes: {for (final e in state.boxes.entries) if (ids.contains(e.key.account)) e.key: e.value},
      );
      unawaited(ref.read(mailStoreProvider).clear());
    });
    return const MailboxState();
  }

  List<MailAccount> get _accounts => ref.read(mailAccountsProvider).value ?? const [];

  /// [place] 是哪几个文件夹。
  List<MailBoxId> boxesOf(MailPlace place) => [
        for (final a in _accounts)
          if (place.account == null || place.account == a.id)
            for (final f in state.foldersOf(a.id))
              if (place.covers(f)) (account: a.id, path: f.path, starred: place.starred),
      ];

  Future<T> _own<T>(String account, Future<T> Function(MailAccount a, MailClient client) work) =>
      ref.read(mailDeskProvider).own(account, work);

  void _put(MailBoxId id, MailBox Function(MailBox box) edit) {
    if (!ref.mounted) return;
    state = state.copyWith(boxes: {...state.boxes, id: edit(state.boxes[id] ?? const MailBox())});
  }

  static String _file(MailBoxId id) =>
      base64Url.encode(utf8.encode('${id.account}|${id.path}|${id.starred ? 1 : 0}')).replaceAll('=', '');

  /// 打开 [place]：先给上次存下的，再去取新的。发出的与收到的互相要用（往来、有没有回复），
  /// 看哪边都把另一边一起取来。
  Future<void> open(MailPlace place) async {
    await ref.read(mailAccountsProvider.future);
    await _restoreFolders();
    if (!ref.mounted) return;
    final boxes = boxesOf(place);
    await Future.wait([for (final id in boxes) _restore(id)]);
    await Future.wait([
      for (final a in _accounts)
        if (place.account == null || place.account == a.id) _loadFolders(a.id),
    ]);
    if (!ref.mounted) return;
    final other = place.role == MailRole.sent
        ? boxesOf(MailPlace(account: place.account))
        : place.role == MailRole.inbox && place.path == null
            ? boxesOf(MailPlace(account: place.account, role: MailRole.sent))
            : const <MailBoxId>[];
    await Future.wait([for (final id in boxesOf(place)) _load(id)]);
    await Future.wait([
      for (final id in other)
        if (!(state.boxes[id]?.loaded ?? false)) _restore(id).then((_) => _load(id)),
    ]);
  }

  /// 下拉刷新、回到页面时。
  Future<void> refresh(MailPlace place) async {
    await Future.wait([for (final id in boxesOf(place)) _load(id)]);
  }

  /// 因为连不上而没取到的，连同文件夹的清单再取一次。原因一直写着，取到了才收走：隔一阵自己试
  /// 一次的，不该让那一行一闪一闪。返回是不是还有连不上的。
  Future<bool> recover(MailPlace place) async {
    List<MailBoxId> cut() => [
          for (final MapEntry(key: id, value: box) in state.boxes.entries)
            if ((place.account == null || place.account == id.account) && box.error is MailUnreachable) id,
        ];
    final ids = cut();
    if (ids.isEmpty) return false;
    await Future.wait([for (final a in {for (final id in ids) id.account}) _loadFolders(a)]);
    if (!ref.mounted) return false;
    // 文件夹清单刚取到的，[place] 可能多出几个还没取过的。
    await Future.wait([
      for (final id in {...ids, for (final id in boxesOf(place)) if (!(state.boxes[id]?.loaded ?? false)) id})
        _load(id, quiet: true),
    ]);
    return ref.mounted && cut().isNotEmpty;
  }

  /// 往前再取一段。
  Future<void> more(MailPlace place) async {
    await Future.wait([
      for (final id in boxesOf(place))
        if (state.boxes[id] case final box? when box.more) _load(id, limit: box.limit + MailBox.pageSize),
    ]);
  }

  Future<void> _restoreFolders() async {
    if (state.folders.isNotEmpty) return;
    final json = await ref.read(mailStoreProvider).read('folders');
    if (json is! Map || !ref.mounted) return;
    state = state.copyWith(folders: {
      for (final MapEntry(:key, :value) in json.entries)
        key as String: [for (final f in value as List) MailFolder.fromJson((f as Map).cast<String, dynamic>())],
      ...state.folders,
    });
  }

  final _folders = <String, Future<void>>{};

  /// 文件夹很少变，打开一次取一遍。取不到就用上次的，邮件那边会报错。
  Future<void> _loadFolders(String account) => _folders[account] ??= () async {
        try {
          final list = await _own(account, (a, client) => client.folders(a));
          if (!ref.mounted) return;
          state = state.copyWith(folders: {...state.folders, account: list});
          await ref.read(mailStoreProvider).write('folders', {
            for (final e in state.folders.entries) e.key: [for (final f in e.value) f.toJson()],
          });
        } on MailFailure {
          unawaited(_folders.remove(account));
        }
      }();

  Future<void> _restore(MailBoxId id) async {
    if (state.boxes.containsKey(id)) return;
    final json = await ref.read(mailStoreProvider).read(_file(id));
    if (json is! List || !ref.mounted || state.boxes[id]?.loaded == true) return;
    _put(id, (box) => box.copyWith(mails: [for (final m in json) MailSummary.fromJson((m as Map).cast<String, dynamic>())]));
  }

  final _running = <MailBoxId, Future<void>>{};

  /// [quiet] 时上次没取到的原因留到有结果为止。
  Future<void> _load(MailBoxId id, {int? limit, bool quiet = false}) {
    final before = _running[id];
    if (before != null && limit == null) return before;
    return _running[id] = () async {
      await before;
      final size = limit ?? state.boxes[id]?.limit ?? MailBox.pageSize;
      _put(id, (box) => box.copyWith(loading: true, error: quiet ? null : () => null));
      try {
        final slice = await _own(id.account, (a, client) => client.browse(a, id.path, limit: size, flagged: id.starred));
        _put(id, (_) => MailBox(mails: slice.mails, more: slice.more, loaded: true, limit: size));
        await _save(id);
      } on MailFailure catch (failure) {
        _put(id, (box) => box.copyWith(loading: false, error: () => failure));
      } finally {
        unawaited(_running.remove(id));
      }
    }();
  }

  Future<void> _save(MailBoxId id) async {
    final box = state.boxes[id];
    if (box == null || !ref.mounted) return;
    await ref.read(mailStoreProvider).write(_file(id), [for (final m in box.mails.take(MailBox.pageSize)) m.toJson()]);
  }

  /// 让服务器找，[text] 可以为空，只按别的条件筛。每个文件夹至多 [limit] 封，新的在前。
  ///
  /// 返回各邮箱命中的、还有没有更早的没列出来，与没查成的原因。
  Future<({List<MailSummary> mails, bool more, Object? error})> search(
    String text, {
    String? account,
    bool unseen = false,
    bool flagged = false,
    bool toMe = false,
    DateTime? since,
    int limit = 50,
  }) async {
    Object? failed;
    var more = false;
    final found = await Future.wait([
      for (final a in _accounts)
        if (account == null || a.id == account)
          for (final role in const [MailRole.inbox, MailRole.sent])
            if (state.folder(a.id, role) case final folder?)
              _own(
                a.id,
                (a, client) => client.browse(
                  a,
                  folder.path,
                  limit: limit,
                  flagged: flagged,
                  unseen: unseen,
                  to: toMe ? a.address : null,
                  since: since,
                  text: text.isEmpty ? null : text,
                ),
              ).then((s) {
                more = more || s.more;
                return s.mails;
              }, onError: (Object e) {
                if (e is! MailFailure) throw e;
                failed = e;
                return const <MailSummary>[];
              }),
    ]);
    return (mails: [for (final part in found) ...part], more: more, error: failed);
  }

  // -------------------------------------------------------------------------
  // 改
  // -------------------------------------------------------------------------

  static Map<(String, String), List<int>> _byFolder(Iterable<MailSummary> mails) {
    final map = <(String, String), List<int>>{};
    for (final m in mails) {
      map.putIfAbsent((m.account, m.folder), () => []).add(m.uid);
    }
    return map;
  }

  void _rewrite(Set<String> keys, MailSummary Function(MailSummary m) edit) {
    if (!ref.mounted) return;
    state = state.copyWith(boxes: {
      for (final MapEntry(key: id, value: box) in state.boxes.entries)
        id: box.mails.any((m) => keys.contains(m.key))
            ? box.copyWith(mails: [for (final m in box.mails) keys.contains(m.key) ? edit(m) : m])
            : box,
    });
  }

  /// 标已读、星标。界面先变，服务器没照办再变回来并抛出原因。
  Future<void> mark(List<MailSummary> mails, {bool? seen, bool? flagged}) async {
    final changed = [
      for (final m in mails)
        if ((seen != null && m.seen != seen) || (flagged != null && m.flagged != flagged)) m,
    ];
    if (changed.isEmpty) return;
    final old = {for (final m in changed) m.key: m};
    _rewrite(old.keys.toSet(), (m) => m.copyWith(seen: seen, flagged: flagged));
    try {
      await Future.wait([
        for (final MapEntry(key: (account, folder), value: uids) in _byFolder(changed).entries)
          _own(account, (a, client) => client.mark(a, folder, uids, seen: seen, flagged: flagged)),
      ]);
    } on MailFailure {
      _rewrite(old.keys.toSet(), (m) => m.copyWith(seen: old[m.key]!.seen, flagged: old[m.key]!.flagged));
      rethrow;
    }
    await Future.wait([
      for (final id in {
        for (final e in state.boxes.entries)
          if (e.value.mails.any((m) => old.containsKey(m.key))) e.key,
      })
        _save(id),
    ]);
  }

  /// 移到 [role]（垃圾邮件、已删除）或 [folder]。先从列表里拿掉，过几秒再动服务器上的，这之间能撤销。
  MailLeave leave(List<MailSummary> mails, {MailRole? role, MailFolder? folder}) {
    final keys = {for (final m in mails) m.key};
    state = state.copyWith(away: {...state.away, ...keys});
    void back() {
      if (ref.mounted) state = state.copyWith(away: state.away.difference(keys));
    }

    late final MailLeave leave;
    leave = MailLeave._(() async {
      _leaves.remove(leave);
      try {
        await Future.wait([
          for (final MapEntry(key: (account, from), value: uids) in _byFolder(mails).entries)
            _own(account, (a, client) {
              final target = folder ?? state.folder(account, role!);
              // 没有「已删除」的邮箱、已经在里面的，直接删掉。
              if (role == MailRole.trash && (target == null || target.path == from)) return client.erase(a, from, uids);
              if (target == null) throw const MailRefused('没有这个文件夹');
              return client.move(a, from, uids, target.path);
            }),
        ]);
      } on MailFailure {
        back();
        rethrow;
      }
      if (!ref.mounted) return;
      final touched = <MailBoxId>[];
      final boxes = {
        for (final MapEntry(key: id, value: box) in state.boxes.entries)
          id: () {
            if (!box.mails.any((m) => keys.contains(m.key))) return box;
            touched.add(id);
            return box.copyWith(mails: [for (final m in box.mails) if (!keys.contains(m.key)) m]);
          }(),
      };
      state = state.copyWith(boxes: boxes, away: state.away.difference(keys));
      await Future.wait(touched.map(_save));
    }, () {
      _leaves.remove(leave);
      back();
    });
    _leaves.add(leave);
    return leave;
  }

  /// 应用要退到后台：能撤销的几秒不等了，否则可能就此没做。
  Future<void> settle() async {
    await Future.wait([for (final l in [..._leaves]) l.commit().onError<MailFailure>((_, _) {})]);
  }

  /// 应用在 [account] 里整理过：[paths] 里取到过的文件夹再取一次，新建的文件夹补进来。
  Future<void> reread(String account, Set<String> paths) async {
    if (state.folders.containsKey(account) && !paths.every((p) => state.foldersOf(account).any((f) => f.path == p))) {
      unawaited(_folders.remove(account));
      await _loadFolders(account);
    }
    await Future.wait([
      for (final id in [...state.boxes.keys])
        if (id.account == account && paths.contains(id.path)) _load(id),
    ]);
  }

  /// 刚发出、刚存了草稿：那个文件夹再取一次。
  Future<void> touch(String account, MailRole role) async {
    final folder = state.folder(account, role);
    if (folder == null) return;
    final id = (account: account, path: folder.path, starred: false);
    if (state.boxes.containsKey(id)) await _load(id);
  }
}

/// 列表要的，从 [mailboxProvider] 算出来。
@immutable
class MailView {
  const MailView({required this.threads, required this.received, required this.loading, required this.loaded, required this.more, required this.unread, this.error});

  final List<MailThread> threads;

  /// 收到的邮件，看已发送有没有回音用。
  final List<MailSummary> received;
  final bool loading;

  /// 每个邮箱都取到过了。
  final bool loaded;
  final bool more;
  final Object? error;

  /// 没读过的几段，订阅不算。
  final int unread;
}

final mailViewProvider = Provider.family<MailView, MailPlace>((ref, place) {
  final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
  final state = ref.watch(mailboxProvider);
  Iterable<(MailBoxId, MailBox)> boxes(bool Function(MailFolder f) want, {bool starred = false}) sync* {
    for (final a in accounts) {
      if (place.account != null && place.account != a.id) continue;
      for (final f in state.foldersOf(a.id)) {
        if (!want(f)) continue;
        final id = (account: a.id, path: f.path, starred: starred);
        yield (id, state.boxes[id] ?? const MailBox());
      }
    }
  }

  List<MailSummary> live(Iterable<(MailBoxId, MailBox)> all) =>
      [for (final (_, b) in all) for (final m in b.mails) if (!state.away.contains(m.key)) m];
  final here = boxes(place.covers, starred: place.starred).toList();
  final received = live(boxes((f) => f.role == MailRole.inbox));
  final sent = live(boxes((f) => f.role == MailRole.sent));
  final mails = [for (final m in live(here)) if (!place.starred || m.flagged) m];
  // 草稿、已发送、垃圾邮件一封一行。
  final threads = place.role == MailRole.inbox
      ? threadsOf(mails, others: sent)
      : [for (final m in mails) MailThread(latest: m, mails: [m])]
    ..sort((a, b) => b.latest.date.compareTo(a.latest.date));
  final prefs = ref.watch(mailPrefsProvider);
  return MailView(
    threads: threads,
    unread: threads.where((t) => t.unread && !prefs.subscribed(t.latest)).length,
    received: received,
    loading: here.any((e) => e.$2.loading),
    loaded: here.every((e) => e.$2.loaded),
    more: here.any((e) => e.$2.more),
    error: here.map((e) => e.$2.error).nonNulls.firstOrNull,
  );
}, name: 'mailView');

/// 写过信的人，给收件人补全用。
final mailContactsProvider = Provider<List<MailPerson>>((ref) {
  final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
  final boxes = ref.watch(mailboxProvider.select((s) => s.boxes));
  return contactsOf([for (final b in boxes.values) ...b.mails], accounts);
}, name: 'mailContacts');

/// 从哪个邮箱写新邮件：用户选的，没选过用学校的，再没有用第一个。
String? defaultSender(List<MailAccount> accounts, MailPrefs prefs) =>
    (accounts.where((a) => a.id == prefs.sender).firstOrNull ??
            accounts.where((a) => a.kind == MailKind.ruc).firstOrNull ??
            accounts.firstOrNull)
        ?.id;

/// 一个新的 Message-ID，草稿从第一次存盘用到发出去。
String newMessageId(String address, DateTime now) {
  final random = Random.secure();
  final tail = [for (var i = 0; i < 10; i++) random.nextInt(36).toRadixString(36)].join();
  return '<${now.microsecondsSinceEpoch.toRadixString(36)}.$tail@${address.split('@').last}>';
}
