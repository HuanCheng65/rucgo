/// 用户随消息发来的图片和文件：认哪一种、放进 /files、写给模型的那一段、重开后还在。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/attachments.dart';
import 'package:rucgo/agent/campus/images.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';
import '../support/reminders.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );
}

final _zh = lookupL10n(const Locale('zh'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('sent'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// 选文件时缓存里的那份副本。
  Future<PickedFile> pick(String name, {List<int>? bytes}) {
    final folder = Directory('${tmp.path}/cache/${name.hashCode}')..createSync(recursive: true);
    final file = File('${folder.path}/$name')
      ..writeAsBytesSync(bytes ?? File('test/fixtures/documents/$name').readAsBytesSync());
    return inspectFile(file, name: name);
  }

  test('认出是哪一种、有几页；读不了的说明原因', () async {
    (SentKind, int?) seen(PickedFile p) => (p.info.kind, p.info.count);
    expect(seen(await pick('mixed.pdf')), (SentKind.pdf, 4));
    expect(seen(await pick('lecture.pptx')), (SentKind.slides, 3));
    expect(seen(await pick('exams.xlsx')), (SentKind.sheet, 2));
    expect(seen(await pick('report.docx')), (SentKind.word, null));
    expect(seen(await pick('a.md', bytes: utf8.encode('# 标题'))), (SentKind.text, null));
    final image = (await pick('a.png', bytes: numberImage(7))).info;
    expect((image.kind, image.width, image.height), (SentKind.image, 240, 120));

    Future<void> unreadable(String name, List<int> bytes, UnreadableFile reason) => expectLater(
        pick(name, bytes: bytes), throwsA(isA<UnreadableFileException>().having((e) => e.reason, 'reason', reason)));
    await unreadable('旧.doc', [0xD0, 0xCF, 0x11, 0xE0, 0, 0], UnreadableFile.legacyOffice);
    await unreadable('有密码.xlsx', [0xD0, 0xCF, 0x11, 0xE0, 0, 0], UnreadableFile.broken);
    await unreadable('a.zip', [0x50, 0x4B, 3, 4, 0], UnreadableFile.unsupported);
    await unreadable('坏.pdf', utf8.encode('%PDF-1.7 坏了'), UnreadableFile.broken);
  });

  test('压缩包打得开、内容读不出来的 Office 文件照样收下，写明用 python 打开', () async {
    final zip = ZipDecoder().decodeBytes(File('test/fixtures/documents/exams.xlsx').readAsBytesSync());
    zip.addFile(ArchiveFile.string('xl/worksheets/sheet1.xml', '<worksheet><row>'));
    final picked = await pick('问卷.xlsx', bytes: ZipEncoder().encode(zip));
    expect((picked.info.kind, picked.info.count), (SentKind.sheet, null));
    final seen = await describeFiles(storeFiles([picked], '${tmp.path}/files'), images: true);
    expect(seen.block, matches(RegExp(r'<file path="/files/问卷.xlsx" size="\d+ KB">\n没能提取出文字，用 python 打开这个文件。\n</file>')));
  });

  test('重名加编号，名字里的特殊字符去掉，图片用文件头认', () async {
    final folder = '${tmp.path}/files';
    final sent = storeFiles([
      await pick('a.md', bytes: utf8.encode('一')),
      await pick('b.md', bytes: utf8.encode('二')).then((p) => (source: p.source, info: p.info.named('a.md'))),
      await pick('c.md', bytes: utf8.encode('三')).then((p) => (source: p.source, info: p.info.named('../"x".md'))),
    ], folder);
    expect([for (final f in sent.files) f.name], ['a.md', 'a-2.md', '__x_.md']);
    expect([for (final f in sent.files) sent.file(f).readAsStringSync()], ['一', '二', '三']);
  });

  test('短文件附全文，长的只附开头；扫描页、图片附图，看不了图时写明', () async {
    final sent = storeFiles([
      await pick('mixed.pdf'),
      await pick('report.docx'),
      await pick('exams.xlsx'),
      await pick('长.txt', bytes: utf8.encode('字' * 30000)),
      await pick('海报.png', bytes: numberImage(7)),
    ], '${tmp.path}/files');
    final seen = await describeFiles(sent, images: true);
    expect(seen.block, startsWith('<attachments>\n<file path="/files/mixed.pdf" size='));
    expect(seen.block, allOf(contains('pages="4">\n[第 1 页]'), contains('| 张三 | 2024 |'), contains('sheets="2">\n[工作表 考试')));
    expect(seen.block, contains('（全文 30000 字，以下是开头）\n${'字' * 2000}\n</file>'));
    expect(seen.block, contains('<image path="/files/海报.png" size="'));
    expect([for (final i in seen.images) (i.id, i.piece)],
        [('/files/mixed.pdf', '第 2 页'), ('/files/mixed.pdf', '第 3 页'), ('/files/海报.png', null)]);

    final blind = await describeFiles(sent, images: false);
    expect(blind.images, isEmpty);
    expect(blind.block, contains('以下图片没有附上内容：/files/海报.png。'));
  });

  group('对话', () {
    late FileChatStore store;
    late ScriptedModel model;
    late ProviderContainer container;

    setUp(() {
      store = FileChatStore(Directory('${tmp.path}/chats'));
      model = ScriptedModel([
        for (var i = 0; i < 4; i++) [TextDelta('第 $i 次'), done],
      ]);
      container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          assistantConfigProvider.overrideWith(_Ready.new),
          chatModelFactoryProvider.overrideWithValue((_) => model),
          siteDirectoryProvider.overrideWith((ref) async => testDirectory),
          assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
          chatStoreProvider.overrideWithValue(store),
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          authLogProvider.overrideWithValue(MemoryAuthLog()),
          hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
          taskStoreProvider.overrideWithValue(MemoryTaskStore()),
          authSettingsProvider.overrideWith(FixedAuthSettings.new),
          checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
          assistantClockProvider.overrideWithValue(() => DateTime(2026, 12, 2, 12)),
        ],
      );
      addTearDown(container.dispose);
    });

    Future<void> say(String text, [List<PickedFile> files = const []]) async {
      container
          .read(assistantChatProvider.notifier)
          .send(text, files: files, features: const {}, mainCampus: '中关村', l10n: _zh);
      await Future<void>.delayed(Duration.zero);
      while (container.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    test('只发文件也能问；图跟在那条消息后面，下一问原样再发；重开后气泡里还有，删对话时一起删', () async {
      await say('', [await pick('海报.png', bytes: numberImage(7)), await pick('report.docx')]);
      final first = model.requests.single.last;
      expect(first.images, 1);
      expect(first.content, allOf(contains('<attachments>'), isNot(contains('<user_message>'))));

      final notifier = container.read(assistantChatProvider.notifier);
      final id = notifier.conversation!;
      final before = container.read(assistantChatProvider).history;
      await say('里面写了什么');
      // 前缀一字不差。
      final again = model.requests.last;
      expect(jsonEncode(again[1].toJson()), jsonEncode(first.toJson()));

      final summary = (await store.all()).single;
      expect(summary.title, '海报');
      final folder = Directory(store.filesDir(id));
      expect(folder.listSync(), hasLength(2));

      notifier.reset();
      await notifier.openChat(id, l10n: _zh, mainCampus: '中关村');
      final state = container.read(assistantChatProvider);
      final sent = (state.turns.first as UserTurn).sent!;
      expect([for (final f in sent.files) f.name], ['海报.png', 'report.docx']);
      expect(sent.file(sent.files.first).existsSync(), isTrue);
      expect(jsonEncode([for (final m in state.history.take(before.length)) m.toJson()]),
          jsonEncode([for (final m in before) m.toJson()]));

      await store.delete(id);
      expect(folder.existsSync(), isFalse);
    });
  });
}
