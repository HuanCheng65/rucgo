/// 用户接进来的邮箱：设置里的清单、收发邮件用的连接、没发出去的回复草稿。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/mail_draft.dart';
import '../mail/enough_mail_client.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mail_desk.dart';
import '../mail/mailbox.dart' show replyAllTargets;
import '../systems/public_downloads.dart';
import 'assistant.dart' show assistantClockProvider;
import 'assistant_config.dart' show SecretStore, secretStoreProvider;
import 'identity.dart' show accountProvider;
import 'mailbox.dart';
import 'settings.dart' show appVersionProvider;

/// 安全存储里的键，各存一份 JSON。授权码是凭据、草稿是用户写的信，都不放普通设置。
abstract final class MailKeys {
  static const accounts = 'mail.accounts';
  static const drafts = 'mail.drafts';
}

final mailClientProvider = Provider<MailClient>((ref) {
  // 不监听别的：草稿、对话都拿着用它的 [mailDeskProvider]，这里一重建，它们手里的就作废了。
  final client = EnoughMailClient(version: () async {
    try {
      return (await ref.read(appVersionProvider.future)).version;
    } on Object {
      return null;
    }
  });
  ref.onDispose(client.disconnectAll);
  return client;
}, name: 'mailClient');

final mailAccountsProvider =
    AsyncNotifierProvider<MailAccountsNotifier, List<MailAccount>>(MailAccountsNotifier.new, name: 'mailAccounts');

class MailAccountsNotifier extends AsyncNotifier<List<MailAccount>> {
  @override
  Future<List<MailAccount>> build() async {
    final text = await ref.watch(secretStoreProvider).read(MailKeys.accounts);
    if (text == null || text.isEmpty) return const [];
    return [for (final a in jsonDecode(text) as List<dynamic>) MailAccount.fromJson(a as Map<String, dynamic>)];
  }

  /// 新加或改一个（按 id 认）。
  Future<void> put(MailAccount account) async {
    final list = [...await future];
    final i = list.indexWhere((a) => a.id == account.id);
    if (i < 0) {
      list.add(account);
    } else {
      list[i] = account;
    }
    await _save(list);
  }

  /// 改已有的一个；已经移除的不管。
  Future<void> change(String id, MailAccount Function(MailAccount) edit) async {
    final list = await future;
    if (!list.any((a) => a.id == id)) return;
    await _save([for (final a in list) a.id == id ? edit(a) : a]);
  }

  Future<void> remove(String id) async => _save([for (final a in await future) if (a.id != id) a]);

  Future<void> _save(List<MailAccount> list) async {
    state = AsyncData(list);
    await ref.read(secretStoreProvider).write(MailKeys.accounts, jsonEncode([for (final a in list) a.toJson()]));
  }
}

final mailDeskProvider = Provider<MailDesk>(
  (ref) => MailDesk(
    client: ref.watch(mailClientProvider),
    accounts: () => ref.read(mailAccountsProvider).value ?? const [],
    now: () => ref.read(assistantClockProvider)(),
    onExpired: (account) => unawaited(ref.read(mailAccountsProvider.notifier).change(account.id, (a) => a.copyWith(expired: true))),
    userName: () async => (await ref.read(accountProvider.future)).current.name,
  ),
  name: 'mailDesk',
);

/// 退出登录：邮箱、草稿、存下的邮件与邮件设置都删掉。
Future<void> forgetMail(SecretStore secrets, MailStore mails, SharedPreferencesWithCache preferences) async {
  await secrets.write(MailKeys.accounts, null);
  await secrets.write(MailKeys.drafts, null);
  await mails.clear();
  for (final key in MailboxKeys.all) {
    await preferences.remove(key);
  }
}

/// 用户自己写的草稿：回复、转发、新邮件。
///
/// 本机存一份，离开写信页时立刻能接着写；同时存进邮箱的草稿箱，换个客户端也看得到。来信的回复与
/// 转发各一份，再点还是那一份。
final replyDraftsProvider = Provider<ReplyDrafts>(ReplyDrafts.new, name: 'replyDrafts');

class ReplyDrafts {
  ReplyDrafts(this._ref) : _drafts = MailDrafts(_ref.read(mailDeskProvider));

  final Ref _ref;
  final MailDrafts _drafts;
  final _byKey = <String, MailDraft>{};
  Map<String, dynamic>? _stored;

  /// 没能存进邮箱草稿箱的，下次打开邮箱时再试。
  final _unsaved = <MailDraft>{};

  Future<Map<String, dynamic>> _load() async {
    if (_stored case final stored?) return stored;
    final text = await _secrets.read(MailKeys.drafts);
    return _stored ??= text == null || text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
  }

  MailPrefs get _prefs => _ref.read(mailPrefsProvider);

  String _newId(String account) =>
      newMessageId(_ref.read(mailDeskProvider).account(account)?.address ?? '', _ref.read(assistantClockProvider)());

  /// 回复 [mail] 的那一份。[all] 时收件人带上信里的其他人。
  Future<MailDraft> of(MailMessage mail, {bool all = false}) async {
    final draft = await _of(
      mail.summary.key,
      () => _drafts.create(
        account: mail.summary.account,
        original: mail,
        signature: _prefs.signature,
        messageId: _newId(mail.summary.account),
      ),
    );
    final accounts = _ref.read(mailDeskProvider).accounts;
    // 自己发出的那封上点回复，是接着跟对方说。
    final own = accounts.any((a) => mail.summary.from.same(a.address));
    final target = own ? mail.summary.to.firstOrNull ?? mail.summary.from : replyTarget(mail.summary);
    if (all) {
      final people = replyAllTargets(mail.summary, accounts, target);
      draft.setPeople(to: people.to, cc: people.cc);
    } else if (draft.isEmpty) {
      draft.setPeople(to: [target], cc: const []);
    }
    return draft;
  }

  /// 转发 [mail]，附件一并带上。[files] 是已经下载到手机上的。
  Future<MailDraft> forward(MailMessage mail, List<OutgoingFile> files) => _of(
        'fwd:${mail.summary.key}',
        () {
          final draft = _drafts.create(
            account: mail.summary.account,
            original: mail,
            forward: true,
            signature: _prefs.signature,
            messageId: _newId(mail.summary.account),
          );
          files.forEach(draft.attach);
          return draft;
        },
      );

  /// 写一封新的。
  Future<MailDraft> compose({String? account, List<MailPerson> to = const []}) async {
    final accounts = await _ref.read(mailAccountsProvider.future);
    final from = account ?? defaultSender(accounts, _prefs);
    if (from == null) throw StateError('还没有邮箱');
    final id = _newId(from);
    return _of('new:$id', () => _drafts.create(account: from, to: to, signature: _prefs.signature, messageId: id));
  }

  /// 打开草稿箱里的一封：本机写的还在就接着写，别处写的读回来。
  Future<MailDraft> reopen(MailSummary mail) async {
    final id = mail.messageId;
    for (final MapEntry(:key, :value) in _byKey.entries) {
      if (id != null && value.messageId == id && value.state != MailDraftState.sent) return _of(key, () => value);
    }
    for (final MapEntry(:key, :value) in (await _load()).entries) {
      if (id != null && (value as Map)['messageId'] == id) {
        return _of(key, () => throw StateError('草稿 $key 刚刚还在'));
      }
    }
    final message = await _ref.read(mailDeskProvider).open(mail);
    final files = await downloadAll(message);
    final own = id ?? _newId(mail.account);
    return _of('new:$own', () {
      final draft = _drafts.create(
        account: mail.account,
        to: mail.to,
        cc: mail.cc,
        bcc: message.bcc,
        subject: mail.subject,
        body: message.text,
        messageId: own,
        references: message.references,
      );
      files.forEach(draft.attach);
      return draft;
    });
  }

  /// 把信里的附件都下载到手机上，转发、接着写草稿时带着。
  Future<List<OutgoingFile>> downloadAll(MailMessage mail) async {
    final desk = _ref.read(mailDeskProvider);
    return [
      for (final a in mail.attachments)
        await () async {
          final file = await saveMailFile(mail.summary, a, await desk.download(mail.summary, a));
          return OutgoingFile(path: file.path, name: a.name, size: await file.length());
        }(),
    ];
  }

  Future<MailDraft> _of(String key, MailDraft Function() make) async {
    final existing = _byKey[key];
    if (existing != null && existing.state != MailDraftState.sent) return existing;
    final stored = await _load();
    final draft = switch (stored[key]) {
      final Map<String, dynamic> json when existing == null => _drafts.restore(MailDraftData.fromJson(json)),
      _ => make(),
    };
    var saved = draft.revision;
    draft.onSettled = () {
      if (draft.state != MailDraftState.editing || draft.revision == saved) return;
      saved = draft.revision;
      unawaited(_save(key, draft));
    };
    draft.addListener(() {
      if (draft.state == MailDraftState.sent) unawaited(_save(key, draft));
    });
    return _byKey[key] = draft;
  }

  /// 不要了：本机与草稿箱里的都删掉。
  Future<void> discard(MailDraft draft) async {
    final key = _byKey.entries.where((e) => e.value == draft).firstOrNull?.key;
    if (key == null) return;
    _byKey.remove(key);
    final stored = await _load();
    if (stored.remove(key) != null) await _write(stored);
    await _keep(draft, gone: true);
  }

  late final _secrets = _ref.read(secretStoreProvider);

  Future<void> _write(Map<String, dynamic> stored) => _secrets.write(MailKeys.drafts, jsonEncode(stored));

  Future<void> _save(String key, MailDraft draft) async {
    final stored = await _load();
    final gone = draft.untouched || draft.state == MailDraftState.sent;
    if (gone) {
      // 没存过的，两处都没有要删的。
      if (stored.remove(key) == null && draft.untouched) return;
    } else {
      stored[key] = MailDraftData.of(draft).toJson();
    }
    await _write(stored);
    await _keep(draft, gone: gone);
  }

  /// 存进（或删出）邮箱的草稿箱。
  Future<void> _keep(MailDraft draft, {bool gone = false}) async {
    final id = draft.messageId;
    if (id == null || !_ref.mounted) return;
    _unsaved.remove(draft);
    final box = _ref.read(mailboxProvider.notifier);
    try {
      final account = draft.account;
      final mail = gone ? null : await _drafts.compose(draft);
      final kept = await _ref.read(mailDeskProvider).own(account, (a, client) async {
        final folder = _ref.read(mailboxProvider).folder(account, MailRole.drafts) ??
            (await client.folders(a)).where((f) => f.role == MailRole.drafts).firstOrNull;
        if (folder == null) return false;
        await client.keepDraft(a, folder.path, id, mail);
        return true;
      });
      if (!_ref.mounted) return;
      if (kept) await box.touch(account, MailRole.drafts);
      if (gone && draft.state == MailDraftState.sent) await box.touch(account, MailRole.sent);
    } on MailFailure {
      if (!gone) _unsaved.add(draft);
    }
  }

  /// 上次没存进草稿箱的再存一次。
  Future<void> retry() async {
    for (final d in [..._unsaved]) {
      if (d.state == MailDraftState.editing) await _keep(d);
    }
  }
}

/// 附件写进临时目录。各封邮件各放一个文件夹：附件常常重名。
Future<File> saveMailFile(MailSummary mail, MailAttachment attachment, List<int> bytes) async {
  final dir = Directory(
      '${(await getTemporaryDirectory()).path}/mail/${mail.key.hashCode.toUnsigned(32)}-${attachment.index}');
  await dir.create(recursive: true);
  final file = File('${dir.path}/${PublicDownloads.safeName(attachment.name)}');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}
