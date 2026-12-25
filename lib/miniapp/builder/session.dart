/// 写应用的制作会话：单独的一段对话，系统提示词与工具整场不变（前缀缓存），模型调工具
/// 写代码，直到 finish 通过、问用户（ask_user）或者说完话停下。
///
/// 会话层与循环都与 Remi 共用（[AgentSession]、[AgentLoop]：每问前与中途的压缩、重复调用
/// 保护、轮数上限后的收尾），只是
/// 工具那一侧换成 [_BuildHost]：结果是给模型看的纯文字（代码不该编成 JSON 字符串），
/// 按顺序一个个执行，也不过授权关（制作时会改东西的能力一律被拦下，装应用要用户自己点）。
library;

import 'dart:async';
import 'dart:convert';

import '../../agent/agent_loop.dart';
import '../../agent/agent_session.dart' show Compaction;
import '../../agent/loop_plugins.dart' show CompactionPlugin;
import '../../plugins/agent_services.dart' show ProfilesPlugin, PromptParts, PromptSection;
import '../../plugins/kernel.dart' show Kernel;
import '../../state/agent_thread.dart';
import '../../state/assistant_models.dart' show ReplyStatus;
import '../../agent/chat.dart';
import '../../agent/agent_line.dart' show AgentLine, agentSection;
import '../../agent/agents.dart' show AgentOutbox;
import '../../agent/llm_client.dart';
import '../../agent/results.dart' show AfterStep, StepTopic, ToolImage, ToolOutput, UnknownTopic;
import '../../agent/sse.dart';
import '../../agent/tool.dart' show ImageSupport, StepSink, ToolHost, ToolRun;
import '../../state/chat_log.dart';
import '../../agent/tool.dart' show ToolArgs, ToolArgumentError, ToolUnavailable;
import '../../agent/tools/ask_user.dart';
import '../../agent/tools/message_agent.dart';
import 'tools.dart';

sealed class BuildEvent {
  const BuildEvent();
}

/// 模型说的一小段话。
class BuildText extends BuildEvent {
  const BuildText(this.text);
  final String text;
}

/// 模型想的一小段。
class BuildThinking extends BuildEvent {
  const BuildThinking(this.text);
  final String text;
}

/// 开始一次工具调用。[title] 是给用户看的一行，如「运行 rucgo check」。
class BuildStepStarted extends BuildEvent {
  const BuildStepStarted(this.id, this.tool, this.title, [this.args = const {}]);
  final String id;
  final String tool;
  final String title;

  /// 模型给的原参数（bash 的 command 等），过程行只看 [title]。
  final Map<String, Object?> args;
}

class BuildStepFinished extends BuildEvent {
  const BuildStepFinished(this.id, this.result);
  final String id;
  final BuildToolResult result;
}

/// 清单换了。
class BuildTodos extends BuildEvent {
  const BuildTodos(this.items);
  final List<BuildTodo> items;
}

/// 模型问用户，停下来等 [BuildSession.send] 交回答。
class BuildAsked extends BuildEvent {
  const BuildAsked(this.question, this.options);
  final String question;
  final List<String> options;
}

/// 交付了一版。
class BuildDelivered extends BuildEvent {
  const BuildDelivered(this.version, this.summary);
  final int version;
  final String summary;
}

/// 较早的过程压缩成了摘要（历史太长）。
class BuildCompacted extends BuildEvent {
  const BuildCompacted();
}

/// 模型的一回合（话和工具调用、调用的结果）记进了历史：到这里为止的都可以存下。
class BuildCommitted extends BuildEvent {
  const BuildCommitted();
}

/// 连接断了，等一会儿重发这一轮：这一轮已经显示的话作废。
class BuildRetrying extends BuildEvent {
  const BuildRetrying(this.attempt, this.delay);
  final int attempt;
  final Duration delay;
}

/// 这一轮结束（等用户说话）。
class BuildIdle extends BuildEvent {
  const BuildIdle({this.stopped = false, this.error});
  final bool stopped;
  final String? error;
}

/// builder-prompt.md 按最外层的标签分段，段名就是标签名；第一个标签之前的是身份（role）。
List<PromptSection> promptSections(String text) {
  final heads = RegExp(r'^<([a-z_]+)>$', multiLine: true).allMatches(text).toList();
  if (heads.isEmpty) return [PromptSection('role', text)];
  return [
    PromptSection('role', text.substring(0, heads.first.start)),
    for (final (i, head) in heads.indexed)
      PromptSection(head[1]!, text.substring(head.start, i + 1 < heads.length ? heads[i + 1].start : text.length)),
  ];
}

class BuildSession {
  BuildSession({
    required this.model,
    required this.tools,
    required String system,
    required this.thread,
    required Kernel kernel,
    this.window,
    this.withReasoning = true,
    this.images,
  }) : _prompt = PromptParts(system: promptSections(system), tools: const []) {
    thread.open(
      kernel,
      ProfilesPlugin.build,
      plugins: () => [
        CompactionPlugin(
          id: 'remi.compaction.build',
          compaction: Compaction(prompt: buildSummaryPrompt, appendix: () async => _state()),
        ),
      ],
    );
  }

  /// 压缩时接在摘要后面的现状，从源头现取（同 Claude Code 压完重新附上最近读写的文件）：
  /// 步骤清单、/app 里的文件、最近改过的至多 [restoredFiles] 个文件的内容（太长的只给路径）。
  String _state() {
    final files = tools.draftFiles;
    final restored = <String>[];
    final pathsOnly = <String>[];
    var room = restoredChars;
    for (final f in tools.recentFiles.take(restoredFiles)) {
      if (f.content.length <= room) {
        room -= f.content.length;
        restored.add('<file path="/app/${f.path}">\n${f.content}\n</file>');
      } else {
        pathsOnly.add('/app/${f.path}');
      }
    }
    return [
      '<current_state>',
      if (todos.isNotEmpty) ...[
        '步骤：',
        for (final t in todos)
          '- [${t.done
              ? 'x'
              : t.active
              ? '>'
              : ' '}] ${t.text}',
      ],
      '/app 里的文件：${files.isEmpty ? '（空）' : files.join('、')}',
      if (restored.isNotEmpty) ...['最近改过的文件（现在的内容）：', ...restored],
      if (pathsOnly.isNotEmpty) '最近改过、太长没附上的：${pathsOnly.join('、')}（要改先 read）',
      '</current_state>',
    ].join('\n');
  }

  final ChatModel model;
  final BuildTools tools;

  /// 模型的上下文窗口。给了就在历史超过预算时先压缩较早的过程（见 [AgentSession.run]）。
  final Future<int> Function()? window;

  /// 有上级：结果与问题发给上级。启动时定下，这个 Agent 运行期间不变，系统提示与工具也就不变。
  bool reports = false;

  List<ToolSpec> get _specs => reports ? _reportingSpecs : BuildTools.specs;

  static final _reportingSpecs = [
    for (final s in BuildTools.specs)
      s.name == BuildTools.finishName
          ? ToolSpec(name: s.name, description: '${s.description}summary 会作为结果发给 main，不用再另发消息。', parameters: s.parameters)
          : s,
    const MessageAgentTool().spec,
  ];

  /// 模型能不能看图（与 Remi 共用同一份记录）：带图被拒时去掉图重发并记下。
  final ImageSupport? images;

  /// 这段对话。停在提问上的，下一句话当作回答。
  final AgentThread thread;

  Kernel get kernel => thread.kernel!;

  /// 与 `LlmConfig.echoesReasoning` 一致，估长度用。
  final bool withReasoning;

  final PromptParts _prompt;

  late final _reportingPrompt = _prompt.insertAfter('role', agentSection);

  ChatMessage get _system => ChatMessage.system((reports ? _reportingPrompt : _prompt).systemText);

  List<BuildTodo> todos = const [];

  /// 停在一个还没答的提问上时，那次调用的编号。0.2.0 起存下的制作里，这个工具叫 ask。
  static String? pendingAsk(AgentThread thread) => thread.pendingAsk(AskUserTool.toolName) ?? thread.pendingAsk('ask');

  /// 到目前为止的对话（含系统提示词）。
  List<ChatMessage> get history => [_system, ...thread.history];

  /// 用户说一句话（或回答提问），跑到模型停下为止。
  /// [pictures] 是用户附的图（data URL）：跟在这句话里一起发；回答提问时附在回答后面一条。
  ///
  /// [line] 是与上级收发消息的那一头，[outbox] 问此刻能不能发（用户正看着制作页时不用）。
  Stream<BuildEvent> send(
    String text, {
    required Future<void> cancelled,
    List<String> pictures = const [],
    AgentLine? line,
    AgentOutbox? Function()? outbox,
  }) async* {
    // 停在提问上：这句话就是回答。
    final ask = pendingAsk(thread);
    final parts = [for (final url in pictures) ImagePart(url)];
    final events = thread.log.of(pendingNotesView);
    if (events.isNotEmpty) text = '（${events.join('')}）\n\n$text';
    final at = DateTime.now();
    if (ask != null) {
      final answer = '用户回答：$text${parts.isEmpty ? '' : '（另附了 ${parts.length} 张图）'}';
      thread.add(QuestionPosted(at, ChatMessage.tool(callId: ask, content: answer), answers: ask, reported: events.length));
      if (parts.isNotEmpty) thread.add(MessagesCommitted(at, [ChatMessage.attached(parts)]));
    } else {
      final message = parts.isEmpty ? ChatMessage.user(text) : ChatMessage.attached([TextPart(text), ...parts]);
      thread.add(QuestionPosted(at, message, reported: events.length));
    }
    final host = _BuildHost(tools, cancelled, specs: _specs, outbox: reports ? outbox ?? () => null : null);
    try {
      await for (final e in thread.run(
        model: model,
        system: _system,
        tools: host,
        cancelled: cancelled,
        newQuestion: ask == null,
        window: window,
        withReasoning: withReasoning,
        images: images,
        incoming: line?.take,
      )) {
        thread.apply(e);
        switch (e) {
          case AgentText(:final text):
            yield BuildText(text);
          case AgentReasoning(:final text):
            yield BuildThinking(text);
          case AgentThoughtEnded() || AgentRoundSkipped() || AgentSaying():
            break;
          case AgentRetrying(:final attempt, :final delay):
            yield BuildRetrying(attempt, delay);
          case StepStarted(:final call):
            final args = _args(call.arguments);
            line?.onStep(call.name);
            yield BuildStepStarted(call.id, call.name, stepTitle(call.name, args), args ?? const {});
          case StepFinished(:final callId):
            final result = host.results.remove(callId) ?? const BuildToolResult('没有执行。', ok: false);
            if (result.todos case final List<BuildTodo> list) {
              todos = list;
              yield BuildTodos(list);
            }
            yield BuildStepFinished(callId, result);
            if (result.finished case final v?) yield BuildDelivered(v.number, v.note);
          case AgentCommitted():
            yield const BuildCommitted();
          case AgentCompacted():
            yield const BuildCompacted();
          case AgentAsked(:final question, :final options):
            yield BuildAsked(question, options);
          case AgentFinished(:final stopped):
            yield BuildIdle(stopped: stopped);
        }
      }
    } on Object catch (e) {
      thread.end(ReplyStatus.failed, error: e);
      if (e is! LlmError) rethrow;
      yield BuildIdle(error: e.message);
    }
  }

  static Map<String, Object?>? _args(String raw) {
    try {
      final v = jsonDecode(raw.trim().isEmpty ? '{}' : raw);
      return v is Map<String, Object?> ? v : null;
    } on FormatException {
      return null;
    }
  }

  /// 浏览器命令的那一行：打开哪个网站、点、填、看请求……
  static String webStepTitle(String command) {
    // 参数常带引号（rucgo web open 'https://…'），去掉再认。
    final words = [for (final w in command.split(RegExp(r'\s+'))) w.replaceAll(RegExp(r"""^['"]|['"]$"""), '')];
    final op = words.length > 2 ? words[2] : '';
    final arg = words.length > 3 ? words[3] : '';
    return switch (op) {
      'open' => '打开 ${Uri.tryParse(arg.contains('://') ? arg : 'https://$arg')?.host ?? arg}',
      'back' => '网页后退',
      'snapshot' => '读取网页',
      'click' => '点击网页元素',
      'fill' => '填写网页表单',
      'press' => '在网页中按键',
      'source' => '读取网页源码',
      'eval' => '在网页中运行脚本',
      'net' => '查看网络请求',
      'shot' => '截取网页',
      _ => '使用浏览器',
    };
  }

  /// 过程行上的一句话。
  static String stepTitle(String tool, Map<String, Object?>? a) {
    String s(String k) => switch (a?[k]) {
      final String v => v.replaceFirst(RegExp(r'^/app/'), ''),
      _ => '',
    };
    return switch (tool) {
      BuildTools.readName => '读取 ${s('path')}',
      BuildTools.writeName => '写入 ${s('path')}',
      BuildTools.editName => '修改 ${s('path')}',
      BuildTools.bashName => switch (s('command')) {
        final c when c.startsWith('rucgo check') => '检查并试画首页',
        final c when c.startsWith('rucgo test') => '运行测试',
        final c when c.startsWith('rucgo run') => '试运行 ${c.substring(9).trim()}',
        final c when c.startsWith('rucgo open') => '重开预览',
        final c when c.startsWith('rucgo ui') => '读取预览',
        final c when c.startsWith('rucgo tap') || c.startsWith('rucgo set') || c.startsWith('rucgo back') => '操作预览',
        final c when c.startsWith('rucgo shot') => '截取预览',
        final c when c.startsWith('rucgo web') => webStepTitle(c),
        // 模型写了说明就显示说明：只取第一行，太长截断（过程行只有一行）。
        final c => switch (s('description').split('\n').first.trim()) {
            '' => '运行 ${c.length > 40 ? '${c.substring(0, 39)}…' : c}',
            final d => d.length > 30 ? '${d.substring(0, 29)}…' : d,
          },
      },
      BuildTools.todoName => '更新步骤',
      BuildTools.finishName => '交付',
      messageAgentName => '告诉主对话',
      _ => tool,
    };
  }
}

/// 写应用的工具接到 [AgentLoop] 上。同一轮里的调用按顺序一个个执行（先写文件再检查），
/// 执行结果留在 [results] 里交给 [BuildSession] 转成界面事件。
class _BuildHost implements ToolHost {
  _BuildHost(this.tools, Future<void> cancelled, {required this.specs, this.outbox}) {
    unawaited(cancelled.then((_) => _stopped = true));
  }

  final BuildTools tools;
  final results = <String, BuildToolResult>{};
  var _stopped = false;
  Future<void> _tail = Future.value();

  @override
  final List<ToolSpec> specs;

  /// 没有上级的为空；有的，问一次给出此刻的口子（见 [sendWith]）。
  final AgentOutbox? Function()? outbox;

  @override
  bool readOnly(ToolCall call) => call.name == BuildTools.readName;

  @override
  Future<String> callKey(ToolCall call) async => '${call.name} ${call.arguments.trim()}';

  @override
  StepTopic topic(ToolCall call) => const UnknownTopic();

  @override
  ({String question, List<String> options})? readAsk(ToolCall call) {
    if (call.name != AskUserTool.toolName) return null;
    try {
      return AskUserTool.read(ToolArgs.parse(call.arguments));
    } on ToolArgumentError {
      return null;
    }
  }

  @override
  Future<ToolRun> run(ToolCall call, {Future<void>? cancelled, StepSink? steps}) {
    final done = _tail.then((_) => _run(call));
    _tail = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<ToolRun> _run(ToolCall call) async {
    final args = BuildSession._args(call.arguments);
    BuildToolResult result;
    if (_stopped) {
      result = const BuildToolResult('用户按了停止，没有执行。', ok: false);
    } else if (args == null) {
      result = const BuildToolResult('参数不是合法的 JSON 对象，请按工具的参数格式重新调用。', ok: false);
    } else if (call.name == AskUserTool.toolName) {
      result = BuildToolResult(AskUserTool.refusal(ToolArgs(args)), ok: false);
    } else if ((call.name, outbox) case (messageAgentName, final outbox?)) {
      try {
        result = BuildToolResult(await sendWith(outbox(), ToolArgs(args)));
      } on ToolArgumentError catch (e) {
        result = BuildToolResult('没有发出：${e.message}', ok: false);
      } on ToolUnavailable catch (e) {
        result = BuildToolResult(e.message);
      }
    } else {
      try {
        result = await tools.run(call.name, args);
      } on Object catch (e) {
        result = BuildToolResult('工具出错：$e', ok: false);
      }
    }
    results[call.id] = result;
    return ToolRun(
      content: result.text,
      failure: result.ok ? null : result.text,
      after: result.finished == null ? AfterStep.read : AfterStep.end,
      output: result.shots.isEmpty
          ? null
          : ToolOutput(data: null, images: [
              for (final (i, jpeg) in result.shots.indexed)
                ToolImage(id: 'img_shot_${call.id}_$i', source: '预览截图', jpeg: jpeg),
            ]),
    );
  }
}

/// 写应用会话压缩较早过程时的系统提示，逐字固定。
/// 压缩后重新附上的最近改过的文件：至多几个、内容合计至多多少字。
const restoredFiles = 5;
const restoredChars = 24000;

const buildSummaryPrompt = '''
（应用提示，不是用户说的）过程太长了，要压缩。这一次不要调用工具，也不要回答用户，只把到目前为止的过程写成一份摘要：后面会用它代替上面的全部原文，再附上步骤清单与最近改过的文件。

摘要保留四类内容：
1. 用户的要求与回答：原话照抄，包括问了什么、用户怎么答的。
2. 已经定下的做法：应用的 id 与名字、用到的能力与权限、数据怎么存、有哪些页面。
3. 进度：写过、改过哪些文件（只写路径和改了什么，不抄代码）、最近一次 rucgo check 的结论、交付过第几版。
4. 还没解决的问题：检查或试运行报的错、用户提了还没做的改动。

对话开头如果已有 <conversation_summary>，那是更早的摘要，其中的内容照样并入这四类，不要丢。

不保留文件内容和命令的完整输出：文件都还在 /app 里，随时能读。

用中文，按上面四类各写一个小标题，下面分条，每条一句；哪一类没有就写「无」。只输出摘要本身。
''';
