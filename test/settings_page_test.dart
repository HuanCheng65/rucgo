import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/calendar/calendar_sync.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/developer_mode.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/state/snapshots.dart';
import 'package:rucgo/systems/local_data.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart' show LlmError;
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/auth.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mailbox.dart';
import 'package:rucgo/ui/assistant/assistant_model_page.dart';
import 'package:rucgo/ui/assistant/assistant_settings_page.dart';
import 'package:rucgo/ui/assistant/remi_mail_page.dart';
import 'package:rucgo/ui/mail/mail_prefs_page.dart';
import 'package:rucgo/ui/settings/location_page.dart';
import 'package:rucgo/ui/settings/reminders_page.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/ui/settings/account_page.dart';
import 'package:rucgo/ui/settings/settings_page.dart';
import 'package:rucgo/ui/settings/settings_entries.dart';
import 'package:rucgo/ui/settings/settings_widgets.dart';
import 'package:rucgo/agent/tasks/task_log.dart' show ChatTurnEntry, ChatTurnStatus;
import 'package:rucgo/python/python.dart';
import 'package:rucgo/state/python.dart';
import 'package:rucgo/ui/assistant/python_page.dart';
import 'package:rucgo/ui/settings/storage_page.dart';

import 'agent/fake_data.dart' show FixedAuthSettings, NoCheckModel;
import 'mail/fake_mail.dart' show rucMail;
import 'support/auth.dart';
import 'support/calendar.dart';
import 'support/reminders.dart';
import 'support/settings.dart';
import 'support/update.dart';
import 'voice/fake_voice.dart';

/// 设置页渲染一遍，并守住几件事：外观、语言改了立即生效；存储空间按目录量出来的
/// 大小显示。
/// 页面测试不碰真文件：真实的磁盘读写在 widget 测试的假时钟里走不完。量目录本身
/// 另有一条普通测试。
/// 只记清过几次的快照存储。
class _Snapshots implements SnapshotStore {
  var cleared = 0;

  @override
  Future<void> clear() async => cleared++;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('存储空间页不该用到 ${invocation.memberName}');
}

/// 不碰磁盘的 Python：装了四个库。
class _Python extends Python {
  _Python() : super(support: () async => throw StateError('不该读磁盘'));

  static const _mb = 1024 * 1024;
  var now = const PythonUsage(
    runtime: 68 * _mb,
    libraries: 105 * _mb,
    installed: [
      (name: 'pandas', bytes: 48 * _mb),
      (name: 'numpy', bytes: 31 * _mb),
      (name: 'matplotlib', bytes: 24 * _mb),
      (name: 'six', bytes: _mb),
      (name: 'cycler', bytes: _mb),
    ],
  );
  var busy = false;

  @override
  Future<bool> clearLibraries() async {
    if (busy) return false;
    now = PythonUsage(runtime: now.runtime);
    return true;
  }

  @override
  Future<bool> remove() async {
    if (busy) return false;
    now = const PythonUsage();
    return true;
  }

  @override
  Future<void> download() async => downloading.value = 0.4;

  void finish() {
    now = const PythonUsage(runtime: 68 * _mb);
    downloading.value = null;
  }
}

class _FixedUsage implements LocalDataUsage {
  @override
  Future<Map<LocalDataKind, int>> measure() async => {
        LocalDataKind.photos: 1500,
        LocalDataKind.attachments: 3 * 1024 * 1024,
        LocalDataKind.timetables: 0,
        LocalDataKind.offline: 800 * 1024,
        LocalDataKind.finance: 0,
        LocalDataKind.exchangeLog: 0,
        LocalDataKind.mail: 0,
        LocalDataKind.courses: 0,
        LocalDataKind.updates: 0,
        LocalDataKind.images: 0,
      };

  @override
  Future<void> clearTemporary() async {}
}

const _student = Identity(
  code: '2026000000', name: '某某', category: '学生', alumni: false,
  orgCode: '101700', orgName: '信息学院', levelText: '硕士');

class _Portal implements PortalRepository {
  @override
  Future<Account> account() async => const Account(identities: [_student], currentCode: '2026000000');

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('设置页不该用到 ${invocation.memberName}');
}

class _Sessions implements SessionManager {
  @override
  Future<Never> probe(RemoteSystem system, {List<String>? hops, bool refresh = true}) async =>
      throw SessionExpired(system, system.probe, system.probe);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('设置页不该用到 ${invocation.memberName}');
}

class _Chat extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );

  @override
  Future<void> save(AssistantConfig config) async => state = AsyncData(config);
}

class _Mailboxes extends MailAccountsNotifier {
  _Mailboxes(this.accounts);
  final List<MailAccount> accounts;

  @override
  Future<List<MailAccount>> build() async => accounts;

  @override
  Future<void> change(String id, MailAccount Function(MailAccount account) edit) async =>
      state = AsyncData([for (final a in state.requireValue) a.id == id ? edit(a) : a]);
}

/// 给了 SETTINGS_SHOTS（一个文件夹）就把各页存成图。
final _shots = Platform.environment['SETTINGS_SHOTS'];
final _boundary = GlobalKey();

Future<void> _loadFonts() async {
  if (_shots == null) return;
  Future<ByteData> file(String path) async => ByteData.sublistView(await File(path).readAsBytes());
  final root = Platform.environment['FLUTTER_ROOT']!;
  for (final (family, path) in [
    ('Roboto', Platform.environment['MAIL_SHOTS_FONT']!),
    ('MaterialIcons', '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
    ('Manrope', 'assets/fonts/Manrope.ttf'),
  ]) {
    await (FontLoader(family)..addFont(file(path))).load();
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final box = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 1.5);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(_loadFonts);

  late _Snapshots snapshots;
  late MemoryChatStore chats;
  late _Python python;
  setUp(() {
    chats = MemoryChatStore();
    python = _Python();
  });

  Future<ProviderContainer> show(WidgetTester tester, {
    bool developer = false,
    bool allowed = true,
    List<MailAccount> mailboxes = const [],
    Widget home = const SettingsPage(),
    Brightness? brightness,
  }) async {
    snapshots = _Snapshots();
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs({if (developer) DeveloperKeys.mode: true})),
        portalRepositoryProvider.overrideWithValue(_Portal()),
        sessionManagerProvider.overrideWithValue(_Sessions()),
        authGateProvider.overrideWithValue(AuthGate(FakeAuth())),
        assistantConfigProvider.overrideWith(_Chat.new),
        voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
        chatStoreProvider.overrideWithValue(chats),
        pythonProvider.overrideWithValue(python),
        pythonUsageProvider.overrideWith((_) async => python.now),
        pythonSupportedProvider.overrideWith((_) async => true),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        modelListProvider.overrideWithValue((_) async => throw const LlmError('offline')),
        settingsProvider.overrideWith(MemorySettings.new),
        mailAccountsProvider.overrideWith(() => _Mailboxes(mailboxes)),
        mailWatchSchedulerProvider.overrideWithValue((_, _) async {}),
        fixedUpdate(),
        localDataUsageProvider.overrideWithValue(_FixedUsage()),
        snapshotStoreProvider.overrideWithValue(snapshots),
        reminderSchedulerProvider.overrideWithValue(ReminderScheduler(
          port: FakeNotifications()..allowed = allowed,
          settings: ReminderSettings(MemoryPrefs()),
          locale: () => null,
        )),
        calendarEngineProvider.overrideWithValue(CalendarSync(port: FakeCalendar(), prefs: MemoryPrefs())),
        appVersionProvider.overrideWithValue(AsyncData(PackageInfo(
          appName: 'RUCGo',
          packageName: 'me.starrydream.rucgo',
          version: '1.0.0',
          buildNumber: '1',
        ))),
      ],
      // 与 RucGoApp 一样从设置里取主题与语言，才看得出「改了立即生效」。
      child: Consumer(
        builder: (context, ref, _) {
          final settings = ref.watch(settingsProvider);
          return RepaintBoundary(key: _boundary, child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: settings.locale ?? const Locale('zh'),
            themeMode: brightness == Brightness.dark ? ThemeMode.dark : settings.theme,
            theme: rucTheme(Brightness.light),
            darkTheme: rucTheme(Brightness.dark),
            home: home,
          ));
        },
      ),
    ));
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byWidget(home)));
  }

  testWidgets('首页：搜索框、账号卡、四组类别，右侧给出当前取值', (tester) async {
    await show(tester);

    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('某某'), findsOneWidget);
    expect(find.text('学生 · 信息学院'), findsOneWidget);
    for (final title in ['通知', '日历同步', '桌面小组件', '今天', '校园卡', '邮箱', '位置与地图', 'Remi', '迷你应用', '模型', '外观', '语言', '存储空间', '关于 RUCGo']) {
      expect(find.text(title), findsOneWidget, reason: title);
    }
    // 退出登录、调试、安全与隐私都不在首页了。
    for (final title in ['退出登录', '调试', '安全与隐私']) {
      expect(find.text(title), findsNothing, reason: title);
    }
    expect(find.text('DeepSeek · deepseek-flash'), findsOneWidget);
    expect(find.text('跟随系统'), findsNWidgets(2));
    expect(find.text('177 MB'), findsOneWidget);
    // 通知默认开着上课、考试、预约、活动、电量、申请有结果、自动任务七项，余额低默认
    // 关；这个身份是研究生，还有新成绩一项。
    expect(find.text('已开启 11 项'), findsOneWidget);
    expect(find.text('1.0.0'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
  });

  testWidgets('系统没给通知权限时，通知一行写「未开启」', (tester) async {
    await show(tester, allowed: false);
    expect(find.textContaining('已开启'), findsNothing);
    expect(find.descendant(of: find.widgetWithText(SettingsCategoryRow, '通知'), matching: find.text('未开启')),
        findsOneWidget);
  });

  testWidgets('点账号卡进账号页：身份、登录，最下面退出登录', (tester) async {
    await show(tester);
    await tester.tap(find.text('某某'));
    await tester.pumpAndSettle();
    expect(find.byType(AccountPage), findsOneWidget);
    expect(find.text('身份'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('退出登录'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('退出登录'), findsOneWidget);
  });

  testWidgets('校园卡开了验证时取值写「验证 N 项」', (tester) async {
    final container = await show(tester);
    await container.read(settingsProvider.notifier).setGuarded(AuthScope.payCode, true);
    await tester.pumpAndSettle();
    expect(find.text('验证 1 项'), findsOneWidget);
  });

  testWidgets('外观三档单选，选深色立即变深', (tester) async {
    final container = await show(tester);
    await tester.ensureVisible(find.text('外观'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).theme, ThemeMode.dark);
    expect(Theme.of(tester.element(find.text('深色'))).brightness,
        Brightness.dark);

    await tester.tap(find.text('跟随系统'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).theme, ThemeMode.system);
  });

  group('搜索', () {
    testWidgets('输入时分组收起，列出设置项与所在位置；点了跳过去并指出那一行', (tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), '显示内容');
      await tester.pumpAndSettle();
      expect(find.text('通知'), findsNothing);
      expect(find.text('某某'), findsNothing);
      expect(find.text('显示内容'), findsWidgets);
      expect(find.text('今天'), findsOneWidget);

      await tester.tap(find.text('今天'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(SettingsSpotlight), findsOneWidget);
      expect(find.descendant(of: find.byType(SettingsSpotlight), matching: find.text('显示内容')), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('没开开发者模式时搜不到调试页', (tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), '调试');
      await tester.pumpAndSettle();
      expect(find.text('会话调试'), findsNothing);
      expect(find.text('关于 RUCGo › 调试'), findsNothing);
    });

    testWidgets('按所在位置也搜得到：「调试」列出调试页里的各项', (tester) async {
      await show(tester, developer: true);
      await tester.enterText(find.byType(TextField), '调试');
      await tester.pumpAndSettle();
      expect(find.text('会话调试'), findsOneWidget);
      expect(find.text('关于 RUCGo › 调试'), findsWidgets);
    });

    testWidgets('没有对得上的写「无匹配的设置项」；清空后分组回来', (tester) async {
      await show(tester);
      await tester.enterText(find.byType(TextField), '不存在的设置');
      await tester.pumpAndSettle();
      expect(find.text('无匹配的设置项'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(find.text('通知'), findsOneWidget);
    });

    for (final mailboxes in const [<MailAccount>[], [rucMail]]) {
      testWidgets('索引里的每一项都能跳到所在的页并找到那一行${mailboxes.isEmpty ? '' : '：添加了邮箱'}', (tester) async {
        final container = await show(tester, developer: true, mailboxes: mailboxes);
        // 有效期、日历的同步内容只在开着时显示，也一并核对。
        await container.read(settingsProvider.notifier).setGuarded(AuthScope.cardFace, true);
        await tester.pumpAndSettle();
        final context = tester.element(find.byType(SettingsPage));
        final entries = settingsIndex(L10n.of(context), container.read);
        expect(entries.length, greaterThan(60));
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        for (final e in entries) {
          if (e.page == null) continue;
          e.go(context);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          final where = '${e.path.join(' › ')} › ${e.title}';
          expect(find.byType(SettingsSpotlight), findsOneWidget, reason: where);
          expect(
            find.descendant(of: find.byType(SettingsSpotlight), matching: find.textContaining(e.title)),
            findsWidgets,
            reason: where,
          );
          navigator.pop();
          await tester.pumpAndSettle();
        }
      });
    }
  });

  group('添加了邮箱', () {
    const mailboxes = [
      rucMail,
      MailAccount(id: 'qq', kind: MailKind.qq, address: 'zhangyu@qq.com', code: 'x', imapHost: 'imap', smtpHost: 'smtp'),
    ];

    testWidgets('Remi › 邮件：关掉一个邮箱，下面的范围收起，Remi 一行只写剩下的', (tester) async {
      final container = await show(tester, mailboxes: mailboxes, home: const RemiMailPage());
      final rows = find.byType(SettingsTile).evaluate().length;
      await tester.tap(find.byType(Switch).last);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsTile).evaluate().length, lessThan(rows));
      final after = container.read(mailAccountsProvider).requireValue;
      expect([for (final a in after) a.remi], [true, false]);
      expect(MailAccount.fromJson(after.last.toJson()).remi, isFalse);
    });

    testWidgets('通知页按邮箱开关新邮件通知', (tester) async {
      final container = await show(tester, mailboxes: mailboxes, home: const RemindersPage());
      final row = find.widgetWithText(SettingsSwitchTile, 'QQ 邮箱');
      await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(container.read(mailPrefsProvider).notifies(mailboxes.last), isTrue);
    });

    for (final (name, page) in <(String, Widget)>[
      ('home', const SettingsPage()),
      ('mail', const MailPrefsPage()),
      ('remi', const AssistantSettingsPage()),
      ('remi-mail', const RemiMailPage()),
      ('model', const ModelSettingsPage()),
      ('location', const LocationPage()),
      ('reminders', const RemindersPage()),
    ]) {
      for (final brightness in Brightness.values) {
        testWidgets('截图 $name ${brightness.name}', skip: _shots == null, (tester) async {
          await show(tester, mailboxes: mailboxes, home: page, brightness: brightness);
          await _shot(tester, '$name-${brightness.name}');
          await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
          await tester.pumpAndSettle();
          await _shot(tester, '$name-${brightness.name}-2');
        });
      }
    }
  });

  testWidgets('选了 English，界面立即换成英文', (tester) async {
    await show(tester);
    // 设置页加了「底栏」一行后，「语言」落在首屏之外。
    await tester.ensureVisible(find.text('语言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('语言'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();

    expect(find.text('Language'), findsOneWidget);
    expect(find.text('Simplified Chinese'), findsOneWidget);
  });

  Future<void> open(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.pumpAndSettle();
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> addChat(String id, String question, int bytes) async {
    await chats.append(id, ChatTurnEntry(DateTime(2026, 12, 25), question: question, answer: '好', steps: const [], cards: const [], status: ChatTurnStatus.done));
    await chats.putFile(id, 'a.xlsx', Uint8List(bytes));
  }

  testWidgets('存储空间：总数算全部，各项大的在前，没有占用的不列', (tester) async {
    await addChat('a', '统计问卷', 9 * 1024 * 1024);
    await show(tester, home: const StoragePage());
    await _shot(tester, 'storage');

    expect(find.text('186 MB'), findsOneWidget);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('Python'), lessThan(top('对话记录')));
    expect(top('对话记录'), lessThan(top('缓存')));
    expect(find.text('迷你应用'), findsNothing);
  });

  testWidgets('缓存：按类列出；清理离线数据是单独一行，先确认，点大小那行不动', (tester) async {
    await show(tester, home: const StoragePage());
    await open(tester, '缓存');
    await _shot(tester, 'storage-cache');
    expect(find.text('头像与卡面照片'), findsOneWidget);
    expect(find.text('1.5 KB'), findsOneWidget);
    expect(find.text('3.0 MB'), findsOneWidget);
    expect(find.text('800 KB'), findsOneWidget);
    expect(find.text('课表与校历'), findsNothing);
    expect(
      tester.getTopLeft(find.text('通知附件')).dy,
      lessThan(tester.getTopLeft(find.text('离线数据')).dy),
    );

    await open(tester, '离线数据');
    expect(snapshots.cleared, 0);
    await open(tester, '清理离线数据');
    expect(snapshots.cleared, 0);
    await tester.tap(find.text('清理').last);
    await tester.pumpAndSettle();
    expect(snapshots.cleared, 1);
    expect(find.text('已清理离线数据'), findsOneWidget);
    await open(tester, '通知附件');
    expect(snapshots.cleared, 1);
  });

  testWidgets('对话记录：大的在前，删一段、删全部都先确认', (tester) async {
    await addChat('a', '今天有什么课', 100);
    await addChat('b', '统计问卷', 9 * 1024 * 1024);
    await addChat('c', '做一份汇报', 2 * 1024 * 1024);
    await show(tester, home: const StoragePage());
    await open(tester, '对话记录');
    await _shot(tester, 'storage-chats');
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('统计问卷'), lessThan(top('做一份汇报')));
    expect(top('做一份汇报'), lessThan(top('今天有什么课')));

    await open(tester, '统计问卷');
    expect(find.text('将删除「统计问卷」及其中的文件，共 9.0 MB。删除后无法恢复。'), findsOneWidget);
    await _shot(tester, 'storage-chat-delete');
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('统计问卷'), findsNothing);
    expect(await chats.sizes(), hasLength(2));

    await open(tester, '删除全部对话记录');
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('暂无对话记录'), findsOneWidget);
    expect(await chats.sizes(), isEmpty);
  });

  for (final (name, page) in [('storage', const StoragePage()), ('python', const PythonPage())]) {
    testWidgets('截图 $name dark', skip: _shots == null, (tester) async {
      await addChat('a', '统计问卷', 9 * 1024 * 1024);
      await show(tester, home: page, brightness: Brightness.dark);
      await _shot(tester, '$name-dark');
    });
  }

  testWidgets('Python：从 Remi 设置进，看占用，清库、删除、再下载', (tester) async {
    await show(tester, home: const AssistantSettingsPage());
    await tester.ensureVisible(find.text('Python'));
    await _shot(tester, 'remi-python');
    expect(find.text('173 MB'), findsOneWidget);
    await open(tester, 'Python');
    await _shot(tester, 'python');
    expect(find.text('matplotlib'), findsOneWidget);
    expect(find.text('six'), findsNothing);
    await open(tester, '显示全部 5 个');
    expect(find.text('six'), findsOneWidget);

    python.busy = true;
    await open(tester, '清除已安装的库');
    expect(find.text('将删除 5 个库，共 105 MB。Remi 再次用到时重新下载。'), findsOneWidget);
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(find.text('Remi 正在使用 Python，请稍后再试'), findsOneWidget);
    expect(find.text('pandas'), findsOneWidget);

    python.busy = false;
    await open(tester, '清除已安装的库');
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(find.text('pandas'), findsNothing);
    expect(find.text('清除已安装的库'), findsNothing);

    await open(tester, '删除 Python');
    expect(find.text('将删除 Python，共 68.0 MB。再次使用时需重新下载。'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await _shot(tester, 'python-missing');

    await tester.tap(find.textContaining('下载').last);
    await tester.pumpAndSettle();
    expect(find.text('正在下载'), findsOneWidget);
    await _shot(tester, 'python-downloading');
    python.finish();
    await tester.pumpAndSettle();
    expect(find.text('删除 Python'), findsOneWidget);
  });

  test('按目录量出各类的大小，不存在的目录算 0', () async {
    final support = Directory.systemTemp.createTempSync('rucgo-usage');
    addTearDown(() => support.deleteSync(recursive: true));
    File('${support.path}/avatar/2026100001')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(1500, 0));
    File('${support.path}/card-photo/2026100001.jpg')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(500, 0));
    File('${support.path}/cache/sources/cardAccount.json')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(300, 0));
    File('${support.path}/cache/account/account.json')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(999, 0));

    File('${support.path}/临时/mail/1-0/名单.xlsx')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(700, 0));
    final data = LocalDataUsage(support, () async => Directory('${support.path}/临时'));
    final usage = await data.measure();

    expect(usage[LocalDataKind.photos], 2000);
    expect(usage[LocalDataKind.attachments], 0);
    expect(usage[LocalDataKind.offline], 300);
    // 身份记录不算缓存。
    expect(usage.values.fold(0, (a, b) => a + b), 3000);
    expect(usage[LocalDataKind.mail], 700);
    await data.clearTemporary();
    expect((await data.measure()).values.fold(0, (a, b) => a + b), 2300);
  });

  test('字节数的写法', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(1500), '1.5 KB');
    expect(formatBytes(150 * 1024 * 1024), '150 MB');
  });
}
