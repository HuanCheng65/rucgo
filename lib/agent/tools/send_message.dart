/// 互发消息的工具：主对话与各种 Agent 用同一份，谁在什么时候发写在各自的系统提示里。
library;

import 'dart:io' show File;

import '../agents.dart' show AgentOutbox, HandedFile;
import '../results.dart';
import '../tasks/task.dart' show UserWords;
import '../tool.dart';

const sendMessageName = 'send_message';
const noReplyName = 'no_reply';

class SendMessageTool extends AgentTool {
  const SendMessageTool();

  @override
  String get name => sendMessageName;

  @override
  String get description => '''
给另一个 Agent 发消息。
- 对方正在运行时，会在下一步之前看到；已经结束的，会带着完整的上下文继续。
- 对方看不到你这边的对话。不要写「刚才那个」，写明是哪一件，如「周四 14:00 的研讨室改到 16:00」。
- 对方的回复也会作为消息发来，不用等待。''';

  @override
  Map<String, Object?> get parameters => const {
        'type': 'object',
        'properties': {
          'message': {'type': 'string', 'description': '要说的内容，纯文字'},
          'to': {'type': 'string', 'description': '发给谁：Agent 的编号；主对话写 main'},
          'files': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '随消息交给对方的文件，写路径，如 ["/work/分析报告.docx"]。发给主对话的文件会直接显示给用户，只放做好的，不放中间结果',
          },
        },
        'required': ['message', 'to'],
      };

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) =>
      args.string('to')?.trim() == 'main' ? const TellMainTopic() : const PassOnTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async => ToolOutput(
        data: {
          'note': await sendWith(
            context.outbox,
            args,
            words: context.words.lastOrNull,
            fileAt: context.workspace?.fileAt,
          ),
        },
      );
}

/// `files` 里写的几个文件。没有的抛 `ToolArgumentError`。
List<HandedFile> handedFiles(ToolArgs args, File? Function(String path)? fileAt) => [
      for (final path in args.strings('files') ?? const <String>[])
        (path: path, file: fileAt?.call(path) ?? (throw ToolArgumentError('没有找到文件 $path'))),
    ];

/// 把 [args] 里的那条从 [outbox] 发出去，返回告诉模型的一句话。[outbox] 为空是用户正看着这段对话。
Future<String> sendWith(AgentOutbox? outbox, ToolArgs args, {UserWords? words, File? Function(String path)? fileAt}) {
  if (outbox == null) throw const ToolUnavailable('用户正在看这段对话，直接写出来就能看到，不用发消息');
  final message = args.string('message')?.trim() ?? '';
  if (message.isEmpty) throw const ToolArgumentError('message 不能为空');
  final to = args.string('to')?.trim() ?? '';
  if (to.isEmpty) throw const ToolArgumentError('to 必填：Agent 的编号，或 main');
  return outbox.send(to, message, words: words, files: handedFiles(args, fileAt));
}

/// 主对话收到 Agent 的消息、不用告诉用户时调。
class NoReplyTool extends AgentTool {
  const NoReplyTool();

  @override
  String get name => noReplyName;

  @override
  String get description => '收到 Agent 的消息、不需要告诉用户时调用。回答用户时不用。';

  @override
  Map<String, Object?> get parameters => const {'type': 'object', 'properties': <String, Object?>{}};

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const UnknownTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async =>
      throw const ToolUnavailable('用户在等你回答，写出回答');
}
