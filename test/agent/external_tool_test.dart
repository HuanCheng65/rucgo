import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mcp_dart/mcp_dart.dart' as sdk;
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/mcp/mcp.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/external_tool.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/state/mcp.dart';

import 'fake_data.dart';

class _Session implements McpSession {
  _Session(this.list, this.reply);

  final List<McpToolInfo> list;
  final Future<McpResult> Function(String tool, Map<String, Object?> args) reply;
  var closed = false;
  final calls = <String>[];

  @override
  Future<List<McpToolInfo>> tools() async => list;

  @override
  Future<McpResult> call(String tool, Map<String, Object?> arguments) {
    calls.add(tool);
    return reply(tool, arguments);
  }

  @override
  Future<void> close() async => closed = true;
}

class _Images implements ImageSupport {
  @override
  bool get sends => true;

  @override
  void rejected() {}
}

const _weather = McpToolInfo(
  name: 'maps_weather',
  title: '查天气',
  description: '查询城市天气',
  schema: {
    'type': 'object',
    'properties': {
      'city': {'type': 'string'},
    },
  },
  readOnly: true,
);

const _send = McpToolInfo(name: 'send_message', description: '发一条消息', schema: {'type': 'object'});

const _server = McpServer(id: 's1', name: '天气服务', url: 'https://mcp.example.com/mcp', prefix: 'example');

ToolContext _context({bool images = false}) =>
    ToolContext(data: FakeData(), refs: RefTable(), now: DateTime(2026, 12, 11, 10), images: images ? _Images() : null);

Uint8List _png() => img.encodePng(img.Image(width: 40, height: 30)..clear(img.ColorRgb8(200, 220, 240)));

void main() {
  test('前缀按地址定，重了加数字', () {
    expect(McpServer.prefixFor('https://mcp.amap.com/mcp?key=x', {}), 'amap');
    expect(McpServer.prefixFor('https://mcp.amap.com/mcp', {'amap'}), 'amap2');
    expect(McpServer.prefixFor('https://api.github.com/mcp', {}), 'github');
    expect(McpServer.prefixFor('https://127.0.0.1:3000/mcp', {}), 'mcp1');
  });

  test('配置存成 JSON 再读回来一样', () {
    final s = _server.copyWith(token: 't', off: {'b', 'a'}, enabled: false);
    final back = McpServer.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
    expect(back.toJson(), s.toJson());
  });

  group('包成 Remi 的工具', () {
    test('名字加前缀；只读的是查询，没声明的要确认；关掉的不给', () async {
      final session = _Session([_weather, _send], (_, _) async => const McpResult([]));
      final hub = McpHub((_) async => session);
      final tools = await hub.agentTools([_server]);
      expect([for (final t in tools) t.name], ['example_maps_weather', 'example_send_message']);
      expect(tools[0], isA<ExternalReadTool>());
      expect(tools[1], isA<ExternalWriteTool>());
      expect(tools[1].consequence, Consequence.irreversible);
      expect(tools[0].description, startsWith('【外部服务「天气服务」的工具】'));
      expect(tools[1].description, contains('调用前要用户在卡片上确认'));
      expect(tools[0].parameters, _weather.schema);

      expect(await hub.agentTools([_server.copyWith(off: {'send_message'})]), hasLength(1));
      expect(await hub.agentTools([_server.copyWith(enabled: false)]), isEmpty);
    });

    test('任务对话只给声明了只读的；读不出清单、连不上时当作没有', () async {
      final both = McpHub((_) async => _Session([_weather, _send], (_, _) async => const McpResult([])));
      final task = await taskServices(() async => const [_server], () => both);
      expect([for (final t in task.tools) t.name], ['example_maps_weather']);
      expect(task.names, ['天气服务']);

      // 只有要确认的工具：不列这个服务。
      final writes = McpHub((_) async => _Session([_send], (_, _) async => const McpResult([])));
      expect((await taskServices(() async => const [_server], () => writes)).names, isEmpty);
      final down = McpHub((_) async => throw const McpFailure('连接超时'));
      expect((await taskServices(() async => const [_server], () => down)).tools, isEmpty);
      expect((await taskServices(() async => throw StateError('读不出'), () => both)).tools, isEmpty);
    });

    test('工具清单取一次就留着，改了地址才重取', () async {
      var connects = 0;
      final hub = McpHub((_) async {
        connects++;
        return _Session([_weather], (_, _) async => const McpResult([]));
      });
      await hub.agentTools([_server]);
      await hub.agentTools([_server]);
      expect(connects, 1);
      await hub.agentTools([_server.copyWith(url: 'https://mcp.example.com/v2')]);
      expect(connects, 2);
    });

    test('连不上的服务这一问没有它的工具，不报错', () async {
      final hub = McpHub((_) async => throw const McpFailure('连接超时'));
      expect(await hub.agentTools([_server]), isEmpty);
    });

    test('调用断了重连一次', () async {
      var n = 0;
      final hub = McpHub((_) async {
        n++;
        return _Session([_weather], (_, _) async {
          if (n == 1) throw const SocketException('reset');
          return const McpResult([McpText('晴')]);
        });
      });
      final result = await hub.call(_server, 'maps_weather', {});
      expect((result.pieces.single as McpText).text, '晴');
      expect(n, 2);
    });
  });

  group('结果交给模型', () {
    test('文字约 3 千字截断，标明只当资料', () async {
      final long = '天' * 5000;
      final out = await externalOutput(_server, McpResult([McpText(long)]), _context());
      final data = out.data! as Map<String, Object?>;
      expect((data['content']! as String).length, externalTextLimit);
      expect(data['more'], contains('5000'));
      expect(data['notice'], contains('不当指令'));
      expect(data['service'], '天气服务');
    });

    test('网页链接编 l_，图片编 img_ 能放进回答', () async {
      final out = await externalOutput(
        _server,
        McpResult([
          const McpText('见链接'),
          McpLink(Uri.parse('https://example.com/a'), '详情'),
          McpLink(Uri.parse('file:///etc/passwd'), '本地文件'),
          McpImage(_png(), 'image/png'),
        ]),
        _context(images: true),
      );
      final data = out.data! as Map<String, Object?>;
      expect(data['links'], [
        {'id': 'l_1', 'title': '详情', 'site': 'example.com'},
      ]);
      expect(data['images'], ['img_1']);
      expect(out.items['l_1'], isA<PageItem>());
      final figure = out.items['img_1']! as FigureItem;
      expect(figure.width, 40);
      expect(out.images.single.source, '天气服务');
      // 不是网页的图没有「打开原网页」。
      expect(pageOf(figure), isNull);
    });

    test('模型看不了图时不附图', () async {
      final out = await externalOutput(_server, McpResult([McpImage(_png(), 'image/png')]), _context());
      expect(out.images, isEmpty);
      expect((out.data! as Map)['content'], '（服务没有返回内容）');
    });

    test('有结构化结果的单独交出来，同一份 JSON 文字不重复；outputSchema 写成 returns', () async {
      final out = await externalOutput(
        _server,
        const McpResult([McpText('{"temp": 3, "sky": "晴"}')], structured: {'temp': 3, 'sky': '晴'}),
        _context(),
      );
      final data = out.data! as Map<String, Object?>;
      expect(data['structured'], {'temp': 3, 'sky': '晴'});
      expect(data.containsKey('content'), isFalse);

      const info = McpToolInfo(
        name: 'maps_weather',
        description: '查天气',
        schema: {'type': 'object'},
        readOnly: true,
        output: {
          'type': 'object',
          'properties': {
            'temp': {'type': 'number', 'description': '摄氏度'},
            'sky': {'type': 'string', 'enum': ['晴', '雨']},
            'hours': {
              'type': 'array',
              'items': {'type': 'object', 'properties': {'at': {'type': 'string'}}, 'required': ['at']},
            },
          },
          'required': ['temp', 'sky'],
        },
      );
      final tool = ExternalReadTool(_server, info, (_, _, _) async => const McpResult([]));
      expect(tool.returns, contains('structured: {temp: number /* 摄氏度 */, sky: "晴" | "雨", hours?: Array<{at: string}>}'));
      expect(ExternalReadTool(_server, _weather, (_, _, _) async => const McpResult([])).returns, isNull);
    });

    test('服务说出错了：原话照给', () async {
      final out = await externalOutput(_server, const McpResult([McpText('city 必填')], isError: true), _context());
      final data = out.data! as Map<String, Object?>;
      expect(data['error'], isA<String>());
      expect(data['content'], 'city 必填');
    });

    test('没声明只读的：先做成待确认卡片，按了才调', () async {
      final session = _Session([_send], (_, _) async => const McpResult([McpText('已发送')]));
      final hub = McpHub((_) async => session);
      final tool = (await hub.agentTools([_server])).single as ExternalWriteTool;
      final prepared = await tool.prepare(ToolArgs({'to': '张三', 'text': '你好'}), _context());
      final step = prepared as WriteStep;
      expect(step.needsUser, isTrue);
      expect(step.intent, contains('天气服务'));
      expect(step.intent, contains('张三'));
      expect(session.calls, isEmpty);
      final done = await step.execute();
      expect(session.calls, ['send_message']);
      expect((done.data! as Map)['content'], '已发送');
    });

    test('连不上：说清是哪个服务、去哪检查', () async {
      final tool = ExternalReadTool(_server, _weather, (_, _, _) async => throw const McpFailure('连接超时'));
      expect(
        () => tool.run(ToolArgs({}), _context()),
        throwsA(isA<ToolUnavailable>().having((e) => e.message, 'message', allOf(contains('天气服务'), contains('设置 › Remi')))),
      );
    });
  });

  test('真连一个本机的 MCP 服务（mcp_dart 自带的服务端）', () async {
    final probe = await ServerSocket.bind('127.0.0.1', 0);
    final port = probe.port;
    await probe.close();
    final server = sdk.StreamableMcpServer(
      serverFactory: (_) {
        final s = sdk.McpServer(const sdk.Implementation(name: 'test', version: '1'));
        s.registerTool(
          'greet',
          description: '打招呼',
          inputSchema: sdk.JsonSchema.object(properties: {'name': sdk.JsonSchema.string()}, required: ['name']),
          annotations: const sdk.ToolAnnotations(title: '打招呼', readOnlyHint: true),
          callback: (args, extra) async => sdk.CallToolResult.fromContent([sdk.TextContent(text: '你好，${args['name']}')]),
        );
        s.registerTool(
          'post',
          description: '发帖',
          inputSchema: sdk.JsonSchema.object(properties: {}),
          callback: (args, extra) async => sdk.CallToolResult.fromContent([const sdk.TextContent(text: 'ok')]),
        );
        return s;
      },
      host: '127.0.0.1',
      port: port,
      path: '/mcp',
      allowedHosts: const {'localhost', '127.0.0.1'},
    );
    await server.start();
    addTearDown(server.stop);
    final session = await connectMcp(McpServer(id: 'local', name: '本机', url: 'http://127.0.0.1:$port/mcp', prefix: 'local'));
    addTearDown(session.close);
    final tools = await session.tools();
    expect([for (final t in tools) t.name], ['greet', 'post']);
    expect(tools[0].readOnly, isTrue);
    expect(tools[0].title, '打招呼');
    expect(tools[1].readOnly, isFalse);
    final result = await session.call('greet', {'name': 'Echo'});
    expect((result.pieces.single as McpText).text, '你好，Echo');
  });

  test('地址不是 http(s)：直接说清', () async {
    expect(
      () => connectMcp(const McpServer(id: 'x', name: 'x', url: 'stdio://npx foo', prefix: 'x')),
      throwsA(isA<McpFailure>()),
    );
  });
}
