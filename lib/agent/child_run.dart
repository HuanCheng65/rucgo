/// 单独办事的 Agent 办一次的途中，与主对话怎么收发消息：主对话发来的排在这里等它下一步取走，它发出的
/// 先扣着，知道是途中的还是最后的结论再送。
library;

import 'dart:async';

import '../plugins/agent_services.dart' show ToolOrder, agentTools;
import '../plugins/kernel.dart';
import 'agent_run.dart';
import 'children.dart';
import 'tools/send_message.dart' show TellMainTool, sendMessageName;

/// 它发给主对话的一条。[options] 不为空的是停下来问用户的。
typedef ToMainMessage = ({String text, List<String>? options});

class ChildRun implements ToMain {
  ChildRun({required this.since, required this.onUpdate, this.bookkeeping = const {}});

  final DateTime since;

  /// 途中发的一条，[nth] 从 1 数。
  final void Function(String text, int nth) onUpdate;

  /// 只记自己的事、不算接着办的工具：发完消息再调它们，那条消息仍是最后的结论。
  final Set<String> bookkeeping;

  /// 最近在做的一步，写给模型看的。
  String? step;

  /// 途中已经送给主对话的几条。
  int get updates => _updates;
  var _updates = 0;

  final _inbox = <_Incoming>[];
  final _taken = <_Incoming>[];
  final _held = <ToMainMessage>[];
  var _closed = false;
  var _reminded = false;

  /// 主对话送来一条，[onSeen] 见 [ChildAgent.deliver]。返回办到了没有：没看到就停下了、看到以后没有办完
  /// 的为假，要另外再办一次。
  Future<bool> offer(MainMessage message, {required void Function() onSeen}) {
    if (_closed) return Future.value(false);
    final incoming = _Incoming(message, onSeen);
    _inbox.add(incoming);
    return incoming.handled.future;
  }

  /// 取走还没看的。存进记录以后调 [stored]。
  List<MainMessage> take() {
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
  void send(String message, {List<String>? options}) => _held.add((text: message, options: options));

  /// 开始调一个工具：前面发的都是途中的，送出去。
  void onStep(String tool) {
    if (tool == sendMessageName || bookkeeping.contains(tool)) return;
    flush();
  }

  void _flush(int n) {
    for (final m in _held.take(n)) {
      onUpdate(m.text, ++_updates);
    }
    _held.removeRange(0, n);
  }

  /// 停下时最后发的那一条；更早的照途中的送。
  ToMainMessage? last() {
    if (_held.isEmpty) return null;
    _flush(_held.length - 1);
    return _held.removeLast();
  }

  /// 还要接着办：扣着的都照途中的送。
  void flush() => _flush(_held.length);

  /// 还有没看到的。
  bool get waiting => _inbox.isNotEmpty;

  /// 写了 [text] 就要停下，却没有发给主对话：提醒一次。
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

  final MainMessage message;
  final void Function() _onSeen;
  final handled = Completer<bool>();
  var _seen = false;

  void seen() {
    if (_seen) return;
    _seen = true;
    _onSeen();
  }
}

const _unsent = '（应用提示，不是用户说的）你刚才写的内容，主 Remi 和用户都看不到。需要告诉用户的，用 send_message 发出；不需要的，直接停下，不用再写。';

/// 给主对话发消息的工具。前台后台都装，系统提示才一样；[run] 只有后台正在办的那份有。
class TellMainPlugin extends Plugin {
  TellMainPlugin([this.run]);

  final ChildRun? run;

  @override
  String get id => 'remi.tell_main';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    scope.contribute(agentTools, (_) => const [TellMainTool.task()], order: ToolOrder.conversation);
    final run = this.run;
    if (run == null) return;
    scope.intercept(agentNext, (check, next) async {
      final decision = await next(check);
      return switch ((check, decision)) {
        (Answered(:final text), Proceed()) when run.remind(text) => const KeepGoing(_unsent),
        _ => decision,
      };
    });
  }
}
