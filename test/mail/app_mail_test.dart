// 邮箱对迷你应用开放：只给用户允许的那部分，整理了能恢复，新邮件叫醒应用。真的应用用示例「订阅归档」
// （miniapps/examples/newsletters）。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/background/mail_watch.dart';
import 'package:rucgo/capabilities/campus/common.dart';
import 'package:rucgo/capabilities/campus/mail.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/permissions.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/events/event_log.dart';
import 'package:rucgo/l10n/l10n_zh.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/mail/mail_tidy.dart';
import 'package:rucgo/miniapp/background.dart';
import 'package:rucgo/miniapp/permissions.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mail_tidy.dart';

import '../miniapp/example_apps.dart';
import '../support/reminders.dart';
import 'fake_mail.dart';

const _qq = MailAccount(id: 'qq', kind: MailKind.qq, address: '1@qq.com', code: 'x', imapHost: 'i', smtpHost: 's');

MailMessage _letter(int uid, String title, {String account = 'ruc', MailPerson from = teacher, bool bulk = false, bool seen = false, DateTime? at}) =>
    MailMessage(
      summary: MailSummary(
        account: account,
        folder: 'INBOX',
        uid: uid,
        subject: title,
        from: from,
        date: at ?? mailNow.subtract(Duration(hours: 100 - uid)),
        messageId: '<$account$uid>',
        seen: seen,
        unsubscribe: bulk ? MailUnsubscribe(link: Uri.parse('https://example.com/u')) : null,
      ),
      text: '正文$uid',
    );

const _shop = MailPerson('news@shop.com', '某商店');

class _Accounts extends MailAccountsNotifier {
  _Accounts(this.all);
  final List<MailAccount> all;
  @override
  Future<List<MailAccount>> build() async => all;
}

/// 用户允许过的应用。
class _App implements PermissionHolder {
  _App(this.id, {this.visible = true});
  @override
  final String id;
  @override
  String get name => id;
  @override
  bool visible;
  @override
  bool justTapped = false;
  @override
  Set<String> closedMailboxes = {};
  final needs = <PermissionNeed>[];
  @override
  Set<String> get scopes => const {'can:mail', 'can:mailManage', 'api:2'};
  @override
  Future<bool> permit(PermissionNeed need) async {
    needs.add(need);
    return true;
  }

  @override
  Future<PermissionStatus> status(PermissionNeed need) async => (status: 'granted', background: true);
  @override
  Future<PermissionStatus> request(PermissionNeed need) => status(need);
  @override
  Future<bool> confirm(Capability capability, String summary) async => fail('整理邮件不逐次确认');
}

/// Remi 做应用时的试跑。
class _Studio implements CapabilityCaller {
  @override
  String get id => 'app:studio';
  @override
  String get name => id;
  @override
  Set<String> get scopes => const {'mail'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late FakeMailClient client;
  late EventLog log;
  late ProviderContainer container;
  late CapabilityRegistry registry;
  late MailTidyStore store;
  final tidied = <MailTidy>[];

  void open(List<MailMessage> mails, [List<MailAccount> accounts = const [rucMail, _qq]]) {
    client = FakeMailClient(mails);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        mailAccountsProvider.overrideWith(() => _Accounts(accounts)),
        mailClientProvider.overrideWithValue(client),
        assistantClockProvider.overrideWithValue(() => mailNow),
        mailTidyStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(container.dispose);
    registry = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => dir)),
      ...mailCapabilities(CampusData(() async => container), log, () async => dir, tidied: () => (_, t) => tidied.add(t)),
    ]);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('app-mail');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    log = EventLog(() async => dir);
    store = MailTidyStore(() async => dir, now: () => mailNow);
    tidied.clear();
  });
  tearDown(() async {
    UserApps.installed = const [];
    await Future<void>.delayed(const Duration(milliseconds: 20));
    dir.deleteSync(recursive: true);
  });

  Future<Map<Object?, Object?>> call(String name, Map<String, Object?> args, CapabilityCaller caller) async =>
      (await registry.call('mail.$name@1', args, caller))! as Map;
  Future<List<Map<Object?, Object?>>> list(CapabilityCaller caller, [Map<String, Object?> args = const {}]) async =>
      ((await call('messages.list', args, caller))['mails']! as List).cast();
  Matcher error(String code) => throwsA(isA<CapabilityError>().having((e) => e.code, 'code', code));

  group('读', () {
    test('各邮箱合在一起，新的在前；按发件人、标题筛，权限只要那一部分；不让用的邮箱没有', () async {
      open([
        _letter(1, '开题安排'),
        _letter(2, '组会改期'),
        _letter(3, '促销', account: 'qq', from: _shop, bulk: true, seen: true),
        _letter(4, '去年', at: DateTime(2025)),
      ]);
      final app = _App('app:a');
      expect([for (final m in await list(app)) m['title']], ['促销', '组会改期', '开题安排']);
      expect(app.needs.single.range, {'title', 'inbox'});
      expect([for (final m in await list(app, {'from': '李老师', 'title': ['开题', '论文']})) m['title']], ['开题安排']);
      expect(app.needs.last.range, {'title', 'from=李老师'});
      expect([for (final m in await list(app, {'unread': true})) m['title']], ['组会改期', '开题安排']);
      expect((await list(app)).first, containsPair('subscription', true));
      app.closedMailboxes = {'qq'};
      expect([for (final m in await list(app)) m['mailbox']], everyElement('zhangyu@ruc.edu.cn'));
      await expectLater(registry.call('mail.messages.list@1', {'from': 3}, app), error(CapabilityError.invalid));
    });

    test('一个邮箱连不上照给其余的并说明；全都连不上才报错；没有邮箱时不问用户', () async {
      open([_letter(1, '开题安排'), _letter(2, '促销', account: 'qq')]);
      final app = _App('app:a');
      client.failures['qq'] = const MailUnreachable('imap.qq.com');
      final r = await call('messages.list', {}, app);
      expect((r['mails']! as List).length, 1);
      expect(r['failed'], ['1@qq.com']);
      client.failures['ruc'] = const MailAuthFailure();
      await expectLater(list(app), throwsA(isA<CapabilityError>()));

      open([], const []);
      final asked = _App('app:b');
      await expectLater(list(asked), error(CapabilityError.notAvailable));
      expect(asked.needs, isEmpty);
    });

    test('读正文只认给过这个应用的编号，移走以后失效', () async {
      open([_letter(1, '开题安排')]);
      final a = _App('app:a'), b = _App('app:b');
      final id = (await list(a)).single['id']! as String;
      final mail = await call('messages.get', {'id': id}, a);
      expect((mail['text'], mail['title'], mail['unread']), ('正文1', '开题安排', true));
      await expectLater(call('messages.get', {'id': id}, b), error(CapabilityError.invalid));
      final forged = '${id.split('.').first}x.${id.split('.').last}';
      await expectLater(call('messages.get', {'id': forged}, a), error(CapabilityError.invalid));
      a.closedMailboxes = {'ruc'};
      await expectLater(call('messages.get', {'id': id}, a), error(CapabilityError.invalid));
    });

    test('Remi 做应用时的试跑照给 Remi 设的范围', () async {
      open([_letter(1, '开题安排'), _letter(2, '促销', from: _shop), _letter(3, '私信', account: 'qq')], [
        rucMail.copyWith(blocked: const [_shop]),
        _qq.copyWith(remi: false),
      ]);
      expect([for (final m in await list(_Studio())) m['title']], ['开题安排']);
    });
  });

  group('整理', () {
    test('删除：没有「已删除」的先建一个，记下来，恢复就移回收件箱；恢复过的不再删', () async {
      open([_letter(1, '开题安排'), _letter(2, '促销', from: _shop)]);
      final app = _App('app:a');
      final ids = [for (final m in await list(app)) m['id']! as String];
      expect(await call('messages.trash', {'ids': ids}, app), {'done': 2, 'changed': true, 'skipped': <String>[]});
      expect(client.folderList.last.name, '已删除');
      expect(await list(app), isEmpty);
      // 再删一次：已经不在收件箱里，不动。
      expect(await call('messages.trash', {'ids': ids}, app), {'done': 0, 'changed': false, 'skipped': ids});
      final tidy = (await store.all(app: 'app:a')).single;
      expect((tidy.kind, tidy.background, tidy.mails.length), (MailTidyKind.trash, false, 2));
      expect(tidied.single.id, tidy.id);

      final tidier = container.read(mailTidierProvider);
      final shop = tidy.mails.firstWhere((m) => m.from == '某商店');
      final r = await tidier.restore(tidy, mails: [shop]);
      expect((r.missing, r.tidy.left.length), (0, 1));
      final back = await list(app);
      expect(back.single['title'], '促销');
      // 用户恢复过的，应用不能又移走，但能标记。
      final id = back.single['id']! as String;
      expect(await call('messages.trash', {'ids': id}, app), {'done': 0, 'changed': false, 'skipped': [id]});
      expect(await call('messages.mark', {'ids': id, 'read': true}, app), {'done': 1, 'changed': true, 'skipped': <String>[]});
      expect((await list(app)).single['unread'], isFalse);
      // 用户自己点的，照办。
      app.justTapped = true;
      expect(await call('messages.trash', {'ids': id}, app), {'done': 1, 'changed': true, 'skipped': <String>[]});
      await tidier.restore((await store.all()).firstWhere((t) => t.kind == MailTidyKind.trash && t.mails.length == 1));

      expect((await tidier.restore((await store.all()).firstWhere((t) => t.kind == MailTidyKind.trash && t.mails.length == 2))).missing, 0);
      expect((await list(app)).length, 2);
    });

    test('服务器没说新编号，按 Message-ID 找；用户自己彻底删掉的，恢复时说少了几封', () async {
      open([_letter(1, '开题安排'), _letter(2, '促销', from: _shop)]);
      client.silentMove = true;
      final app = _App('app:a');
      await call('messages.trash', {'ids': [for (final m in await list(app)) m['id']]}, app);
      final tidy = (await store.all()).single;
      expect(tidy.mails.first.targetUid, isNull);
      await client.erase(rucMail, '已删除', [client.arrived.first.summary.uid]);
      final r = await container.read(mailTidierProvider).restore(tidy);
      expect((r.missing, r.tidy.left.length), (1, 1));
      expect((await list(app)).length, 1);
    });

    test('服务器不让建文件夹：报出原因，什么也没动', () async {
      open([_letter(1, '开题安排')]);
      client.refuseFolders = true;
      final app = _App('app:a');
      final id = (await list(app)).single['id'];
      await expectLater(call('messages.trash', {'ids': id}, app),
          throwsA(isA<CapabilityError>().having((e) => e.message, 'message', contains('不允许新建文件夹'))));
      expect(await store.all(), isEmpty);
      expect((await list(app)).length, 1);
    });

    test('归档、移到文件夹、标记；后台做的不弹提示；标记恢复成原来各自的样子', () async {
      open([_letter(1, '甲'), _letter(2, '乙', seen: true), _letter(3, '丙')]);
      final app = _App('app:a', visible: false);
      final [c, b, a] = [for (final m in await list(app)) m['id']! as String];
      expect(await call('messages.mark', {'ids': [a, b], 'read': true}, app), {'done': 2, 'changed': true, 'skipped': <String>[]});
      final marked = (await store.all()).single;
      // 本来就读过的没有动，不记。
      expect([for (final m in marked.mails) m.title], ['甲']);
      await container.read(mailTidierProvider).restore(marked);
      expect([for (final m in await list(app, {'unread': true})) m['title']], ['丙', '甲']);

      final folders = (await registry.call('mail.folders.list@1', null, app))! as List;
      expect([for (final f in folders) (f as Map)['name']], containsAll(['课程', '广告邮件']));
      await call('messages.move', {'ids': a, 'folder': 'Ads'}, app);
      await call('messages.move', {'ids': b}, app);
      await expectLater(call('messages.move', {'ids': c, 'folder': '没有'}, app), error(CapabilityError.invalid));
      expect([for (final (_, to) in client.moved) to], ['Ads', '归档']);
      expect(tidied, isEmpty);
      expect((await store.all()).every((t) => t.background), isTrue);
    });

    test('记录留 30 天；应用删了一并删', () async {
      open([_letter(1, '甲')]);
      final app = _App('app:a');
      await call('messages.trash', {'ids': (await list(app)).single['id']}, app);
      final later = MailTidyStore(() async => dir, now: () => mailNow.add(const Duration(days: 31)));
      expect((await store.all()).length, 1);
      await store.clear(app: 'app:other');
      expect((await store.all()).length, 1);
      expect(await later.all(), isEmpty);
      expect(await store.all(), isEmpty);
    });
  });

  group('权限', () {
    test('范围：全部收件箱盖住各个筛选，但不含正文；窄的不盖宽的', () {
      const all = PermissionGrant(PermissionLevel.inUse, range: {'title', 'inbox'});
      expect(all.covers({'title', 'from=教务处'}), isTrue);
      expect(all.covers({'body'}), isFalse);
      const some = PermissionGrant(PermissionLevel.inUse, range: {'title', 'from=教务处'});
      expect(some.covers({'title', 'inbox'}), isFalse);
      expect(some.covers({'title', 'from=李老师'}), isFalse);
      String? said(Set<String> range) => permissionRange(PermissionNeed(AppPermission.mail, range: range));
      expect(said({'title', 'inbox'}), '收件箱的全部邮件，标题');
      expect(said({'title', 'body', 'from=教务处', 'from=李老师'}), '发件人含「教务处」「李老师」的邮件，标题与正文');
    });

    test('不让读取的也不能整理；清单里读出筛选与后台的时候', () async {
      AppPermissions.useRoot(dir);
      await AppPermissions.set(newslettersApp.caller, 'mailManage', PermissionLevel.always);
      final gate = PermissionGate(newslettersApp, inUse: () => true);
      const move = PermissionNeed(AppPermission.mailManage, range: {'move'});
      expect(await gate.permit(move), isTrue);
      await AppPermissions.set(newslettersApp.caller, 'mail', PermissionLevel.denied);
      await expectLater(gate.permit(move), error(CapabilityError.notPermitted));
      const manifest = {
        'events': ['mail'],
        'mail': [
          {'from': '教务处'},
        ],
        'reads': ['mail.messages.get', 'mail.messages.trash'],
      };
      expect(declaredRange(manifest, AppPermission.mail), {'from=教务处', 'body'});
      expect(declaredRange(manifest, AppPermission.mailManage), {'trash'});
      expect(backgroundTiming(manifest, AppPermission.mail), '收到新邮件时');
      expect(backgroundTiming(manifest, AppPermission.mailManage), '收到新邮件时');
    });

    test('从代码里认出用到的，后台读的要写 background', () {
      final sdk = File('miniapps/sdk/rucgo.ts').readAsStringSync();
      final reads = scanReads(sdk, ["on('mail', { from: '教务处' }, (m) => mail.archive(m.mailId)); mail.get(id)"]);
      expect(reads, containsAll(['mail.messages.events', 'mail.messages.move', 'mail.messages.get']));
      expect(reads, isNot(contains('mail.messages.trash')));
    });
  });

  group('新邮件', () {
    test('第一次只记位置；之后按筛选、按邮箱交给应用，恢复回来的不算；没开通知的邮箱不通知', () async {
      open([_letter(1, '旧的')], const [_qq]);
      final prefs = MemoryPrefs();
      final port = FakeNotifications();
      final mails = [_letter(1, '旧的', account: 'qq')];
      client = FakeMailClient(mails);
      Future<bool> watch({Set<String> restored = const {}}) => watchMail(
          client: client, accounts: const [_qq], preferences: prefs, port: port, l10n: L10nZh(), log: log, forApps: {'qq'}, restored: restored);
      expect(await watch(), isFalse);
      mails.addAll([
        _letter(2, '促销', account: 'qq', from: _shop, bulk: true, seen: true),
        _letter(3, '调课', account: 'qq'),
        _letter(4, '恢复的', account: 'qq'),
      ]);
      expect(await watch(restored: {'<qq4>'}), isTrue);
      expect(await watch(), isFalse);
      expect(port.mails, isEmpty);

      final app = _App('app:a', visible: false);
      expect(await call('messages.events', {'filter': {'from': '某商店'}}, app), {'events': <Object?>[], 'latest': 2});
      expect(app.needs.single.range, {'title', 'from=某商店'});
      final r = await call('messages.events', {'after': 0, 'filter': {'from': '某商店'}}, app);
      final event = (r['events']! as List).single as Map;
      expect((event['title'], event['subscription'], event['mailbox']), ('促销', true, '1@qq.com'));
      expect(event.keys, isNot(contains('messageId')));
      app.closedMailboxes = {'qq'};
      expect((await call('messages.events', {'after': 0}, app))['events'], isEmpty);
    });

    test('有应用在后台等新邮件、用户始终允许、没关掉那个邮箱，才为它去看', () async {
      AppPermissions.useRoot(dir);
      UserApps.installed = const [newslettersApp];
      expect(mailboxesForApps(const [rucMail, _qq]), isEmpty);
      await AppPermissions.set(newslettersApp.caller, 'mail', PermissionLevel.always);
      expect(mailboxesForApps(const [rucMail, _qq]), {'ruc', 'qq'});
      await AppPermissions.setMailbox(newslettersApp.caller, 'qq', false);
      expect(mailboxesForApps(const [rucMail, _qq]), {'ruc'});
    });

    test('示例应用：来信在后台归档选中发件人的订阅，记进整理记录', () async {
      AppPermissions.useRoot(dir);
      UserApps.installed = const [newslettersApp];
      for (final key in ['mail', 'mailManage']) {
        await AppPermissions.set(newslettersApp.caller, key, PermissionLevel.always);
      }
      open([_letter(1, '促销', from: _shop, bulk: true), _letter(2, '开题安排')], const [rucMail]);
      await CallerStores(() async => dir).write(newslettersApp.caller, (m) => m['auto'] = ['news@shop.com']);
      // 装上以后第一遍只记从哪里起。
      await runMiniAppWithoutUi(newslettersApp, registry);
      await log.add(EventKinds.mail, news: true, [
        for (final m in client.mails) (key: m.summary.key, at: m.summary.date, data: mailEventData(m.summary, rucMail)),
      ]);
      await runMiniAppWithoutUi(newslettersApp, registry);
      final tidy = (await store.all()).single;
      expect((tidy.app, tidy.kind, tidy.background, tidy.mails.single.title), (newslettersApp.caller, MailTidyKind.archive, true, '促销'));
      expect(client.moved, [('ruc/INBOX/1', '归档')]);
    });
  });
}
