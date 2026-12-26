/// 单独办事的 Agent 办一次的途中怎么收发消息：上级发来的排在这里等它下一步取走，它发出的先扣着，
/// 知道是途中的还是最后的结论再送。
library;

import 'dart:async';

import '../plugins/agent_services.dart';
import '../plugins/kernel.dart';
import 'agent_run.dart';
import 'agents.dart';
import 'prompt.dart' show askInAnswer, askWithTool;
import 'tasks/task.dart' show UserWords;
import 'tool.dart';
import 'tools/message_agent.dart';
import 'system_reminder.dart';

/// 发给上级的一条，与随它交出的文件（自己工作区里的路径）。
typedef ToldMessage = ({String text, List<String> files});

class AgentLine implements AgentOutbox {
  AgentLine({required this.since, required this.onUpdate, this.bookkeeping = const {}});

  final DateTime since;

  /// 途中发的一条，[nth] 从 1 数。
  final void Function(ToldMessage message, int nth) onUpdate;

  /// 只记自己的事、不算接着办的工具：发完消息再调它们，那条消息仍是最后的结论。
  final Set<String> bookkeeping;

  /// 途中已经送出的几条。
  int get updates => _updates;
  var _updates = 0;

  /// 交给过上级的文件，按交的先后，路径是模型写的那样。
  final handed = <String>{};

  final _inbox = <_Incoming>[];
  final _taken = <_Incoming>[];
  final _held = <ToldMessage>[];
  var _closed = false;
  var _reminded = false;

  /// 上级送来一条，[onSeen] 见 [RunningAgent.deliver]。返回办到了没有：没看到就停下了、看到以后没有办完
  /// 的为假，要另外再办一次。
  Future<bool> offer(AgentMessage message, {required void Function() onSeen}) {
    if (_closed) return Future.value(false);
    final incoming = _Incoming(message, onSeen);
    _inbox.add(incoming);
    return incoming.handled.future;
  }

  /// 取走还没看的。存进记录以后调 [stored]。
  List<AgentMessage> take() {
    final messages = [for (final m in _inbox) m.message];
    _taken.addAll(_inbox);
    _inbox.clear();
    return messages;
  }

  /// 取走的都存进记录了。
  void stored() {
    for (final m in _taken) {
      m.seen();
    }
  }

  @override
  Future<String> send(String to, String message, {UserWords? words, List<HandedFile> files = const []}) async {
    if (to != AgentAddress.main) throw const ToolArgumentError('目前只能发给 main');
    handed.addAll([for (final f in files) f.path]);
    _held.add((text: message, files: [for (final f in files) f.path]));
    return '已发给 main。';
  }

  /// 开始调一个工具：前面发的都是途中的，送出去。
  void onStep(String tool) {
    if (tool == messageAgentName || bookkeeping.contains(tool)) return;
    flush();
  }

  void _flush(int n) {
    for (final m in _held.take(n)) {
      onUpdate(m, ++_updates);
    }
    _held.removeRange(0, n);
  }

  /// 停下时最后发的那一条；更早的照途中的送。
  ToldMessage? last() {
    if (_held.isEmpty) return null;
    _flush(_held.length - 1);
    return _held.removeLast();
  }

  /// 还要接着办：扣着的都照途中的送。
  void flush() => _flush(_held.length);

  /// 还有没看到的。
  bool get waiting => _inbox.isNotEmpty;

  /// 写了 [text] 就要停下，却没有发出去：提醒一次。
  bool remind(String text) {
    if (_reminded || _held.isNotEmpty || text.trim().isEmpty) return false;
    return _reminded = true;
  }

  /// 这一次停下了。[ok] 是看到的都办了；[dropped] 是用户叫停的，还没看到的也不用再办。
  void close({required bool ok, bool dropped = false}) {
    _closed = true;
    for (final m in _taken) {
      m.handled.complete(ok);
    }
    for (final m in _inbox) {
      if (dropped) m.seen();
      m.handled.complete(dropped);
    }
    _taken.clear();
    _inbox.clear();
  }
}

class _Incoming {
  _Incoming(this.message, this._onSeen);

  final AgentMessage message;
  final void Function() _onSeen;
  final handled = Completer<bool>();
  var _seen = false;

  void seen() {
    if (_seen) return;
    _seen = true;
    _onSeen();
  }
}

final _unsent = systemReminder('你刚才写的内容没有发给主对话。需要告诉用户的，用 message_agent 发给 main；不需要的，直接停下，不用再写。');

/// 所有有上级的 Agent 共用的一段系统提示，结果写在消息里。
const agentSection = PromptSection('agent', '$_agentOpening$_inMessage$_agentRest');

/// 结果留着、以后还要改的用这一段：写成文件交出去，消息里只说结论。
const keptAgentSection = PromptSection('agent', '$_agentOpening$_inFile$_agentRest');

const _agentOpening = '''
<agent>
你在后台单独办理一件事。用户在主对话里，由 Remi 和用户交谈。主对话只能收到你用 message_agent 发给 main 的消息，看不到你直接写的回答。
- 以用户原话为准，Remi 的说明只作补充。
''';

const _inMessage = '''
- 办完或没有办成时，把完整的结果发给 main，然后停下，不用再写一遍。先写结论，再写依据和细节；没有办成的说明原因。做好的文件填在 files 中。
- 用户没有要文件时，不另外做文件，结果写在消息里就够了。
- 几句话说不完的，第一行单独写标题并加粗，可以用小标题、列表和表格。App 会收成一张卡片，用户点开阅读。
''';

const _inFile = '''
- 几句话能说完的结果，直接发给 main，然后停下。
- 说不完的，写成一份 Markdown 文件，第一行用 # 写标题，填在 files 中发给 main，然后停下。用户会在这件事的页面上直接阅读它，主对话中也有卡片。消息里用一两句话说结论，不重复全文，也不写文件路径。
- 需要修改时，用 edit 改原来那份，其余保持原样，不另写一份。交过的文件，用户看到的会跟着变，不用再填在 files 中。改好后发消息说明改了什么。
- 没有办成的，说明原因。用户没有要 Word、表格等其他格式时，不另外做。
''';

const _agentRest = '''
- 办理途中，只在要换做法或用户需要早点知道时发，发完继续办理。
- 需要用户决定时用 ask_user。
- 没有需要告诉用户的内容时，直接结束。
</agent>

''';

/// 只有当面回答用户时才用得上的几段，有上级的不带。来源标注留着：结果用户会直接读。
const _spoken = {'chat_first', 'components', 'style', 'suggestions', 'style_end'};

/// 有上级的 Agent 都装它：说明处境的那段提示、发消息的工具。前台后台装的一样，系统提示才一字不差；
/// [line] 只有后台正在办的那份有。
class AgentReportsPlugin extends Plugin {
  AgentReportsPlugin(this.line, {this.keeps = false});

  final AgentLine? line;

  /// 结果写成文件，留着以后改（见 `tasks/task_result.dart`）。
  final bool keeps;

  @override
  String get id => 'remi.agent.reports';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    scope
      ..contribute(agentTools, (_) => const [MessageAgentTool()], order: ToolOrder.conversation)
      ..after(
        agentPromptSession,
        (parts, _) => parts
            .without(_spoken)
            .rewrite('actions', (text) => text.replaceFirst(askInAnswer, askWithTool))
            .insertAfter('role', keeps ? keptAgentSection : agentSection),
      );
    final line = this.line;
    if (line == null) return;
    scope.intercept(agentNext, (check, next) async {
      final decision = await next(check);
      return switch ((check, decision)) {
        (Answered(:final text), Proceed()) when line.remind(text) => KeepGoing(_unsent),
        _ => decision,
      };
    });
  }
}
