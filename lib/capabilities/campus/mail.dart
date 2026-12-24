/// 用户的邮箱：查找、读、标记、归档、移动、移到「已删除」。
///
/// 只碰收件箱里、用户让这个应用用的邮箱里的邮件；发信不开放，应用只能打开写信页由用户自己发（page.open 的
/// mail.compose）。整理不逐次确认：每次都记下来，用户随时能撤销（见 state/mail_tidy.dart）；彻底删除不开放。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../events/event_log.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mail_desk.dart';
import '../../mail/mail_tidy.dart';
import '../../state/mail.dart';
import '../../state/mail_tidy.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../capability.dart';
import '../permissions.dart';
import 'common.dart';

/// 用户正看着应用时整理了邮件：给一条能撤销的提示。界面起来以后由 main 设上。
typedef MailTidied = void Function(CapabilityCaller caller, MailTidy tidy);

/// 一次最多整理多少封。
const _mostIds = 100;

/// 收件箱里最多往前看多少封。
const _deepest = 500;

/// 给应用的邮件编号。
///
/// 应用只能用列表、事件里给过它的编号：带着按应用算的校验码，自己拼不出来，别的应用给的也不能用。所以读正文、
/// 整理时不必再对一遍同意过的范围。编号里有 Message-ID 的摘要，服务器重排过编号也不会认成别的邮件。
class MailIds {
  MailIds(this._root);

  final Future<Directory> Function() _root;

  /// 各处用的是同一个文件：一个进程里只读、只建一次。
  static final _keys = <String, Future<List<int>>>{};

  Future<List<int>> secret() async {
    final path = '${(await _root()).path}/mail.key';
    return _keys[path] ??= _load(File(path));
  }

  static Future<List<int>> _load(File file) async {
    if (await file.exists()) return base64Decode(await file.readAsString());
    final random = Random.secure();
    final key = [for (var i = 0; i < 32; i++) random.nextInt(256)];
    await file.parent.create(recursive: true);
    await file.writeAsString(base64Encode(key), flush: true);
    return key;
  }

  static String _digest(String? messageId) =>
      messageId == null ? '' : base64Url.encode(sha256.convert(utf8.encode(messageId)).bytes.sublist(0, 6));

  static String _seal(List<int> key, String caller, String body) =>
      base64Url.encode(Hmac(sha256, key).convert(utf8.encode('$caller\n$body')).bytes.sublist(0, 9));

  Future<String> of(CapabilityCaller caller, {required String account, required int uid, String? messageId}) async {
    return sealed(await secret(), caller.id, account: account, uid: uid, messageId: messageId);
  }

  static String sealed(List<int> key, String app, {required String account, required int uid, String? messageId}) {
    final body = base64Url.encode(utf8.encode(jsonEncode([account, uid, _digest(messageId)]))).replaceAll('=', '');
    return '$body.${_seal(key, app, body)}';
  }

  Future<({String account, int uid, String digest})> open(CapabilityCaller caller, String id) async {
    final [body, ...rest] = id.split('.');
    if (rest.length != 1 || rest.single != _seal(await secret(), caller.id, body)) {
      throw invalid('没有编号为 $id 的邮件，只能用 mail.list 或 on(\'mail\') 给出的编号');
    }
    final [account as String, uid as int, digest as String] =
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(body)))) as List<Object?>;
    return (account: account, uid: uid, digest: digest);
  }

  static bool same(MailSummary mail, String digest) => _digest(mail.messageId) == digest;
}

/// 一封邮件交给应用的字段。编号另加。
Map<String, Object?> mailFields(MailSummary m, String address) => {
  'mailbox': address,
  'from': {'name': m.from.name, 'address': m.from.address},
  'title': m.subject,
  'at': local(m.date),
  'unread': !m.seen,
  'starred': m.flagged,
  'files': m.hasFiles,
  'subscription': m.bulk,
};

/// 新来的一封记成事件的字段（background/mail_watch.dart 写）。account、uid、messageId 只在本机用，不交给应用。
Map<String, Object?> mailEventData(MailSummary m, MailAccount account) => {
  'account': m.account,
  'uid': m.uid,
  'messageId': m.messageId,
  ...mailFields(m, account.address),
}..remove('at');

/// 邮件编号的密钥，页面上的一条与能力用同一份。
final mailKeyProvider = FutureProvider<List<int>>(
  (ref) => MailIds(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities')).secret(),
  name: 'mailKey',
);

List<Capability> mailCapabilities(
  CampusData data,
  EventLog log,
  Future<Directory> Function() root, {
  required MailTidied? Function() tidied,
}) {
  final ids = MailIds(root);

  Future<List<MailAccount>> accounts() => data.get(mailAccountsProvider.future);

  Future<void> ready() async {
    if ((await accounts()).isEmpty) {
      throw const CapabilityError(CapabilityError.notAvailable, '用户没有添加邮箱');
    }
  }

  /// 用户让 [caller] 用的邮箱。不归用户授权的是 Remi 做应用时的试跑：读到的它都看得到，照给它设的范围来。
  Future<List<MailAccount>> open(CapabilityCaller caller) async => [
    for (final a in await accounts())
      if (caller is PermissionHolder ? !caller.closedMailboxes.contains(a.id) : a.remi && a.folders.any((f) => f.isInbox)) a,
  ];

  bool sees(CapabilityCaller caller, MailAccount a, MailPerson from, DateTime at) =>
      caller is PermissionHolder || (!a.blocks(from) && !(a.range.since(DateTime.now())?.isAfter(at) ?? false));

  Future<T> run<T>(Future<T> Function(MailDesk desk) work) async {
    // 先读一遍账号：desk 只看已经读出来的。
    await accounts();
    try {
      return await work(await data.read(mailDeskProvider));
    } on MailUnreachable catch (e) {
      throw CapabilityError(CapabilityError.network, '无法连接邮箱服务器：$e');
    } on MailAuthFailure {
      throw const CapabilityError(CapabilityError.notSignedIn, '邮箱的授权码已失效，需要用户在设置的「邮箱」里更新');
    } on MailRefused catch (e) {
      throw CapabilityError(CapabilityError.failed, e.detail);
    }
  }

  /// 应用给的编号对着的邮件。[gone] 是已经不在收件箱里的，或用户后来不让它用的邮箱里的。
  Future<({List<(String, MailSummary)> mails, List<String> gone})> find(
      CapabilityCaller caller, MailDesk desk, List<String> wanted) async {
    final allowed = {for (final a in await open(caller)) a.id: a};
    final byAccount = <String, Map<int, (String, String)>>{};
    final gone = <String>[];
    for (final id in {...wanted}) {
      final m = await ids.open(caller, id);
      if (!allowed.containsKey(m.account)) {
        gone.add(id);
      } else {
        (byAccount[m.account] ??= {})[m.uid] = (id, m.digest);
      }
    }
    final mails = <(String, MailSummary)>[];
    for (final MapEntry(key: account, value: asked) in byAccount.entries) {
      final found = {
        for (final m in await desk.own(account, (a, client) => client.pick(a, MailFolder.inbox.path, [...asked.keys])))
          m.uid: m,
      };
      for (final MapEntry(key: uid, value: (id, digest)) in asked.entries) {
        final m = found[uid];
        m != null && MailIds.same(m, digest) && sees(caller, allowed[account]!, m.from, m.date)
            ? mails.add((id, m)) : gone.add(id);
      }
    }
    return (mails: mails, gone: gone);
  }

  List<String> wantedIds(Map<String, Object?> a) {
    final wanted = switch (a['ids']) {
      final String id => [id],
      final List<Object?> list when list.every((v) => v is String) => list.cast<String>(),
      _ => throw invalid('ids 要是邮件编号，或编号的数组'),
    };
    if (wanted.length > _mostIds) throw invalid('一次最多整理 $_mostIds 封');
    return wanted;
  }

  Capability one(String name, Consequence consequence, String description,
          Future<Object?> Function(CapabilityCaller caller, Map<String, Object?> a) body) =>
      Capability(
        name: name,
        version: 1,
        consequence: consequence,
        scope: 'mail',
        description: description,
        ready: ready,
        run: body,
      );

  /// 整理一次：找到、去掉不该动的、办、记、提示。
  Future<Object?> tidy(CapabilityCaller caller, Map<String, Object?> a,
          Future<MailTidy?> Function(MailTidier tidier, List<MailSummary> mails, bool background) work,
          {bool moves = true}) =>
      run((desk) async {
        final (:mails, :gone) = await find(caller, desk, wantedIds(a));
        final tidier = await data.read(mailTidierProvider);
        // 用户恢复过的，应用不能自己又移走；用户在应用里点了按钮的照办。
        final kept = moves && !(caller is PermissionHolder && caller.justTapped) ? await tidier.store.restored(app: caller.id) : const <String>{};
        final go = [for (final (_, m) in mails) if (!kept.contains(m.messageId)) m];
        final background = caller is PermissionHolder && !caller.visible;
        final done = go.isEmpty ? null : await work(tidier, go, background);
        if (done != null && !background) tidied()?.call(caller, done);
        return {
          'done': go.length,
          // 真的动了邮件：SDK 据此让应用的列表重取。
          'changed': done != null,
          'skipped': [...gone, for (final (id, m) in mails) if (kept.contains(m.messageId)) id],
        };
      });

  return [
    one(
      'mail.messages.list',
      Consequence.read,
      '收件箱里的邮件，新的在前：{mails: [{id, mailbox, from: {name, address}, title, at, unread, starred, files, subscription}], failed}。'
          '参数 from、title 是一个词或几个词（含其中任一个），unread 为 true 只要未读的，days 看最近几天（默认 30，最多 365），'
          'limit 默认 50、最多 200。mailbox 是收信的地址，files 是有没有附件，subscription 是不是能退订的订阅邮件。'
          'failed 是没取到的邮箱地址。',
      (caller, a) => run((desk) async {
        final filter = MailFilter.of(a);
        final unread = a.maybe<bool>('unread') ?? false;
        final days = (a.maybe<num>('days') ?? 30).toInt().clamp(1, 365);
        final limit = (a.maybe<num>('limit') ?? 50).toInt().clamp(1, 200);
        final since = desk.now().subtract(Duration(days: days));
        final words = filter.from.isNotEmpty ? filter.from : filter.title;
        final failed = <String>[];
        Object? why;
        final all = <MailSummary>[];
        final boxes = {for (final x in await open(caller)) x.id: x};
        await Future.wait([
          for (final account in boxes.values)
            () async {
              final found = <int, MailSummary>{};
              try {
                await desk.own(account.id, (acc, client) async {
                  // 最近的自己筛；更早的由服务器按词找。
                  final near = await client.browse(acc, MailFolder.inbox.path, limit: words.isEmpty && !unread ? limit : 200);
                  for (final m in near.mails) {
                    found[m.uid] = m;
                  }
                  if (!near.more || near.mails.last.date.isBefore(since)) return;
                  if (words.isEmpty) {
                    if (!unread) return;
                    for (final m in (await client.browse(acc, MailFolder.inbox.path, limit: _deepest)).mails) {
                      found[m.uid] = m;
                    }
                  }
                  for (final w in words.take(5)) {
                    for (final m in (await client.browse(acc, MailFolder.inbox.path, limit: 200, text: w)).mails) {
                      found[m.uid] = m;
                    }
                  }
                });
                all.addAll(found.values);
              } on MailFailure catch (e) {
                failed.add(account.address);
                why ??= e;
              }
            }(),
        ]);
        // 一个邮箱都没取到：说明原因，不当成没有邮件。
        if (failed.isNotEmpty && failed.length == boxes.length) throw why!;
        final mails = [
          for (final m in all)
            if (!m.date.isBefore(since) && (!unread || !m.seen) && filter.matches(from: '${m.from}', title: m.subject))
              if (sees(caller, boxes[m.account]!, m.from, m.date)) m,
        ]..sort((x, y) => y.date.compareTo(x.date));
        return {
          'mails': [
            for (final m in mails.take(limit))
              {
                'id': await ids.of(caller, account: m.account, uid: m.uid, messageId: m.messageId),
                ...mailFields(m, boxes[m.account]!.address),
              },
          ],
          'failed': failed,
        };
      }),
    ),
    one(
      'mail.messages.get',
      Consequence.read,
      '读一封邮件 {id}：list 给的各项，加上 text（纯文字正文）、to、cc、files（[{name, size}]，size 是字节数，可能为 null）。'
          '不会标为已读。已经不在收件箱里的报 invalid。',
      (caller, a) => run((desk) async {
        final id = a.need<String>('id');
        final mail = (await find(caller, desk, [id])).mails.firstOrNull?.$2;
        if (mail == null) throw invalid('这封邮件已经不在收件箱里');
        final m = await desk.open(mail);
        List<Object?> people(List<MailPerson> all) => [for (final p in all) {'name': p.name, 'address': p.address}];
        final files = [for (final f in m.attachments) {'name': f.name, 'size': f.size}];
        return {
          'id': id,
          ...mailFields(mail, desk.account(mail.account)!.address)..remove('subscription'),
          'text': m.text,
          'to': people(mail.to),
          'cc': people(mail.cc),
          'files': files,
        };
      }),
    ),
    one(
      'mail.messages.events',
      Consequence.read,
      '收件箱里新来的邮件：{events: [{id, at, foundAt, mailId, mailbox, from, title, unread, starred, files, subscription}], latest}。'
          'mailId 是 mail.messages.get 用的编号。参数 after、limit 同别的事件；filter 是 {from, title}，写法同 mail.messages.list。'
          '约 15 分钟看一次，夜里 0–6 点不看。',
      (caller, a) async {
        final filter = MailFilter.of(a.maybe<Map<String, Object?>>('filter'));
        final limit = (a.maybe<num>('limit') ?? 100).toInt().clamp(1, 200);
        final allowed = {for (final x in await open(caller)) x.id: x};
        final r = await log.after(EventKinds.mail, a.maybe<num>('after')?.toInt(), limit: EventLog.maxEvents);
        final events = <Map<String, Object?>>[];
        var latest = r.latest;
        for (final e in r.events) {
          final from = e.data['from'] as Map<Object?, Object?>;
          final person = MailPerson('${from['address']}', '${from['name']}');
          final account = allowed[e.data['account']];
          if (account == null ||
              !sees(caller, account, person, e.at) ||
              !filter.matches(from: '$person', title: '${e.data['title']}')) {
            continue;
          }
          if (events.length == limit) break;
          events.add({
            'id': e.id,
            'at': local(e.at),
            'foundAt': local(e.foundAt),
            'mailId': await ids.of(caller,
                account: e.data['account'] as String, uid: e.data['uid'] as int, messageId: e.data['messageId'] as String?),
            ...{...e.data}..removeWhere((k, _) => const {'account', 'uid', 'messageId'}.contains(k)),
          });
          if (events.length == limit) latest = e.id;
        }
        return {'events': events, 'latest': latest};
      },
    ),
    one(
      'mail.messages.mark',
      Consequence.local,
      '改标记 {ids, read, starred}，没给的不动。返回 {done, skipped}：办了几封，和没动的编号（已经不在收件箱里）。$_undo',
      (caller, a) async {
        final read = a.maybe<bool>('read'), starred = a.maybe<bool>('starred');
        if (read == null && starred == null) throw invalid('read、starred 至少给一个');
        return tidy(caller, a, moves: false,
            (t, mails, background) => t.mark(caller.id, mails, seen: read, flagged: starred, background: background));
      },
    ),
    one(
      'mail.folders.list',
      Consequence.read,
      '各邮箱里能移过去的文件夹：[{id, name, mailbox}]，不含收件箱、草稿、已发送、垃圾邮件和已删除。',
      (caller, a) => run((desk) async => [
        for (final account in await open(caller))
          for (final f in await desk.own(account.id, (acc, client) => client.folders(acc)))
            if (f.role == MailRole.other) {'id': f.path, 'name': f.name, 'mailbox': account.address},
      ]),
    ),
    one(
      'mail.messages.move',
      Consequence.local,
      '移出收件箱 {ids, folder}。不给 folder 是归档，邮箱里没有归档文件夹的先建一个；folder 是 mail.folders.list 的 id，'
          '要和邮件在同一个邮箱。返回 {done, skipped}：skipped 是没动的编号（已经不在收件箱里，或用户恢复过、这次又不是用户点按钮要的）。$_undo',
      (caller, a) async {
        final folder = a.maybe<String>('folder');
        return tidy(caller, a, (t, mails, background) async {
          if (folder != null) {
            final desk = await data.read(mailDeskProvider);
            for (final account in {for (final m in mails) m.account}) {
              final all = await desk.own(account, (acc, client) => client.folders(acc));
              if (!all.any((f) => f.path == folder && f.role == MailRole.other)) {
                throw invalid('${desk.account(account)!.address} 里没有文件夹 $folder');
              }
            }
          }
          return t.move(caller.id, mails, folder == null ? MailTidyKind.archive : MailTidyKind.move,
              folder: folder, background: background);
        });
      },
    ),
    one(
      'mail.messages.trash',
      Consequence.local,
      '移到「已删除」{ids}，邮箱里没有这个文件夹的先建一个。不能彻底删除。返回 {done, skipped}：skipped 是没动的编号'
          '（已经不在收件箱里，或用户恢复过、这次又不是用户点按钮要的）。$_undo',
      (caller, a) => tidy(caller, a,
          (t, mails, background) => t.move(caller.id, mails, MailTidyKind.trash, background: background)),
    ),
  ];
}

const _undo = '一次最多 $_mostIds 封。不用再问用户：RUCGo 会提示用户并提供撤销，后台做的记在这个应用的权限页里。';
