/// 对话页里的照片和文件：加号、待发的一排、只带文件也能发、气泡上的样子、看大图。
/// ATTACH_SHOTS=目录 SHOTS_FONT=字体 SHOTS_PHOTOS=放照片的目录 FLUTTER_ROOT=… 出截图。
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/attachments.dart';
import 'package:rucgo/agent/campus/images.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/assistant_prefill.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/conversations.dart' show conversationName;
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/shared.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/chat/attachments.dart';
import 'package:rucgo/ui/assistant/chat/made_file.dart';
import 'package:rucgo/ui/assistant/composer.dart' show AssistantComposer;
import 'package:rucgo/ui/photo_view.dart' show PhotoButton;
import 'package:rucgo/ui/repair/repair_photos.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../voice/fake_voice.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

const _llm = LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash');

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(provider: LlmProvider.deepseek, llm: _llm);
}

final _shots = Platform.environment['ATTACH_SHOTS'];

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  late Directory tmp;
  late ProviderContainer container;
  late ScriptedModel model;

  setUpAll(() async {
    if (_shots == null) return;
    Future<ByteData> read(String path) => File(path).readAsBytes().then(ByteData.sublistView);
    for (final family in ['Roboto', 'Manrope']) {
      await (FontLoader(family)..addFont(read(Platform.environment['SHOTS_FONT']!))).load();
    }
    await (FontLoader('MaterialIcons')..addFont(
          read('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
        ))
        .load();
  });
  setUp(() => tmp = Directory.systemTemp.createTempSync('attach'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  Future<void> show(WidgetTester tester, {Brightness brightness = Brightness.light, List<List<ChatDelta>>? replies, FakeData? data}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    model = ScriptedModel(
      replies ??
          [
            [const TextDelta('收到了，报告共 3 页。'), done],
          ],
    );
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => data ?? FakeData(level: () async => StudyLevel.undergraduate)),
        chatStoreProvider.overrideWithValue(FileChatStore(Directory('${tmp.path}/chats'))),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
        voiceRecorderProvider.overrideWithValue(FakeRecorder()),
        assistantClockProvider.overrideWithValue(() => DateTime(2026, 12, 1, 11, 30)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: const Key('shot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: rucTheme(brightness),
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: AssistantPage(
              nav: TodayNav(openCard: () {}, openTimetable: () {}),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// 选好这几个文件（选择器在系统里，从它交回来的那一步接着走）。
  Future<void> add(WidgetTester tester, List<String> names) async {
    final photos = Platform.environment['SHOTS_PHOTOS'];
    final files = tester.widget<AttachButton>(find.byType(AttachButton)).files;
    final context = tester.element(find.byType(AttachButton));
    final (l10n, messenger) = (L10n.of(context), ScaffoldMessenger.of(context));
    await tester.runAsync(
      () => files.add(
        [
          for (final (i, name) in names.indexed)
            (
              file: File('${tmp.path}/$i-${files.files.length}-$name')
                ..writeAsBytesSync(switch (name) {
                  _ when name.endsWith('.jpg') && photos != null => File('$photos/$name').readAsBytesSync(),
                  _ when name.endsWith('.jpg') => numberImage(i),
                  _ when name.endsWith('.doc') => [0xD0, 0xCF, 0x11, 0xE0, 0, 0],
                  _ => File('test/fixtures/documents/$name').readAsBytesSync(),
                }),
              name: name,
            ),
        ],
        l10n: l10n,
        messenger: messenger,
      ),
    );
    await settle(tester);
  }

  Finder send() => find.descendant(of: find.byType(AssistantComposer), matching: find.bySemanticsLabel('发送'));

  for (final brightness in Brightness.values) {
    testWidgets('选好照片和文件，不写字也能发；气泡里有，再开新的一句时不带（${brightness.name}）', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, brightness: brightness);
      expect(send(), findsNothing);
      await tester.tap(find.bySemanticsLabel('添加照片和文件'));
      await settle(tester);
      expect(find.text('相册'), findsOneWidget);
      await _shot(tester, '1-menu-${brightness.name}');
      await tester.tapAt(const Offset(195, 200));
      await settle(tester);

      await add(tester, ['poster.jpg', 'report.docx', 'exams.xlsx']);
      expect(find.text('照片和文件会发送至你设置的模型服务'), findsOneWidget);
      expect(find.text('2 个工作表'), findsOneWidget);
      await _shot(tester, '2-pending-${brightness.name}');
      await tester.tap(find.bySemanticsLabel('移除').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('exams.xlsx'), findsOneWidget, reason: '收起的途中还在，不是一下子不见');
      await settle(tester);
      expect(find.text('exams.xlsx'), findsNothing);

      await tester.tap(send());
      // 读文件要真的时间，机器慢时不止一轮。
      for (var i = 0; i < 40 && model.requests.isEmpty; i++) {
        await settle(tester);
      }
      await settle(tester);
      expect(find.byType(PendingFilesView), findsNothing);
      expect(find.byType(SentFilesView), findsOneWidget);
      expect(find.text('report.docx'), findsOneWidget);
      expect(model.requests.single.last.images, 1);
      await _shot(tester, '3-sent-${brightness.name}');

      await tester.tap(find.bySemanticsLabel('查看图片'));
      await settle(tester);
      await _shot(tester, '4-photo-${brightness.name}');
      await tester.tap(find.bySemanticsLabel('关闭'));
      await settle(tester);
      expect(find.byType(SentFilesView), findsOneWidget);

      // 看过一次提示，之后不再出现。
      await add(tester, ['mixed.pdf']);
      expect(find.text('照片和文件会发送至你设置的模型服务'), findsNothing);
      expect(find.text('4 页'), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('做好的文件：文件卡能保存、分享，图片直接显示，点开大图（${brightness.name}）', (tester) async {
      final semantics = tester.ensureSemantics();
      final work = Directory('${tmp.path}/chats/${conversationName(DateTime(2026, 12, 1, 11, 30))}.work')..createSync(recursive: true);
      File('test/fixtures/documents/report.docx').copySync('${work.path}/实习报告.docx');
      final chart = Platform.environment['SHOTS_CHART'];
      File('${work.path}/绩点.png').writeAsBytesSync(chart == null ? numberImage(1) : File(chart).readAsBytesSync());
      await show(tester, brightness: brightness, replies: [
        [
          const TextDelta('写好了，正文约 2400 字。\n<file path="/work/实习报告.docx"/>\n<file path="/work/没有.docx"/>\n'
              '四个学期的绩点一直在上升。\n<file path="绩点.png"/>'),
          done,
        ],
      ]);
      await add(tester, ['report.docx']);
      await tester.tap(send());
      await settle(tester);
      expect(find.byType(MadeFile), findsNWidgets(2));
      expect(find.text('实习报告.docx'), findsOneWidget);
      expect(find.bySemanticsLabel('保存到手机'), findsOneWidget);
      expect(find.bySemanticsLabel('分享'), findsOneWidget);
      await _shot(tester, '10-made-${brightness.name}');

      await tester.ensureVisible(find.bySemanticsLabel('查看图片'));
      await tester.tap(find.bySemanticsLabel('查看图片'));
      await settle(tester);
      expect(find.byType(PhotoButton), findsNWidgets(3));
      await _shot(tester, '11-made-photo-${brightness.name}');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }

  testWidgets('几张照片并排；模型看不了图时说明并能更换模型', (tester) async {
    await show(tester);
    await container.read(imageInputStoreProvider).set(_llm, ImageInput.unsupported);
    await add(tester, ['poster.jpg', 'notice.jpg', 'sky.jpg', 'port.jpg']);
    expect(find.text('当前模型不支持图片理解'), findsOneWidget);
    await _shot(tester, '5-blind');
    await tester.enterText(find.byType(TextField), '这几张都是什么活动，帮我把时间列出来');
    await settle(tester);
    await _shot(tester, '6-blind-text');
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    await _shot(tester, '7-photos');
    expect(tester.takeException(), isNull);
  });

  testWidgets('读不了的说明原因；最多 9 个', (tester) async {
    await show(tester);
    await add(tester, ['a.doc']);
    expect(find.text('无法读取 .doc 文件，请转换为 .docx 或 PDF'), findsOneWidget);
    expect(find.byType(PendingFilesView), findsNothing);
    await _shot(tester, '8-legacy');
    await add(tester, [for (var i = 0; i < 12; i++) 'mixed.pdf']);
    expect(find.text('每条消息最多添加 $maxSentFiles 个'), findsOneWidget);
    expect(tester.widget<AttachButton>(find.byType(AttachButton)).files.files, hasLength(maxSentFiles));
  });

  testWidgets('从别的应用分享过来：只认自己缓存里的那一份，按先后放进输入条，写到一半的话留着', (tester) async {
    for (final (i, name) in ['report.docx', 'mixed.pdf'].indexed) {
      File('${tmp.path}/shared/17/$i/$name')
        ..createSync(recursive: true)
        ..writeAsBytesSync(File('test/fixtures/documents/$name').readAsBytesSync());
    }
    final target = ReminderTarget.decode(const OpenAsk('17', '帮我看看').encode()) as OpenAsk;
    expect((target.files, target.text), ('17', '帮我看看'));
    final (files, outside) = (await tester.runAsync(
      () async => (await sharedFiles('17', cache: tmp), await sharedFiles('../shared/17', cache: tmp)),
    ))!;
    expect([for (final f in files) f.name], ['report.docx', 'mixed.pdf']);
    expect(outside, isEmpty);

    await show(tester);
    await tester.enterText(find.byType(TextField), '写到一半');
    container.read(assistantPrefillProvider.notifier).ask('', files: files);
    await settle(tester);
    expect(find.text('report.docx'), findsOneWidget);
    expect(find.text('4 页'), findsOneWidget);
    expect(find.text('写到一半'), findsOneWidget);
    expect(container.read(assistantPrefillProvider), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('让 Remi 拿发来的照片填报修单：卡片上有照片，能移除', (tester) async {
    const field = RepairField.new;
    final data = FakeData(level: () async => StudyLevel.undergraduate, matters: () async => const [])
      ..onRepairForm = ((kind) async => kind != RepairKind.network
          ? throw StateError('只有网络报修')
          : RepairForm(
              id: 281,
              name: '网络报修',
              description: '',
              department: '信息技术中心',
              fields: [
                field(control: 'Input', type: RepairFieldType.text, name: 'Input_1', label: '故障地点', required: true),
                field(control: 'TextArea', type: RepairFieldType.longText, name: 'TextArea_1', label: '故障描述', required: true),
                field(control: 'UploadFiles', type: RepairFieldType.files, name: 'Files_1', label: '上传附件', required: false, accept: ['.jpg']),
              ],
            ))
      ..onRepairIdentity = (() async => const RepairIdentity(idCode: '1', fullName: '张三', contacts: {}));
    await show(tester, data: data, replies: [
      [calls([('c1', 'hall_search', {'query': '网络报修'})])],
      [
        calls([
          ('c2', 'hall_fill', {
            'matter': 'm_1',
            'fields': {'故障地点': '知行1号楼 532', '故障描述': '墙上网口松脱，插上网线没反应', '上传附件': ['/files/port.jpg']},
          }),
        ]),
      ],
      [const TextDelta('报修单已填好，照片附在「上传附件」，提交前请核对。'), done],
    ]);
    await add(tester, ['port.jpg']);
    await tester.enterText(find.byType(TextField), '寝室墙上的网口松了，帮我报修');
    await settle(tester);
    await tester.tap(send());
    for (var i = 0; i < 4; i++) {
      await settle(tester);
    }
    expect(find.byType(RepairPhotoGrid), findsOneWidget);
    expect(find.bySemanticsLabel('删除照片'), findsOneWidget);
    await _shot(tester, '9-repair');
    await tester.ensureVisible(find.bySemanticsLabel('删除照片'));
    await tester.tap(find.bySemanticsLabel('删除照片'));
    await settle(tester);
    expect(find.bySemanticsLabel('删除照片'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
