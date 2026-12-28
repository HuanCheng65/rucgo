/// 一次制作：对话、步骤、待办、预览与「添加/更新」。和制作页分开，离开页面也接着做，Remi
/// 里的应用卡看的也是它。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/tools/todo.dart' show WorkStep, activeStep;
import '../../agent/agent_run.dart' show AuthorizeRequest, agentAuthorize;
import '../../agent/authorization.dart' hide Consequence;
import '../../agent/authorization.dart' as authz show Consequence;
import '../../agent/intent_check.dart';
import '../../agent/model_usage.dart';
import '../../agent/agent_line.dart';
import '../../agent/agents.dart';
import '../../agent/tasks/task.dart' show UserWords;
import '../../agent/tasks/task_log.dart';
import '../../agent/tool.dart' show ToolArgumentError, ToolUnavailable;
import '../../agent/loop_plugins.dart' show loopKernel;
import '../../agent/tools/build_app.dart' show AppBuildStarter;
import '../../capabilities/permissions.dart';
import '../../capabilities/capability.dart';
import '../../capabilities/registry.dart';
import '../../plugins/hook_trial.dart' show HookCase;
import '../../plugins/kernel.dart' show Kernel;
import '../../state/page_trial.dart' show pageTrialContainer;
import '../../plugins/kernel.dart' show Blocked;
import '../../state/agent_thread.dart';
import '../../state/agents.dart';
import '../../state/assistant.dart';
import '../../state/authorization.dart' show ProviderAuthStore, authLogProvider;
import '../../state/capabilities.dart';
import '../../state/chat_log.dart';
import '../../state/chat_log_writer.dart';
import '../../state/hook_inputs.dart' show realHookInput;
import '../../state/plugins.dart' show pluginKernelProvider;
import '../../background/worker.dart' show scheduleMiniAppTimer;
import '../../net/http_client.dart' show isConnectionDropped, isOffline;
import '../apps.dart';
import '../engine.dart';
import '../../plugins/points.dart' show isPagePoint;
import '../exports.dart' show loadMiniAppManifest, miniAppExports;
import '../browser/web_devtool.dart';
import '../studio/devtool.dart';
import '../studio/project.dart';
import '../studio/sandbox.dart';
import '../permissions.dart';
import '../user_apps.dart';
import 'builder.dart';
import 'session.dart';
import 'tools.dart';

/// 对话里的一项。
sealed class BuildItem {}

/// 这次调用是不是浏览器命令（bash 跑 rucgo web …）。
bool isWebCommand(String tool, Map<String, Object?> args) =>
    tool == BuildTools.bashName && (args['command'] as String? ?? '').trimLeft().startsWith('rucgo web');

/// 用户说的话。
class BuildSaid extends BuildItem {
  BuildSaid(this.text, [this.pictures = const [], this.words]);
  final String text;

  /// 从主对话交过来的：[text] 是 Remi 整理的要求，这里是用户的原话，核对授权只认它。直接在制作页说的
  /// 为空，[text] 就是原话。
  final List<UserWords>? words;

  /// 附的图（data URL）。
  final List<String> pictures;
}

/// 模型说的话（流式写进来）。
class BuildReply extends BuildItem {
  final text = StringBuffer();
}

/// 一次工具调用。
class BuildStep extends BuildItem {
  BuildStep(this.id, this.tool, this.title, {this.web = false});
  final String id;
  final String tool;
  final String title;
  BuildToolResult? result;

  /// 是浏览器命令（rucgo web）。
  final bool web;

  bool get isCheck => title == '检查并试画首页';
}

/// 一行说明：交付了第几版、出错、停了。
class BuildNote extends BuildItem {
  BuildNote(this.text, {this.error = false, this.retry = false});

  /// 用户按了停止。
  BuildNote.stopped() : this(_stopped);
  static const _stopped = '已停止';
  bool get isStopped => text == _stopped;

  final String text;
  final bool error;

  /// 「连接中断，几秒后重试」：重发后有了新内容就拿掉。
  final bool retry;
}

/// 交付了一版：对话里一张版本卡，点了在预览里看那一版。
class BuildVersion extends BuildItem {
  BuildVersion(this.number, this.note);
  final int number;
  final String note;
}

/// 对话里一项存下来的样子（见 [BuildRoundEntry]）。连接中断的提示、空的回话不存。
Map<String, Object?>? buildItemToJson(BuildItem item) => switch (item) {
  BuildSaid(:final text, :final pictures, :final words) => {
    't': 'said',
    'text': text,
    if (pictures.isNotEmpty) 'pictures': pictures,
    'words': ?words?.map((w) => w.toJson()).toList(),
  },
  BuildReply(:final text) => text.isEmpty ? null : {'t': 'reply', 'text': '$text'},
  BuildStep(:final id, :final tool, :final title, :final web, :final result) => {
    't': 'step',
    'id': id,
    'tool': tool,
    'title': title,
    if (web) 'web': true,
    if (result != null) 'result': {'text': _cut(result.text), 'ok': result.ok},
  },
  BuildNote(:final retry) when retry => null,
  BuildNote(:final text, :final error) => {'t': 'note', 'text': text, if (error) 'error': true},
  BuildVersion(:final number, :final note) => {'t': 'version', 'n': number, 'note': note},
};

BuildItem? buildItemFromJson(Map<String, dynamic> j) => switch (j['t']) {
  'said' => BuildSaid(
    j['text'] as String,
    (j['pictures'] as List? ?? const []).cast<String>(),
    switch (j['words']) {
      final List<dynamic> words => [for (final w in words) UserWords.fromJson((w as Map).cast<String, dynamic>())],
      _ => null,
    },
  ),
  'reply' => BuildReply()..text.write(j['text'] as String),
  'step' => BuildStep(j['id'] as String, j['tool'] as String, j['title'] as String, web: j['web'] == true)
    ..result = switch (j['result']) {
      final Map<String, dynamic> r => BuildToolResult(r['text'] as String, ok: r['ok'] as bool),
      _ => null,
    },
  'note' => BuildNote(j['text'] as String, error: j['error'] == true),
  'version' => BuildVersion(j['n'] as int, j['note'] as String),
  _ => null,
};

/// 存下的步骤输出最长多少字：网页源码一类的很长，界面上看个开头就够。
const _keptOutput = 20000;

String _cut(String text) => text.length <= _keptOutput ? text : '${text.substring(0, _keptOutput)}\n……（后面没存）';

/// 制作到哪了：Remi 的应用卡、制作页顶上的按钮看它。
enum BuildPhase {
  /// 模型在做。
  working,

  /// 模型问了用户，等回答。
  asking,

  /// 停下了，没有交付过（出错、用户停了、只说了话）。
  idle,

  /// 交付了还没添加（或改了还没更新）。
  ready,

  /// 已添加，且没有没更新的改动。
  installed,
}

/// 网页上一步等用户确认：核对没通过以后模型原样再要、核对没完成、或办理方式要求确认。
class WebConfirm {
  WebConfirm(this.action);

  /// 点什么、在哪、表单里填了什么。
  final WebAction action;
  final _answer = Completer<bool>();

  void answer(bool yes) {
    if (!_answer.isCompleted) _answer.complete(yes);
  }
}

/// 做应用在 [agentTypes] 里的编号。
const buildKind = 'build';

class BuildJob extends ChangeNotifier implements WebGate, RunningAgent {
  BuildJob._(this._jobs, this.projectName, this.project, {this.hint}) {
    // 浏览器开关、换页：对话里的网页卡片跟着变。
    web
      ..addListener(notifyListeners)
      ..gate = this;
    // 预览里的 fetch：GET 照草稿的 app.json 真的发，别的方法核对过才发，其余用浏览器录下的
    // 回应（试跑那边在 MiniStudio.web 接上）。
    sandbox
      ..replay = web.replay
      ..declared = (() => appScopes(files['app.json']));
  }

  final BuildJobs _jobs;

  /// 项目目录名，也是这次制作的编号。
  final String projectName;
  final AppProject project;

  /// Remi 起的名字，app.json 写好以前显示它。
  final String? hint;

  final items = <BuildItem>[];
  List<WorkStep> todos = const [];
  BuildAsked? asked;
  String? error;

  /// 制作页输入条里写到一半的话、附好的图（data URL）：离开页面也留着，再进来接着写。
  String draft = '';
  final pictures = <String>[];

  /// 出错、或用户停了，还没有接着做：给一颗「继续」。
  bool get halted =>
      !running && asked == null && (error != null || switch (items.lastOrNull) { BuildNote(:final isStopped) => isStopped, _ => false });

  /// 最近交付的版本号；没有交付过为空。
  int? delivered;

  /// 预览：编译好的代码，换一份时 [previewSerial] 加一（预览重新挂载）。
  String? previewBundle;
  int previewSerial = 0;

  /// 草稿的文件（看源码用），预览换了时跟着换。
  Map<String, String> files = const {};

  /// 预览里看的是第几版；为空是最新的草稿。
  int? previewing;

  /// 交付过的各版，旧的在前。
  List<AppVersion> versions = const [];

  AppBuilder? _builder;
  Future<AppBuilder>? _opening;

  /// 这次制作的对话：给模型的消息、用户说过的话、还没告诉模型的事都由它算。
  late final _thread = AgentThread(now: DateTime.now, onAdded: _added);

  /// 给模型的消息里还没存的几条。
  final _unsaved = <TaskLogEntry>[];
  late final _writer = ChatLogWriter(kind: LoggedChat.messagesOnly, append: _unsaved.add);
  Completer<void>? _stop;
  late final sandbox = StudioSandbox(_jobs.registry, appId: installed?.id ?? 'draft');

  /// 模型看网页用的浏览器（rucgo web）：第一次用时开，这一轮做完就关，问用户的时候留着。
  final web = WebDevtool();

  /// 预览里跑着的应用：制作页显示它，模型用 rucgo ui、tap 等操作它，是同一个。
  late final preview = MiniPreview(
    sandbox: sandbox,
    runtime: () => rootBundle.loadString('assets/miniapp/runtime.js'),
    uiProps: () => rootBundle.loadString('assets/miniapp/ui-props.json'),
  );

  bool get running => _stop != null;

  /// 停下了，结果正在告诉上级。
  bool get telling => _telling;
  bool _telling = false;

  /// 网页上等用户确认的那一步；没有为空。
  WebConfirm? confirming;

  @override
  Future<String?> allow(WebAction action) async {
    final auth = await _auth();
    if (auth == null) return null;
    Verdict verdict;
    try {
      verdict = await (_builder?.session.kernel ?? loopKernel()).call(
        agentAuthorize,
        AuthorizeRequest(
          session: auth,
          tool: 'web',
          consequence: authz.Consequence.irreversible,
          step: WriteStep(intent: action.intent, execute: _never, card: _never),
        ),
      );
    } on Blocked catch (blocked) {
      return '没做：${blocked.reason}';
    } on Object catch (error) {
      // 管授权的插件不在或自己出错：不放行，交给用户确认。
      verdict = ToCard(CardReason.checkFailed, detail: '$error');
    }
    switch (verdict) {
      case Allowed():
        return null;
      case Refused():
        return '这一步不做。';
      case Denied(:final reason, :final fix):
        return '没做：核对认为用户的话没有授权这一步（$reason）。'
            '${fix == null ? '' : '改法：$fix。'}'
            '${action.instead ?? '只为弄清系统怎么用的话，换一个不改东西的办法（看页面、看请求）；确实要真的办这件事，先用 ask_user 问用户。'}';
      case ToCard():
        final c = confirming = WebConfirm(action);
        notifyListeners();
        // 用户按了停止：当作不允许。
        final yes = await Future.any([c._answer.future, ?_stop?.future.then((_) => false)]);
        if (identical(confirming, c)) confirming = null;
        notifyListeners();
        return yes ? null : '没做：用户没有允许这一步。不要换个办法再做同样的事；需要的话用 ask_user 问用户。';
    }
  }

  @override
  void done(WebAction action) => _thread.auth?.executed(action.intent);

  static Never _never([Object? _]) => throw StateError('网页上的一步由浏览器命令自己做');

  /// 已经装上的那个应用（改已有应用，或这次做的已经添加过）。
  MiniAppManifest? get installed => UserApps.byProject(projectName);

  Map<String, Object?> get appJson => switch (files['app.json']) {
    final String text => _json(text),
    null => const {},
  };

  @override
  String get name => switch (appJson['name']) {
    final String n when n.trim().isNotEmpty => n.trim(),
    _ => installed?.name ?? hint ?? '新应用',
  };

  /// 图标底色照它选：定下应用编号以后就用编号，添加前后同一个颜色。
  String get iconId => installed?.id ?? switch (appJson['id']) {
    final String id when id.isNotEmpty => id,
    _ => projectName,
  };

  String? get iconName => appJson['icon'] as String? ?? installed?.iconName;

  /// 有交付过、还没装上的改动。
  bool _pending = false;

  BuildPhase get phase {
    if (running) return BuildPhase.working;
    if (asked != null) return BuildPhase.asking;
    if (_pending) return BuildPhase.ready;
    if (installed != null) return BuildPhase.installed;
    return BuildPhase.idle;
  }

  /// 应用跑起来出错了（预览里或装好以后）：把报错交给模型修。
  Future<void> fix(String error) => send('应用运行时出错：\n$error\n\n请找出原因并修复。');

  Future<AppBuilder> _ensure() => _opening ??= () async {
    final b = await _jobs.openBuilder(project, installed?.id ?? 'draft', _thread);
    b.session
      ..todos = todos
      ..reports = _reports;
    b.workspace.studio.devtool = MiniDevtool(preview, open: _openDraft, gate: this)
      ..hookInput = _jobs.hookInput
      ..pages = _jobs.pages;
    b.workspace.studio.web = web;
    // 装着的那一版已经换掉的页面，用户添加时同意过。
    if (installed case final app?) {
      final wraps = (await loadMiniAppManifest(app))?['wraps'] as List<Object?>?;
      b.workspace.studio.replaced.addAll([...?wraps].whereType<String>().where(isPagePoint));
    }
    _builder = b;
    return b;
  }().onError<Object>((error, stack) {
    // 没打开（如还没填 Key）：下次再试一遍，不一直记着这次的错。
    _opening = null;
    Error.throwWithStackTrace(error, stack);
  });

  /// 正在做、或最近做过它的 Agent。直接在制作页开始的没有。
  AgentRecord? _agent;

  /// 有上级：停下时告诉上级。
  bool get _reports => _agent?.reports ?? false;

  /// 换成 [agent] 来做：它从头开始，不带以前的过程。制作页上以前说过的还在。
  void begin(AgentRecord agent) {
    _agent = agent;
    if (_thread.history.isNotEmpty) _thread.add(HistoryReplaced(DateTime.now(), const []));
    todos = const [];
    asked = null;
    _builder?.session
      ?..todos = todos
      ..reports = _reports;
  }

  /// 有几处正打开着制作页：用户在看，停下时不用再到主对话里说。
  int watchers = 0;

  /// 停下来、或途中发消息时，要不要告诉上级。
  bool get _tellsNow => _reports && watchers == 0;

  /// 正在做的这一轮，停着为空。
  AgentLine? _line;

  /// 正在写的那段话。
  BuildReply? _reply;

  @override
  String get subject => projectName;

  @override
  DateTime? get since => _line?.since;

  @override
  String? get question => running ? null : asked?.question;

  @override
  String? get step => running ? activeStep(todos) ?? items.whereType<BuildStep>().lastOrNull?.title : null;

  @override
  Future<void> deliver(AgentMessage message, {required void Function() onSeen}) async {
    // 正在做的当场看到；没赶上这一轮的，停稳了接着说。
    for (var line = _line; line != null; line = _line) {
      if (await line.offer(message, onSeen: onSeen)) return;
    }
    await send(message.words?.text ?? message.text, words: [?message.words], message: message.block(), onStored: onSeen);
  }

  void _added(ChatEvent event) {
    _writer.write(_thread.log, event);
    // 主对话途中发来的，对话里也看得到。
    if (event case MessageHeard(:final message)) {
      _reply = null;
      items.add(BuildSaid(message.words?.text ?? message.text, const [], [?message.words]));
    }
  }

  Future<void> _tell(ChildOutcome outcome, String text, {required String key, List<String> options = const []}) async {
    try {
      final agent = _agent;
      if (agent == null || !agent.reports) return;
      await _jobs.send?.call(
        AgentMessage(
          from: agent.id,
          to: agent.parent,
          part: ChildPart(kind: buildKind, id: projectName, name: name, outcome: outcome, agent: agent.id),
          key: '$projectName@$key',
          text: text,
          at: DateTime.now(),
          options: options,
        ),
      );
    } on Object catch (e, stack) {
      Zone.current.handleUncaughtError(e, stack);
    }
  }

  /// 停下来了：告诉上级。用户自己停的、正看着制作页的不说。
  Future<void> _report(AgentLine line, {required int? before, required bool stopped}) async {
    if (!_tellsNow || stopped) return;
    final ask = asked;
    // 停下前最后发的那条就是结论；没发的，照它停下时写的话说。
    final said = line.last()?.text ?? items.whereType<BuildReply>().lastOrNull?.text.toString().trim() ?? '';
    final (outcome, text) = switch (error) {
      final failure? => (ChildOutcome.failed, failure),
      null when ask != null => (ChildOutcome.asking, ask.question),
      null when delivered != before => (
          ChildOutcome.done,
          said.isEmpty ? '「$name」做好了，可以预览和添加。' : said,
        ),
      null => (ChildOutcome.asking, said),
    };
    if (text.isEmpty) return;
    await _tell(outcome, text, key: line.since.toIso8601String(), options: ask?.options ?? const []);
  }

  /// 用户说一句话（或回答问题）。跑到模型停下为止。
  ///
  /// 上级发来的，[words] 是其中用户的原话，[message] 是连同补充发给模型的样子，[onStored] 在它存进记录
  /// 以后调。
  Future<void> send(
    String text, {
    List<String> pictures = const [],
    List<UserWords>? words,
    String? message,
    void Function()? onStored,
  }) async {
    text = text.trim();
    if ((text.isEmpty && pictures.isEmpty) || running) return;
    if (text.isEmpty) text = '看图。';
    final roundAt = DateTime.now();
    final line = _line = AgentLine(
      since: roundAt,
      bookkeeping: const {BuildTools.todoName},
      onUpdate: (message, nth) => unawaited(_tell(ChildOutcome.update, message.text, key: '${roundAt.toIso8601String()}#$nth')),
    );
    // 把到这里为止的存下，这时起主对话那边不用再送。
    Future<void> store() async {
      if (!await _record(roundAt)) return;
      onStored?.call();
      line.stored();
    }

    _savedItems = items.length;
    items.add(BuildSaid(text, pictures, words));
    final before = delivered;
    var stoppedHere = false;
    _wordsOf(roundAt, items.last as BuildSaid).forEach(_thread.add);
    asked = null;
    error = null;
    final stop = _stop = Completer<void>();
    // 模型做的时候随时可能调试预览：没人看也不关。
    preview.held = true;
    notifyListeners();
    try {
      final builder = await _ensure();
      if (_jobs.modelNow case final now?) builder.session.use(await now(projectName));
      await _auth();
      final first = _thread.history.isEmpty;
      final sent = message ?? text;
      final opening = first ? AppBuilder.opening(sent, await project.draft()) : sent;
      _reply = null;
      await for (final e in builder.session.send(
        opening,
        cancelled: stop.future,
        pictures: pictures,
        line: line,
        outbox: () => _tellsNow ? line : null,
      )) {
        switch (e) {
          case BuildText(:final text):
            if (items.lastOrNull case BuildNote(:final retry) when retry) items.removeLast();
            if (_reply == null) items.add(_reply = BuildReply());
            _reply!.text.write(text);
          case BuildThinking() || BuildCompacted():
            break;
          case BuildCommitted():
            // 一回合做完就存：App 在一轮中途被关掉，做过的这些也还在。
            await store();
          case BuildRetrying(:final attempt, :final delay):
            // 这一轮的话作废，重发后重新写。
            if (_reply != null) items.remove(_reply);
            _reply = null;
            if (items.lastOrNull case BuildNote(:final retry) when retry) items.removeLast();
            items.add(BuildNote('连接中断，${delay.inSeconds} 秒后第 $attempt 次重试', retry: true));
          case BuildStepStarted(:final id, :final tool, :final title, :final args):
            if (items.lastOrNull case BuildNote(:final retry) when retry) items.removeLast();
            _reply = null;
            items.add(BuildStep(id, tool, title, web: isWebCommand(tool, args)));
          case BuildStepFinished(:final id, :final result):
            // 检查通过时预览已经换成新的一版（rucgo check 自己换，见 MiniStudio）。
            items.whereType<BuildStep>().lastWhere((s) => s.id == id).result = result;
          case BuildTodos(:final items):
            todos = items;
          case BuildAsked():
            asked = e;
          case BuildDelivered(:final version, :final summary):
            delivered = version;
            versions = await project.versions();
            final note = versions.where((v) => v.number == version).firstOrNull?.note ?? '';
            items.add(BuildVersion(version, note));
            // finish 的 summary 是写给用户的那句话，接在对话末尾。
            if (summary.trim().isNotEmpty) items.add(BuildReply()..text.write(summary.trim()));
            _pending = true;
            await refreshPreview();
          case BuildIdle(error: final message, :final stopped):
            if (message != null) error = message;
            stoppedHere = stopped;
            if (stopped) items.add(BuildNote.stopped());
        }
        notifyListeners();
      }
    } on Object catch (e) {
      error = buildErrorText(e);
    } finally {
      _stop = null;
      _telling = _tellsNow && !stoppedHere;
      confirming?.answer(false);
      confirming = null;
      preview.held = false;
      // 问用户时网页留着（多半是请用户在上面登录）；其余时候这一轮做完就关。
      if (asked == null) unawaited(web.close());
      notifyListeners();
      _writer.flush(roundAt);
      await store();
      _line = null;
    }
    // 停下时还没看到的，由送来的那一处接着说（见 [deliver]），这时不算停下；用户叫停的不再办。
    final more = line.waiting && !stoppedHere;
    line.close(ok: true, dropped: stoppedHere);
    try {
      more ? line.flush() : await _report(line, before: before, stopped: stoppedHere);
    } finally {
      // 上级又叫它接着做的，等那一轮自己停下。
      if (_telling && !running) {
        _telling = false;
        if (hasListeners) notifyListeners();
      }
    }
  }

  /// 界面上的项存到第几个了。
  var _savedItems = 0;

  /// 把上次存过以后的消息和界面上添的几项记进项目的对话记录，重开 App 后接着用。一轮里
  /// 每做完一回合存一次，一轮结束再存一次。
  ///
  /// 返回存成了没有。
  Future<bool> _record(DateTime at) async {
    try {
      final messages = [..._unsaved];
      final ask = asked;
      await project.record([
        ...messages,
        BuildRoundEntry(
          at,
          items: [
            for (final i in items.skip(_savedItems))
              if (buildItemToJson(i) case final j?) j.cast<String, dynamic>(),
          ],
          todos: [for (final t in todos) {'text': t.text, 'status': t.status}],
          ask: ask == null ? null : {'question': ask.question, 'options': ask.options},
        ),
      ]);
      _unsaved.removeRange(0, messages.length);
      _savedItems = items.length;
      await project.setName(name);
      UserApps.changes.value++;
      return true;
    } on Object catch (e) {
      debugPrint('存制作对话失败：$e');
      return false;
    }
  }

  /// [said] 里用户的原话。停在提问上时，直接在制作页说的那句是回答它的。
  List<QuestionSent> _wordsOf(DateTime at, BuildSaid said) => switch (said.words) {
    null => [QuestionSent(at, said.text, asked: asked?.question)],
    final words => [for (final w in words) QuestionSent(w.at, w.text, asked: w.question)],
  };

  /// 这次制作里与授权有关的事实：核对记录只收用户说的话。第一次要用时建，不拦的（测试）为空。
  Future<AuthSession?> _auth() async =>
      _thread.auth ??= await _jobs.authorization?.call(checkRecordOf(_thread.log));

  @override
  bool stop() {
    final stop = _stop;
    if (stop == null) return false;
    if (!stop.isCompleted) stop.complete();
    return true;
  }

  /// 编译草稿换上预览。编译不过就留着上一份。
  Future<void> refreshPreview() async {
    final builder = await _ensure();
    final r = await builder.workspace.studio.compile();
    files = await project.draft();
    if (r['ok'] == true && r['code'] is String) _show(r['code']! as String);
    notifyListeners();
  }

  /// rucgo check 通过、rucgo open：模型刚编译好的草稿换上预览。
  Future<void> _openDraft(String code) async {
    files = await project.draft();
    _show(code);
    notifyListeners();
  }

  /// 预览换成 [bundle]（第 [version] 版；为空是草稿），从首页重新开始。
  void _show(String bundle, {int? version}) {
    previewBundle = bundle;
    previewing = version;
    previewSerial++;
    preview.put(bundle, draft: version == null);
  }

  /// 预览里看第 [n] 版（对话里的版本卡、预览左上的版本菜单）。为空回到最新的草稿。
  Future<void> showVersion(int? n) async {
    if (n == null) return refreshPreview();
    final p = await plan(version: n);
    files = await project.version(n);
    _show(p.bundle, version: n);
    notifyListeners();
  }

  /// 打开时：已有的项目先显示装上的那一版（或草稿）。
  Future<void> _load() async {
    _agent = await _jobs.agentOf?.call(projectName);
    final log = await project.chat();
    for (final e in log) {
      switch (e) {
        case TaskMessagesEntry(:final at, :final messages):
          _thread.restore([MessagesCommitted(at, messages)]);
        case TaskCompactedEntry(:final at, :final messages):
          _thread.restore([HistoryReplaced(at, messages)]);
        case PluginEntry():
          _thread.restore(pluginEvents([e]));
        case _:
          break;
      }
      if (e is! BuildRoundEntry) continue;
      for (final j in e.items) {
        final item = buildItemFromJson(j);
        if (item == null) continue;
        items.add(item);
        // 上一轮停在提问上：这句话是回答它的。
        if (item is BuildSaid) _thread.restore(_wordsOf(e.at, item));
      }
      todos = [for (final t in e.todos) WorkStep(t['text'] as String, t['status'] as String)];
      asked = switch (e.ask) {
        final a? => BuildAsked(a['question'] as String, (a['options'] as List).cast<String>()),
        null => null,
      };
    }
    // 存下的停在提问上、给模型的消息却没停在那里（那一轮存了一半）：不再当作在等回答。
    if (BuildSession.pendingAsk(_thread) == null) asked = null;
    files = await project.draft();
    versions = await project.versions();
    delivered = versions.lastOrNull?.number;
    final app = installed;
    if (app != null) {
      _pending = app.version != delivered;
      await _seed(app);
      if (app.bundlePath != null) _show((await loadMiniAppCode(app)).$2, version: app.version);
    } else if (versions.isNotEmpty) {
      _pending = true;
      unawaited(refreshPreview());
    }
    notifyListeners();
  }

  /// 改已有应用时，预览用一份它存的数据的拷贝，不碰原来的。
  Future<void> _seed(MiniAppManifest app) async {
    final caller = _ReadCaller(app);
    try {
      final keys = await _jobs.registry.call('store.keys', const {}, caller);
      for (final key in (keys as List<Object?>? ?? const []).whereType<String>()) {
        await sandbox.call('store.set', {
          'key': key,
          'value': await _jobs.registry.call('store.get', {'key': key}, caller),
        });
      }
    } on Object catch (e) {
      debugPrint('读应用数据失败：$e');
    }
  }

  /// 最近交付的那一版要添加时的样子：app.json、编译好的代码、声明。添加前给用户看权限用，
  /// 添加时直接用。
  Future<InstallPlan> plan({int? version}) async {
    version ??= delivered ?? (throw StateError('还没有可以添加的版本'));
    if (_plan case final p? when p.version == version) return p;
    final builder = await _ensure();
    // 装的是那一版存下的文件，不是草稿（交付后模型可能又改了草稿）。项目里的草稿不动。
    final saved = await project.version(version);
    final r = await builder.workspace.studio.compile(files: saved);
    if (r['ok'] != true || r['code'] is! String) throw StateError('第 $version 版编译没有通过');
    final code = r['code']! as String;
    final info = await _inspect(code);
    return _plan = InstallPlan(
      version: version,
      appJson: _json(saved['app.json'] ?? '{}'),
      bundle: code,
      declared: {
        ...?(info['declared'] as Map?)?.cast<String, Object?>(),
        'reads': [...scanReads(await _sdk(), appSources(saved))],
      },
      exports: (info['exports'] as Map?)?.cast<String, Object?>() ?? const {},
    );
  }

  InstallPlan? _plan;

  static Future<String> _sdk() async =>
      (jsonDecode(await rootBundle.loadString('assets/miniapp/sdk.json')) as Map)['rucgo.ts'] as String;

  /// 添加（新应用）或更新（已装上的）到 [plan]。
  Future<MiniAppManifest> install(InstallPlan plan) async {
    final id = installed?.id ?? UserApps.freeId(plan.appJson['id'] as String? ?? 'app', project: projectName);
    final app = await UserApps.install(
      id: id,
      project: projectName,
      version: plan.version,
      appJson: plan.appJson,
      bundle: plan.bundle,
      declared: plan.declared,
      exports: plan.exports,
    );
    _pending = false;
    unawaited(scheduleMiniAppTimer().catchError((Object e) => debugPrint('排定时任务失败：$e')));
    notifyListeners();
    return app;
  }

  /// 回到第 [n] 版：草稿换成那一版，装上的也换成那一版。下次说话时告诉模型。
  Future<MiniAppManifest> restore(int n) async {
    final builder = await _ensure();
    await project.restore(n);
    await builder.session.tools.reload();
    files = await project.draft();
    delivered = n;
    _thread.add(ModelNoteAdded(DateTime.now(), '用户把应用恢复到了第 $n 版，/app 里现在是那一版的文件。'));
    final app = await install(await plan(version: n));
    await refreshPreview();
    return app;
  }

  /// 不挂界面跑一遍，拿声明（every、短信、磁贴）与对外接口。
  Future<Map<String, Object?>> _inspect(String code) async {
    final host = await MiniAppHost.start(
      runtime: await rootBundle.loadString('assets/miniapp/runtime.js'),
      bundle: code,
      capabilities: StudioSandbox(_jobs.registry, appId: 'inspect').call,
      mount: false,
    );
    try {
      return await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
    } finally {
      host.dispose();
    }
  }

  static Map<String, Object?> _json(String text) {
    try {
      return (jsonDecode(text) as Map).cast<String, Object?>();
    } on Object {
      return const {};
    }
  }

  @override
  void dispose() {
    _stop?.complete();
    web
      ..removeListener(notifyListeners)
      ..dispose();
    preview.dispose();
    _builder?.dispose();
    super.dispose();
  }
}

/// 要添加的那一版。
class InstallPlan {
  const InstallPlan({
    required this.version,
    required this.appJson,
    required this.bundle,
    required this.declared,
    required this.exports,
  });

  final int version;
  final Map<String, Object?> appJson;
  final String bundle;

  /// 试跑收集的声明：every（分钟）、sms、tile、channels。
  final Map<String, Object?> declared;
  final Map<String, Object?> exports;

  DeclaredPermissions get permissions => DeclaredPermissions.of(appJson);
  bool get runsInBackground => declared['every'] is num;
}

/// 读已装应用的存储用的调用方（只用 store.keys、store.get）。
class _ReadCaller implements CapabilityCaller {
  _ReadCaller(this.app);
  final MiniAppManifest app;
  @override
  String get id => app.caller;
  @override
  String get name => app.name;
  @override
  Set<String> get scopes => const {'store'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}

/// 进行中与打开过的制作，按项目目录名。App 开着期间一直留着（Remi 的卡、再次打开制作页
/// 看到的是同一份）。
class BuildJobs {
  BuildJobs(this.registry, this.openBuilder, {this.modelNow, this.authorization, this.hookInput, this.pages, this.send, this.agentOf});

  /// 此刻设置里的模型，每说一句话取一次。为空一直用打开时的（测试）。
  final Future<BuildModel> Function(String project)? modelNow;

  /// 给上级发消息。为空不发（测试）。
  final Future<MessageReceipt?> Function(AgentMessage message)? send;

  /// 最近做 [project] 的 Agent。
  final Future<AgentRecord?> Function(String project)? agentOf;

  /// 在后台试画 App 页面用的那份状态，见 state/page_trial.dart。
  final ProviderContainer Function(Kernel kernel)? pages;

  /// 试跑 after / provide 用的真实数据（见 state/hook_inputs.dart）。为空时说没有数据。
  final Future<HookCase?> Function(String service)? hookInput;

  /// 每个制作一个授权关（网页上可能改东西的操作过它），接着已经说过的话。为空不拦（测试）。
  final Future<AuthSession> Function(CheckRecord record)? authorization;

  final CapabilityRegistry registry;

  /// 为 [project] 开一个制作会话（模型、命令环境、类型检查）。[appId] 是试跑时的调用方编号。
  /// [thread] 是它的对话。
  final Future<AppBuilder> Function(AppProject project, String appId, AgentThread thread) openBuilder;

  final _jobs = <String, BuildJob>{};

  /// 任一个制作有了变化（通知栏的进行中通知看它）。
  void Function(BuildJob job)? onJobChanged;

  BuildJob _watch(BuildJob job) {
    job.addListener(() => onJobChanged?.call(job));
    return job;
  }

  BuildJob? find(String project) => _jobs[project];

  Iterable<BuildJob> get all => _jobs.values;

  /// 新做一个应用。
  Future<BuildJob> create({String? hint}) async {
    final name = UserApps.newProjectName();
    final job = _watch(BuildJob._(this, name, await UserApps.project(name), hint: hint));
    _jobs[name] = job;
    return job;
  }

  /// 打开一个项目（改已有应用、从 Remi 的卡回到制作页）。
  Future<BuildJob> open(String project, {String? hint}) async {
    if (_jobs[project] case final job?) return job;
    final job = _watch(BuildJob._(this, project, await UserApps.project(project), hint: hint));
    _jobs[project] = job;
    await job._load();
    return job;
  }

  /// 应用删掉了：丢下它的制作。
  void forget(String project) => _jobs.remove(project)?.dispose();
}

/// Remi 的 build_app 用：开一个制作（新的，或已装应用的），把要求发出去，不等它做完。
class JobsStarter implements AppBuildStarter {
  JobsStarter(this.jobs, {MiniAppManifest? Function(String id)? find}) : _find = find ?? UserApps.byId;

  final BuildJobs jobs;
  final MiniAppManifest? Function(String id) _find;

  @override
  Future<String> start({required String request, required String name, List<UserWords> words = const []}) async {
    final job = await jobs.create(hint: name);
    unawaited(job.send(request, words: words));
    return job.projectName;
  }

  @override
  Future<({String project, String name})> edit({
    required String app,
    required String request,
    List<UserWords> words = const [],
  }) async {
    final installed = _find(app);
    final project = installed?.project ?? (throw ToolArgumentError('没有装着的应用「$app」：app 填 /apps 下的文件夹名'));
    final job = await jobs.open(project);
    // 正在做的那段不打断：要求发不进去，让用户在制作页里接着说。
    if (job.running) {
      throw ToolUnavailable('「${installed!.name}」正在制作中，请用户打开制作页接着说');
    }
    unawaited(job.send(request, words: words));
    return (project: project, name: installed!.name);
  }
}

/// 给用户看的错误文字：自己抛的 [StateError]（如没填 API Key）只取说明，不带「Bad state:」。
String buildErrorText(Object error) => switch (error) {
  StateError(:final message) => message,
  _ when isOffline(error) => '无法连接，请检查网络后重试',
  _ when isConnectionDropped(error) => '连接中断，请重试',
  _ => '$error',
};

final buildJobsProvider = Provider<BuildJobs>((ref) {
  Future<BuildModel> modelNow(String project) async {
    final llm = (await ref.read(assistantConfigProvider.future)).llm;
    if (llm.apiKey.trim().isEmpty) throw StateError('请先在「设置 › 模型」里填写模型服务的 API Key');
    return (
      model: ref.read(chatModelFactoryProvider)(llm.forUse(ModelUseKind.build, project)),
      window: () => ref.read(modelWindowsProvider).of(llm),
      withReasoning: llm.echoesReasoning,
      images: ref.read(imageInputStoreProvider).support(llm),
    );
  }

  final jobs = BuildJobs(ref.watch(capabilityRegistryProvider), modelNow: modelNow, (project, appId, thread) async {
    final now = await modelNow(project.id);
    return AppBuilder.open(
      thread: thread,
      kernel: ref.read(pluginKernelProvider),
      assets: rootBundle,
      project: project,
      registry: ref.read(capabilityRegistryProvider),
      model: now.model,
      appId: appId,
      apps: {for (final app in allMiniApps) app.id: await miniAppExports(app)},
      sources: [for (final m in await UserApps.sourceMounts()) if (m.at != '/apps/$appId') m],
      window: now.window,
      withReasoning: now.withReasoning,
      images: now.images,
    );
  }, hookInput: (service) => realHookInput(ref.container, service), pages: (kernel) => pageTrialContainer(ref.container, kernel), send: (message) => ref.read(agentsProvider).send(message), agentOf: (project) => ref.read(agentsProvider).latest(buildKind, project), authorization: (record) async {
    final llm = (await ref.read(assistantConfigProvider.future)).llm.forUse(ModelUseKind.build);
    return AuthSession(
      store: ProviderAuthStore(ref),
      scene: CheckScene.builder,
      record: record,
      connect: (model) => ref.read(checkModelFactoryProvider)(
        model == null ? llm : llm.withModel(model),
      ),
      defaultModel: () => llm.model.trim(),
      now: ref.read(assistantClockProvider),
      log: ref.read(authLogProvider),
    );
  });
  return jobs;
});
