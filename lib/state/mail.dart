/// 用户接进来的邮箱：设置里的清单、收发邮件用的连接、没发出去的回复草稿。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/mail_draft.dart';
import '../mail/enough_mail_client.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mail_desk.dart';
import 'assistant.dart' show assistantClockProvider;
import 'assistant_config.dart' show secretStoreProvider;
import 'identity.dart' show accountProvider;
import 'settings.dart' show appVersionProvider;

/// 安全存储里的键，各存一份 JSON。授权码是凭据、草稿是用户写的信，都不放普通设置。
abstract final class MailKeys {
  static const accounts = 'mail.accounts';
  static const drafts = 'mail.drafts';
}

final mailClientProvider = Provider<MailClient>((ref) {
  final client = EnoughMailClient(version: ref.watch(appVersionProvider).value?.version ?? '');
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

/// 从邮件页点「回复」写的草稿：一封来信一份，没发出去的留着，下次点回复接着写。
final replyDraftsProvider = Provider<ReplyDrafts>(ReplyDrafts.new, name: 'replyDrafts');

class ReplyDrafts {
  ReplyDrafts(this._ref) : _drafts = MailDrafts(_ref.read(mailDeskProvider));

  final Ref _ref;
  final MailDrafts _drafts;
  final _byMail = <String, MailDraft>{};
  Map<String, dynamic>? _stored;

  Future<Map<String, dynamic>> _load() async {
    final text = await _ref.read(secretStoreProvider).read(MailKeys.drafts);
    return text == null || text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
  }

  /// 回复 [mail] 的那一份。
  Future<MailDraft> of(MailMessage mail) async {
    final key = mail.summary.key;
    final existing = _byMail[key];
    if (existing != null && existing.state != MailDraftState.sent) return existing;
    final stored = _stored ??= await _load();
    final draft = switch (stored[key]) {
      final Map<String, dynamic> json when existing == null => _drafts.restore(MailDraftData.fromJson(json)),
      _ => _drafts.create(account: mail.summary.account, original: mail),
    };
    draft.onSettled = () => unawaited(_save(key, draft));
    draft.addListener(() {
      if (draft.state == MailDraftState.sent) unawaited(_save(key, draft));
    });
    return _byMail[key] = draft;
  }

  Future<void> _save(String key, MailDraft draft) async {
    final stored = _stored ??= await _load();
    if (draft.isEmpty || draft.state == MailDraftState.sent) {
      if (stored.remove(key) == null) return;
    } else {
      stored[key] = MailDraftData.of(draft).toJson();
    }
    await _ref.read(secretStoreProvider).write(MailKeys.drafts, jsonEncode(stored));
  }
}
