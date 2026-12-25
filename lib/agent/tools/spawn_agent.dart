/// 启动一个 Agent 单独办事。能用哪几种由各自的插件登记（`AgentType.use`）。
library;

import 'dart:io' show File;

import '../agents.dart';
import '../results.dart';
import '../tasks/task.dart' show UserWords;
import '../tool.dart';
import 'message_agent.dart' show handedFiles;

const spawnAgentName = 'spawn_agent';

/// 启动、停止 Agent 的口子。
abstract interface class AgentSpawner {
  /// 开始办，不等办完。[words] 是用户的原话，[asked] 是其中叫它办这件事的那一句，不给就是最后一句。
  /// 启动不了抛 `ToolArgumentError`、`ToolUnavailable`。
  Future<AgentRecord> spawn({
    required String type,
    required String description,
    required String prompt,
    List<UserWords> words = const [],
    UserWords? asked,
    List<File> files = const [],
  });

  /// 停下编号为 [id] 的那个，返回告诉模型的一句话。没有这个编号抛 `ToolArgumentError`。
  Future<String> stop(String id);

  /// 编号为 [id] 的那个，没有为空。
  Future<AgentRecord?> find(String id);
}

class SpawnAgentTool extends AgentTool {
  const SpawnAgentTool(this.types);

  /// 能启动的几种，都有 [AgentType.use]。一段对话里不变。
  final List<AgentType> types;

  @override
  String get name => spawnAgentName;

  @override
  String get description => '''
启动一个 Agent，在后台单独办理一件事，办完后把结果发给你。

你自己办事时，用户要一直等着，查到的内容也都留在这段对话中。所以动手前先判断由谁来办：
- 你自己办：调用几次工具就能得到结果的；办的过程中要和用户来回商量的；凭已经知道的内容就能写出来的。
- 交给 Agent：要查很多次、读很多内容才能得出结果，或者事先看不出要查多少的。用户只需要最后的结果。
- 按要做的工作量判断，不按用户怎么说。一句简短的要求，可能要查几十个网页；一个很长的问题，可能查一次就能回答。
- 自己办到一半，发现比预想的多时，停下来交办，把已经查到的写进 prompt。

安排几件事：
- 用户交代的一件事，启动一个 Agent，由它从头办到尾，不按步骤拆开。互不相关的几件事，每件一个，同时办理。
- 一件事由几个相似的部分组成，每部分都要查很多时，如整理五个学院的资料，才按部分拆开。每个 prompt 写同样的标准，结果才能放在一起。
- 后一件要用到前一件结果的，等结果发来再启动，把结果写进 prompt。
- 同一件事要补充、修改或追问细节的，用 message_agent 发给原来的 Agent，它还记得查过的内容。换了一件事才启动新的。
- 现在就要办、以后还要继续的，如「整理这周的讲座，下周再更新」，启动一个 Agent，把以后的要求写进 prompt，它会自己定下次的时间。以后才开始办的，用 task_create。

可用的类型：
${[for (final t in types) '- ${t.id}：${t.use}'].join('\n')}

用法：
- 每次调用都启动一个新的 Agent。它看不到这段对话，也不记得以前办过的事，prompt 要写全。
- 启动后用一句话告诉用户，不用说明步骤和用时，App 会在下面显示进度。结果会作为消息发来，收到之前不要猜测结果，也不要自己再办一遍。
- 用户看不到它发给你的结果，由你告诉用户。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'description': {'type': 'string', 'description': '用几个字概括这件事，会作为标题显示给用户，如「统计问卷结果」「制作电费提醒」'},
          'prompt': {
            'type': 'string',
            'description': '要它办的事。先照原话写用户的要求和条件，不放宽，不改写。'
                '再写这段对话中与它有关的信息：已经查到什么、用户说过的偏好、文件在哪。'
                '不加用户没有说过的要求：不自己列要查的项目，不规定格式。用户没有说明的写「用户没有说明」。'
                '修改已有的应用时，写明它在 /apps 下的文件夹',
          },
          'type': {
            'type': 'string',
            'enum': [for (final t in types) t.id],
            'description': '使用哪一种 Agent',
          },
          'files': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '要交给它的文件，写路径，如 ["/files/问卷.xlsx"]。它在自己的 /files 中读取。'
                '用户发来的文件与这件事有关时都要填上，它看不到这段对话中的文件',
          },
        },
        'required': ['description', 'prompt', 'type'],
      };

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => SpawnTopic(args.string('description')?.trim() ?? '');

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final record = await spawnWith(context.spawner, args, words: context.words, fileAt: context.workspace?.fileAt);
    return ToolOutput(
      after: AfterStep.settled,
      data: spawnedResult(record),
      cards: [ChildCard(kind: record.type, id: record.subject, name: record.name, agent: record.id)],
    );
  }
}

/// 照 [args] 启动一个。[spawner] 为空是这里不能启动。
Future<AgentRecord> spawnWith(
  AgentSpawner? spawner,
  ToolArgs args, {
  required List<UserWords> words,
  UserWords? asked,
  File? Function(String path)? fileAt,
}) async {
  if (spawner == null) throw const ToolUnavailable('这里不能启动 Agent');
  String need(String key) => switch (args.string(key)?.trim()) {
        final String v when v.isNotEmpty => v,
        _ => throw ToolArgumentError('$key 必填'),
      };
  return spawner.spawn(
    type: need('type'),
    description: need('description'),
    prompt: need('prompt'),
    words: words,
    asked: asked,
    files: [for (final f in handedFiles(args, fileAt)) f.file],
  );
}

/// 启动以后告诉模型的。
Map<String, Object?> spawnedResult(AgentRecord record) =>
    {'status': 'started', 'agent_id': record.id, 'description': record.name};
