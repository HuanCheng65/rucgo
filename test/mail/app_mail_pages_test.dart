/// 迷你应用用邮箱的界面：两次授权、整理后的撤销、「邮件」权限页与整理记录。给 MAIL_SHOTS、MAIL_SHOTS_FONT 和
/// FLUTTER_ROOT 就出截图。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/campus/common.dart';
import 'package:rucgo/capabilities/campus/mail.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/events/event_log.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/mail/mail_tidy.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/mail_undo.dart';
import 'package:rucgo/miniapp/manage/app_page.dart';
import 'package:rucgo/miniapp/manage/permission_pages.dart';
import 'package:rucgo/miniapp/permissions.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/capabilities.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mail_tidy.dart';

import '../miniapp/example_apps.dart';
import 'fake_mail.dart';

final _shots = Platform.environment['MAIL_SHOTS'];

const _qq = MailAccount(id: 'qq', kind: MailKind.qq, address: '10001@qq.com', code: 'x', imapHost: 'i', smtpHost: 's');
const _shop = MailPerson('news@shop.example.com', '示例书店');
const _news = MailPerson('weekly@example.org', '设计周刊');

MailMessage _letter(int uid, String title, MailPerson from, {bool bulk = true}) => MailMessage(
  summary: MailSummary(
    account: 'ruc',
    folder: 'INBOX',
    uid: uid,
    subject: title,
    from: from,
    date: mailNow.subtract(Duration(days: 20 - uid)),
    messageId: '<ruc$uid>',
    unsubscribe: bulk ? MailUnsubscribe(link: Uri.parse('https://example.com/u')) : null,
  ),
  text: title,
);

class _Accounts extends MailAccountsNotifier {
  @override
  Future<List<MailAccount>> build() async => const [rucMail, _qq];
}

Future<void> _fonts() async {
  Future<void> load(String family, String path) async =>
      (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
  await load('Roboto', Platform.environment['MAIL_SHOTS_FONT']!);
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  await load('MaterialIcons', '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('授权、删除、撤销、权限页里恢复（${brightness.name}）', (tester) async {
      if (_shots != null) await tester.runAsync(_fonts);
      final dir = Directory.systemTemp.createTempSync('app-mail-pages');
      addTearDown(() => dir.deleteSync(recursive: true));
      addTearDown(() => UserApps.installed = const []);
      addTearDown(MiniAppHosts.stopAll);
      // 上一项测试留下的读取结果带着它自己的假时钟，在这一项里等不完。
      rootBundle.clear();
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      AppPermissions.useRoot(dir);
      AppPermissions.clock = () => mailNow;
      addTearDown(() => AppPermissions.clock = DateTime.now);
      UserApps.installed = const [newslettersApp];

      final client = FakeMailClient([
        _letter(1, '开学书单', _shop),
        _letter(2, '周末满减', _shop),
        _letter(3, '会员日', _shop),
        _letter(4, '第 120 期', _news),
        _letter(5, '组会改期', teacher, bulk: false),
      ]);
      final store = MailTidyStore(() async => dir, now: () => mailNow);
      late final ProviderContainer container;
      final registry = CapabilityRegistry([
        ...storeCapabilities(CallerStores(() async => dir)),
        ...mailCapabilities(CampusData(() async => container), EventLog(() async => dir), () async => dir,
            tidied: () => showMailTidied),
      ]);
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          capabilityRegistryProvider.overrideWithValue(registry),
          mailAccountsProvider.overrideWith(_Accounts.new),
          mailClientProvider.overrideWithValue(client),
          assistantClockProvider.overrideWithValue(() => mailNow),
          mailTidyStoreProvider.overrideWithValue(store),
        ],
      );

      Future<void> settle([int turns = 12]) async {
        for (var i = 0; i < turns; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      Future<void> until(Finder finder) async {
        for (var i = 0; i < 200 && finder.evaluate().isEmpty; i++) {
          await settle(1);
        }
        if (finder.evaluate().isEmpty) debugPrint('XX ${[for (final e in find.byType(RichText).evaluate()) (e.widget as RichText).text.toPlainText()]}');
        expect(finder, findsWidgets);
        await settle();
      }

      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text).last);
        await tester.tap(find.text(text).last);
        await settle();
      }

      Future<void> shot(String name) async {
        if (_shots == null) return;
        final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 2);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$_shots/app-${brightness.name}-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
        });
      }

      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            navigatorKey: navigator,
            debugShowCheckedModeBanner: false,
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            theme: rucTheme(brightness),
            home: const MiniAppScreen(app: newslettersApp),
          ),
        ),
      ));

      // 读取：第一次用到时问；会在后台读的紧接着问后台。
      await until(find.text('使用时允许'));
      expect(find.textContaining('收件箱的全部邮件', findRichText: true), findsOneWidget);
      await shot('ask');
      await tap('使用时允许');
      await until(find.text('始终允许'));
      await shot('ask-background');
      await tap('始终允许');
      await until(find.text('3 封'));
      expect(find.text('组会改期'), findsNothing);
      await tap('示例书店');

      // 整理是另一项，另外问；做完直接提示，能撤销。
      await tap('全部删除');
      await until(find.text('使用时允许'));
      expect(client.moved, isEmpty);
      await shot('ask-manage');
      await tap('使用时允许');
      await until(find.text('仅使用时允许'));
      await tap('仅使用时允许');
      await until(find.text('已删除 3 封'));
      await shot('undo');
      expect(client.moved, hasLength(3));
      await until(find.text('没有这位发件人的邮件'));
      await tap('撤销');
      await until(find.text('会员日'));
      expect(find.text('3 封'), findsWidgets);
      await tap('全部删除');
      await until(find.text('已删除 3 封'));
      await settle(100);

      // 权限页：两项、邮箱、记录。
      navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const MiniAppManagePage(id: 'newsletters')));
      await settle();
      await shot('manage');
      expect(find.text('邮件'), findsOneWidget);
      await tap('邮件');
      expect(find.byType(AppPermissionPage), findsOneWidget);
      expect(find.text('读取邮件'), findsWidgets);
      expect(find.text('整理邮件'), findsWidgets);
      await shot('permission');
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -3000));
      await settle();
      expect(find.text('整理记录'), findsOneWidget);
      await shot('permission-end');
      await tap('10001@qq.com');
      expect(AppPermissions.closedMailboxes(newslettersApp.caller), {'qq'});
      expect(find.text('已恢复'), findsOneWidget);
      // 最上面是最近一次。
      await tester.tap(find.text('已删除 3 封').first);
      await settle();
      if (find.text('全部恢复').evaluate().isEmpty) {
        navigator.currentState!.pop();
        await settle();
        await tester.tap(find.text('已删除 3 封').last);
        await settle();
      }
      await tester.tap(find.text('恢复').first);
      await until(find.text('已恢复'));
      await shot('tidy');
      await tap('全部恢复');
      await settle(60);
      await shot('tidy-done');
      expect(find.text('已恢复'), findsNWidgets(3));
      expect(find.text('全部恢复'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await settle(4);
      MiniAppHosts.stopAll();
      container.dispose();
      await settle(4);
    });
  }
}
