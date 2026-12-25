/// 一问怎么跑，拆成几个服务（见 `plugins/kernel.dart`）：循环本身（[agentDriver]）只管先后，
/// 问模型、取历史、跑工具、授权、要不要停都是别的服务的事。换掉压缩就是给 [agentHistory]
/// 另提供一份；多一道检查就是包一层 [agentAuthorize]；另一种 Agent 是 [agentProfiles] 里的
/// 一项，带着自己的几个插件。
///
/// App 自带的那几份实现在 `loop_plugins.dart`。
library;

import 'dart:async';

import '../plugins/kernel.dart';
import 'agent_loop.dart';
import 'authorization.dart';
import 'chat.dart';
import 'context_budget.dart';
import 'llm_client.dart';
import 'sse.dart';
import 'tool.dart';

/// 跑一问要的东西。各插件在这一问里要记的（重发时去没去图、同一个调用连着要了几轮）放在
/// [state]，插件自己不留。
class AgentRun {
  AgentRun({
    required this.kernel,
    required this.model,
    required this.tools,
    required this.history,
    required this.cancelled,
    this.system,
    this.newQuestion = false,
    this.window,
    this.restAt,
    this.withReasoning = true,
    this.images,
    this.output,
    this.maxRounds = 100,
    this.closingNote,
    this.incoming,
    AgentMemory? memory,
  }) : memory = memory ?? AgentMemory();

  final Kernel kernel;
  final ChatModel model;
  final ToolHost tools;

  /// 系统提示。为空时 [history] 里也没有。
  final ChatMessage? system;

  /// 到这一问为止的消息，不含系统提示；最后一条是这一问刚加上的。
  final List<ChatMessage> history;

  /// 用户按了停止。
  final Future<void> cancelled;

  /// 新起的一问（不是回答提问）：开始前先看历史要不要换短，见 [HistoryMoment.question]。
  final bool newQuestion;

  /// 模型的上下文窗口，取一次可能要请求模型清单。不给就不主动压缩，只在被拒时压。
  final Future<int> Function()? window;

  /// 办完以后要隔很久才接着办的，历史超过这么长就换短，开始时、结束时各看一次：不必带着全部过程，
  /// 隔久了缓存也已经没有了。为空的只在快装不下时换。
  final int? restAt;

  /// 估长度时推理过程算不算（与 `LlmConfig.echoesReasoning` 一致）。
  final bool withReasoning;

  /// 当前模型能不能看图。历史里的图只在发出时按它去掉，历史本身不动：存下的字节不变，
  /// 换回能看图的模型时图还在。为空时一律照发、被拒也不重发。
  final ImageSupport? images;

  /// 给了就要模型最后交一个符合形状的结果，见 [RunOutput]。
  final RunOutput? output;

  /// 调工具的轮数上限，到了就收尾。
  final int maxRounds;

  /// 收尾轮附在请求末尾的那句话，不给用 Remi 的说法（回答用户的问题）。
  final String Function(AgentLimit limit, String reason)? closingNote;

  /// 取走跑的途中送到的消息（每条是写好了给模型看的样子）：每轮工具做完、准备停下时各取一次，接在历史后面
  /// 接着跑。为空是不收。
  final List<String> Function()? incoming;

  /// 这段对话里一问与一问之间要记的。
  final AgentMemory memory;

  final _state = <Object, Object>{};

  /// 插件 [key] 在这一问里记的东西，第一次用时由 [create] 建。
  T state<T extends Object>(Object key, T Function() create) => _state.putIfAbsent(key, create) as T;
}

/// 一段对话里一问与一问之间要记的，换对话、历史被换掉时作废（[forget]）。
class AgentMemory {
  /// 服务端量过的那段历史前缀。
  MeasuredPrefix? measured;

  /// 上次压完的历史有几条；连着几次压完只走了一轮就又压。
  int? compactedLength;
  var rapid = 0;

  /// 交接摘要没写成的，长到这么多再试。
  var retryAt = 0;

  void forget() {
    measured = null;
    compactedLength = null;
    rapid = 0;
    retryAt = 0;
  }
}

/// 循环：取历史、问模型、跑工具，直到要停。只许 App 自带的插件换：用 TSX 写整个循环够不够
/// 快还没测。
const agentDriver = StreamMethod<AgentRun, AgentEvent>('agent.driver@1');

/// 一次请求是做什么的。
enum ModelPurpose {
  /// 循环里的一轮。
  round,

  /// 压缩时要的摘要：出错由压缩自己处理，重发、去图那几层不管。
  summary,

  /// 对话以外单独问的一次：同样不重发、不去图，出错交给问的那一处。
  single,
}

/// 问一次模型。
class ModelRequest {
  const ModelRequest({
    required this.run,
    required this.messages,
    required this.tools,
    required this.cancelled,
    this.purpose = ModelPurpose.round,
    this.toolChoice,
    this.format,
    this.closing = false,
  });

  final AgentRun run;
  final List<ChatMessage> messages;
  final List<ToolSpec> tools;
  final Future<void> cancelled;
  final ModelPurpose purpose;
  final Object? toolChoice;
  final ResponseFormat? format;

  /// 收尾轮：不许再调工具。
  final bool closing;

  ModelRequest copyWith({
    List<ChatMessage>? messages,
    List<ToolSpec>? tools,
    Object? toolChoice,
    ResponseFormat? format,
  }) => ModelRequest(
    run: run,
    messages: messages ?? this.messages,
    tools: tools ?? this.tools,
    cancelled: cancelled,
    purpose: purpose,
    toolChoice: toolChoice ?? this.toolChoice,
    format: format ?? this.format,
    closing: closing,
  );
}

/// 流式问模型。包它的一层可以在里面那次断了以后再往里走一次；已经交出去的作废时，先交一个
/// [StreamRestarted]。
const agentModel = StreamMethod<ModelRequest, ChatDelta>('agent.model@1');

/// 把 [agentModel] 当成一个普通的模型用：压缩要摘要时、对话以外单独问一次时。
class ServiceModel implements ChatModel {
  const ServiceModel(this.run) : purpose = ModelPurpose.summary;

  /// 单独问一次，没有对话，也没有工具。
  ServiceModel.single(Kernel kernel, ChatModel model)
    : purpose = ModelPurpose.single,
      run = AgentRun(
        kernel: kernel,
        model: model,
        tools: const _NoTools(),
        history: const [],
        cancelled: Completer<void>().future,
      );

  final AgentRun run;
  final ModelPurpose purpose;

  @override
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    ResponseFormat? format,
  }) => run.kernel.stream(
    agentModel,
    ModelRequest(
      run: run,
      messages: messages,
      tools: tools,
      cancelled: cancelled,
      purpose: purpose,
      toolChoice: toolChoice,
      format: format,
    ),
  );
}

class _NoTools implements ToolHost {
  const _NoTools();

  @override
  List<ToolSpec> get specs => const [];

  @override
  bool readOnly(ToolCall call) => false;

  @override
  Never noSuchMethod(Invocation invocation) => throw StateError('单独问一次时没有工具');
}

/// 什么时候取历史。
enum HistoryMoment {
  /// 新的一问开始前。
  question,

  /// 一轮工具的结果记下以后，发下一轮之前。
  round,

  /// 这一问答完了，只有给了 [AgentRun.restAt] 的才看。
  rest,

  /// 服务端以超长拒绝了：必须换短，换不了就报错。
  overflow,
}

class HistoryRequest {
  const HistoryRequest({
    required this.run,
    required this.moment,
    required this.history,
    this.next = const [],
    this.measured,
  });

  final AgentRun run;
  final HistoryMoment moment;

  /// 到目前为止的历史，不含系统提示。
  final List<ChatMessage> history;

  /// 接在它后面发的（新的一问）。
  final List<ChatMessage> next;

  /// 服务端量过的那段前缀。
  final MeasuredPrefix? measured;
}

/// 取发给模型的历史。交回空是照旧；交回一份就整个换成它，换成的样子记进对话记录。
const agentHistory = Method<HistoryRequest, List<ChatMessage>?>('agent.history@1');

/// 执行一次工具调用。
class ToolInvocation {
  const ToolInvocation({
    required this.host,
    required this.call,
    this.cancelled,
    this.steps,
    this.nested = false,
    this.turn,
  });

  final ToolHost host;
  final ToolCall call;
  final Future<void>? cancelled;
  final StepSink? steps;

  /// 在 run_code 的代码里调的：结果交给代码，不进上下文。
  final bool nested;

  /// 同一轮里的先后，见 [ToolTurn]。
  final ToolTurn? turn;

  ToolInvocation withCall(ToolCall call) =>
      ToolInvocation(host: host, call: call, cancelled: cancelled, steps: steps, nested: nested, turn: turn);
}

/// 同一轮里几个调用并行，但要按模型写的先后开始（先填的表填完了才轮到提交）。包工具的那几层
/// 各花多久不影响先后：前一个开始了，后一个才开始。
class ToolTurn {
  ToolTurn(this.before);

  /// 前一个开始了（或者被拦下、不会开始了）。
  final Future<void>? before;
  final _begun = Completer<void>();

  Future<void> get begun => _begun.future;

  void begin() {
    if (!_begun.isCompleted) _begun.complete();
  }

  /// 不会开始了：排在它后面的只等它前面的。
  void skip() {
    if (_begun.isCompleted) return;
    if (before case final before?) {
      unawaited(before.then((_) => begin()));
    } else {
      begin();
    }
  }
}

/// 执行工具。做到一半出错不换一份实现再做一次。拦下用 [Blocked]，原因会告诉模型。
const agentToolRun = Method<ToolInvocation, ToolRun>(
  'agent.tools.run@1',
  policy: ServicePolicy(onProviderError: OnProviderError.stop),
);

/// 执行一次调用；被插件拦下的也变成一句发回模型的话。
Future<ToolRun> runTool(Kernel kernel, ToolInvocation invocation) async {
  try {
    return await kernel.call(agentToolRun, invocation);
  } on Blocked catch (blocked) {
    final message = '没有执行：${blocked.reason}';
    return ToolRun(content: encodeToolResult({'error': message}), failure: message);
  } finally {
    invocation.turn?.skip();
  }
}

/// 问一步写操作能不能办理。
class AuthorizeRequest {
  const AuthorizeRequest({
    required this.session,
    required this.tool,
    required this.consequence,
    required this.step,
  });

  /// 这段对话里与授权有关的事实。
  final AuthSession session;
  final String tool;
  final Consequence consequence;
  final WriteStep step;
}

/// 写操作执行前最后问它一次。只有 App 自带的插件能提供、能包（见
/// `plugins/builtin/authorize_plugin.dart`）。
const agentAuthorize = Method<AuthorizeRequest, Verdict>(
  'agent.authorize@1',
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 循环走到了哪一步。
sealed class LoopCheck {
  const LoopCheck(this.run, this.round);

  final AgentRun run;

  /// 第几轮，从 1 起。
  final int round;
}

/// 模型要调这几个工具，还没执行。
class BeforeTools extends LoopCheck {
  const BeforeTools(super.run, super.round, this.calls);

  final List<ToolCall> calls;
}

/// 这一轮的工具都执行完了。
class AfterTools extends LoopCheck {
  const AfterTools(super.run, super.round, this.runs);

  final List<ToolRun> runs;
}

/// 模型没有再调工具，说了 [text]。
class Answered extends LoopCheck {
  const Answered(super.run, super.round, this.text);

  final String text;
}

sealed class LoopDecision {
  const LoopDecision();
}

/// 照常：该执行的执行，该问下一轮的问下一轮，答完了就结束。
class Proceed extends LoopDecision {
  const Proceed();
}

/// 收尾：再问一轮，不许调工具，让模型凭已经查到的作答。用在 [BeforeTools] 时，这一轮的调用
/// 都不执行，各回一句 [refusal]。
class WrapUp extends LoopDecision {
  const WrapUp(this.limit, {required this.note, this.refusal = '未执行'});

  final AgentLimit limit;

  /// 附在收尾那次请求末尾的话，不记进历史。
  final String note;
  final String refusal;
}

/// 只用在 [Answered]：还不能停，把 [note] 作为一条应用提示接上，再问一轮。到了轮数上限时
/// 不理会。
class KeepGoing extends LoopDecision {
  const KeepGoing(this.note);

  final String note;
}

/// 要不要停。
const agentNext = Method<LoopCheck, LoopDecision>('agent.next@1');

/// 一种 Agent：聊天、自动任务、写应用各是一项。
class AgentProfile {
  const AgentProfile({required this.id, required this.plugins, this.maxRounds = 100, this.closingNote});

  final String id;

  /// 只在这种对话里装的插件（自己的工具、提示、压缩办法），每开一段对话建一份。
  final List<Plugin> Function() plugins;

  /// 同 [AgentRun.maxRounds]。
  final int maxRounds;

  /// 同 [AgentRun.closingNote]。
  final String Function(AgentLimit limit, String reason)? closingNote;
}

String _profileId(AgentProfile profile) => profile.id;

const agentProfiles = ListMethod<void, AgentProfile>('agent.profiles@1', id: _profileId);

/// 开着的一段对话：只管这一段的内核，装好了 [profile] 的插件。用完 [close]。
class AgentConversation {
  AgentConversation._(this.kernel, this.profile);

  /// 在 [app] 上开一段 [profile] 对话，[app] 里装着的插件只有能进这种对话的（[Plugin.conversations]）
  /// 看得见；[extra] 是这一段另外要装的，[maxRounds] 不给就按这种对话的。
  factory AgentConversation.open(Kernel app, String profile, {List<Plugin> extra = const [], int? maxRounds}) {
    final found = app.get(agentProfiles, null).where((p) => p.id == profile).firstOrNull;
    if (found == null) throw StateError('没有叫 $profile 的 Agent');
    final kernel = app.fork(admits: (p) => p.conversations?.contains(profile) ?? true);
    for (final plugin in [...found.plugins(), ...extra]) {
      unawaited(kernel.install(plugin));
    }
    return AgentConversation._(
      kernel,
      maxRounds == null
          ? found
          : AgentProfile(id: found.id, plugins: found.plugins, maxRounds: maxRounds, closingNote: found.closingNote),
    );
  }

  final Kernel kernel;
  final AgentProfile profile;

  void close() => unawaited(kernel.close());
}
