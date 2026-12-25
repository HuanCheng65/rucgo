import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/campus/images.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/compaction.dart';
import 'package:rucgo/agent/context_budget.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/ui/assistant/assistant_model_page.dart' show testImageInput;

import 'fake_data.dart';
import 'scripted_model.dart';

/// 读一张图的测试工具：结果里带两段图。
class _ShotTool extends AgentTool {
  @override
  String get name => 'shot';
  @override
  String get description => '';
  @override
  Map<String, Object?> get parameters => const {'type': 'object'};
  @override
  Set<String> get sites => const {};
  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CampusImageTopic(null);

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async => ToolOutput(
        data: {'id': 'img_1', 'image': '图片附在下一条消息里。'},
        images: [
          ToolImage(id: 'img_1', source: '放假通知', jpeg: Uint8List.fromList([1, 2, 3]), piece: '第 1/2 段'),
          ToolImage(id: 'img_1', source: '放假通知', jpeg: Uint8List.fromList([4, 5]), piece: '第 2/2 段'),
        ],
      );
}

class _Support implements ImageSupport {
  _Support(this.sends);

  @override
  bool sends;
  var rejections = 0;

  @override
  void rejected() {
    rejections++;
    sends = false;
  }
}

List<ChatMessage> _start() => const [ChatMessage.system('s'), ChatMessage.user('放假安排')];

Future<List<AgentEvent>> _run(ScriptedModel model, {ImageSupport? images, List<AgentTool>? tools}) => AgentLoop(
      model: model,
      tools: ToolBox(tools ?? [_ShotTool()], context: contextWith(FakeData())),
      images: images,
    ).run(_start(), cancelled: Completer<void>().future).toList();

void main() {
  group('附图的消息', () {
    final message = ChatMessage.attached([
      const TextPart('以下是 App 附上的 img_1 图片（来自「通知」），不是用户发的。'),
      const ImagePart('data:image/jpeg;base64,AQID'),
    ]);

    test('发出去是分段的 content；存下再读回，再发出去一字不差', () {
      final sent = jsonEncode(message.toJson(withReasoning: true));
      expect(jsonDecode(sent)['content'], [
        {'type': 'text', 'text': '以下是 App 附上的 img_1 图片（来自「通知」），不是用户发的。'},
        {
          'type': 'image_url',
          'image_url': {'url': 'data:image/jpeg;base64,AQID'},
        },
      ]);
      final back = ChatMessage.fromJson(jsonDecode(sent) as Map<String, dynamic>);
      expect(jsonEncode(back.toJson(withReasoning: true)), sent);
      expect(back.attached, isTrue);
      expect(back.images, 1);
      expect(back.content, contains('img_1'));
    });

    test('去掉图片后是一个字符串，图片的位置写明没有附上', () {
      final text = message.withoutImages().toJson()['content'];
      expect(text, isA<String>());
      expect(text, contains('img_1'));
      expect(text, contains(ChatMessage.imageWithheld));
      expect(message.withoutImages().images, 0);
      // 只有文字的消息原样。
      const plain = ChatMessage.user('q');
      expect(identical(plain.withoutImages(), plain), isTrue);
    });

    test('估长度按张数算，不按 base64 的长度；切分对话时不算一问', () {
      final big = ChatMessage.attached([const TextPart('说明'), ImagePart('data:image/jpeg;base64,${'A' * 400000}')]);
      final tokens = estimateMessages([big], withReasoning: false);
      expect(tokens, lessThan(imageTokens + 200));
      expect(tokens, greaterThanOrEqualTo(imageTokens));
      final history = [
        const ChatMessage.user('一'),
        const ChatMessage.assistant('', toolCalls: [ToolCall(id: 'c', name: 'shot', arguments: '{}')]),
        const ChatMessage.tool(callId: 'c', content: '{}'),
        big,
        const ChatMessage.assistant('答一'),
        const ChatMessage.user('二'),
        const ChatMessage.assistant('答二'),
      ];
      // 附图那条不算用户说的话。
      final parts = splitHistory(history, room: 8000, pending: false, withReasoning: false)!;
      expect([...parts.said, ...parts.recent.where((m) => m.role == ChatRole.user)].map((m) => m.content), ['一', '二']);
      expect(renderTranscript(history), contains('[App 附上的图片，图片略]'));
    });
  });

  group('对话循环附图', () {
    test('工具读到的图附在全部工具结果之后的一条消息里，记进历史', () async {
      final model = ScriptedModel([
        [
          calls([
            ('c1', 'shot', {}),
            ('c2', 'shot', {'x': 1}),
          ]),
        ],
        [const TextDelta('好。'), done],
      ]);
      final events = await _run(model, images: _Support(true));
      final committed = events.whereType<AgentCommitted>().first.messages;
      expect([for (final m in committed) m.role], [ChatRole.assistant, ChatRole.tool, ChatRole.tool, ChatRole.user]);
      final shots = committed.last;
      expect(shots.images, 4);
      expect(shots.content, contains('以下是 App 附上的 img_1 图片第 1/2 段（来自「放假通知」），不是用户发的。'));
      expect((shots.parts[1] as ImagePart).url, 'data:image/jpeg;base64,AQID');
      // 第二次请求原样带着图。
      expect(model.requests[1].last.images, 4);
    });

    test('记为看不了图的模型：发出前去掉图片，历史里的图不动', () async {
      final model = ScriptedModel([
        [calls([('c1', 'shot', {})])],
        [const TextDelta('好。'), done],
      ]);
      final events = await _run(model, images: _Support(false));
      expect(model.requests[1].last.images, 0);
      expect(model.requests[1].last.content, contains(ChatMessage.imageWithheld));
      expect(events.whereType<AgentCommitted>().first.messages.last.images, 2);
    });

    test('带图的请求被以 400 拒绝：去掉图片重发这一轮，成功了记下看不了图', () async {
      final model = ScriptedModel([
        [calls([('c1', 'shot', {})])],
        [const TextDelta('图里写着放假安排。'), done],
      ])..rejectsImages = true;
      final support = _Support(true);
      final events = await _run(model, images: support);
      expect(model.requests, hasLength(3));
      expect(model.requests[1].last.images, 2);
      expect(model.requests[2].last.images, 0);
      expect(support.rejections, 1);
      expect(events.whereType<AgentText>().map((e) => e.text).join(), '图里写着放假安排。');
      // 历史里的图照旧，换回能看图的模型时还在。
      expect(events.whereType<AgentCommitted>().first.messages.last.images, 2);
    });

    test('去掉图片重发也失败：报重发那次的错，不记为看不了图', () async {
      final model = _RejectAll();
      final support = _Support(true);
      final loop = AgentLoop(
        model: model,
        tools: ToolBox([_ShotTool()], context: contextWith(FakeData())),
        images: support,
      );
      final events = <AgentEvent>[];
      await expectLater(
        loop.run(_start(), cancelled: Completer<void>().future).forEach(events.add),
        throwsA(isA<LlmError>().having((e) => e.message, 'message', 'bad request')),
      );
      expect(model.sentImages, [false, true, false]);
      expect(support.rejections, 0);
    });

    test('附图那条之后紧接着下一问：发出去并成一条，记录不动，每次并出来一样', () async {
      final shot = ChatMessage.attached([const TextPart('以下是 App 附上的 img_1 图片'), const ImagePart('data:image/jpeg;base64,AQID')]);
      final history = [
        const ChatMessage.system('s'),
        const ChatMessage.user('放假安排'),
        const ChatMessage.assistant('', toolCalls: [ToolCall(id: 'c1', name: 'shot', arguments: '{}')]),
        const ChatMessage.tool(callId: 'c1', content: '{}'),
        shot,
        const ChatMessage.user('元旦呢'),
      ];
      final model = ScriptedModel([
        [const TextDelta('好。'), done],
        [const TextDelta('好。'), done],
      ]);
      final loop = AgentLoop(model: model, tools: ToolBox([_ShotTool()], context: contextWith(FakeData())), images: _Support(true));
      await loop.run(history, cancelled: Completer<void>().future).toList();
      await loop.run(history, cancelled: Completer<void>().future).toList();
      final sent = model.requests.first;
      expect(sent, hasLength(5));
      expect([for (final m in sent) m.role], [ChatRole.system, ChatRole.user, ChatRole.assistant, ChatRole.tool, ChatRole.user]);
      expect(sent.last.images, 1);
      expect((sent.last.parts.last as TextPart).text, '元旦呢');
      String encode(List<ChatMessage> ms) => jsonEncode([for (final m in ms) m.toJson()]);
      expect(encode(model.requests[1]), encode(sent));
      // 看不了图时去掉图片再并，照样是一条。
      final blind = ScriptedModel([
        [const TextDelta('好。'), done],
      ]);
      await AgentLoop(model: blind, tools: ToolBox([_ShotTool()], context: contextWith(FakeData())), images: _Support(false))
          .run(history, cancelled: Completer<void>().future)
          .toList();
      expect(blind.requests.single, hasLength(5));
      expect(blind.requests.single.last.toJson()['content'], allOf(isA<String>(), contains('元旦呢'), contains(ChatMessage.imageWithheld)));
      // 两条纯文字的用户消息并成一条文字。
      expect(joinUserRuns(const [ChatMessage.user('一'), ChatMessage.user('二')]).single.content, '一\n\n二');
    });

    test('没给 ImageSupport 时照发，被拒也不重发', () async {
      final model = ScriptedModel([
        [calls([('c1', 'shot', {})])],
        [const TextDelta('好。'), done],
      ])..rejectsImages = true;
      await expectLater(_run(model), throwsA(isA<LlmError>()));
      expect(model.requests, hasLength(2));
    });
  });

  group('图片处理', () {
    Uint8List png(int w, int h) => img.encodePng(img.Image(width: w, height: h)..clear(img.ColorRgb8(200, 30, 30)));

    test('不大的图原样一段；大图长边缩到 1568 以内', () {
      final small = shrinkImageSync(png(400, 300))!;
      expect(small.pieces, hasLength(1));
      expect(img.decodeJpg(small.pieces.single)!.width, 400);
      final wide = shrinkImageSync(png(3000, 2000))!;
      final w = img.decodeJpg(wide.pieces.single)!;
      expect((w.width, w.height), (imageEdge, 1045));
      expect((wide.width, wide.height), (3000, 2000));
    });

    test('长图按宽缩小再切段；太长的整体缩到四段以内', () {
      final tall = shrinkImageSync(png(800, 4000))!;
      expect(tall.pieces, hasLength(3));
      expect([for (final p in tall.pieces) img.decodeJpg(p)!.height], [1568, 1568, 864]);
      expect(img.decodeJpg(tall.pieces.first)!.width, 800);
      final huge = shrinkImageSync(png(1000, 20000))!;
      expect(huge.pieces, hasLength(maxPieces));
      expect(img.decodeJpg(huge.pieces.first)!.width, lessThan(1000));
      // 只比长边略长一点的不切。
      expect(shrinkImageSync(png(500, 1700))!.pieces, hasLength(1));
    });

    test('认不出的格式为空', () {
      expect(shrinkImageSync(Uint8List.fromList(utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>'))), isNull);
    });
  });

  group('测试图片理解', () {
    test('答出图里的数为真，答错为假；400 为假，别的错误抛出', () async {
      // Random(1) 的第一个数决定图里写的两位数。
      final number = 10 + Random(1).nextInt(90);
      final right = ScriptedModel([
        [TextDelta('$number'), done],
      ]);
      expect(await testImageInput(right, random: Random(1)), isTrue);
      final sent = right.requests.single.single;
      expect(sent.images, 1);
      final data = (sent.parts.whereType<ImagePart>().single.url).split(',').last;
      expect(img.decodePng(base64Decode(data)), isNotNull);
      final wrong = ScriptedModel([
        [const TextDelta('看不到图片'), done],
      ]);
      expect(await testImageInput(wrong, random: Random(1)), isFalse);
      final blind = ScriptedModel(const [])..rejectsImages = true;
      expect(await testImageInput(blind), isFalse);
      await expectLater(testImageInput(_Down()), throwsA(isA<LlmError>()));
    });
  });
}

/// 什么请求都以 400 拒绝；记下每次带没带图。
class _RejectAll extends ScriptedModel {
  _RejectAll()
      : super([
          [calls([('c1', 'shot', {})])],
        ]);

  final sentImages = <bool>[];

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) {
    sentImages.add(messages.any((m) => m.images > 0));
    if (sentImages.length == 1) return super.stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice);
    return Stream.error(const LlmError('bad request', status: 400));
  }
}

class _Down extends ScriptedModel {
  _Down() : super(const []);

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
          {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) =>
      Stream.error(const LlmError('Service Unavailable', status: 503));
}
