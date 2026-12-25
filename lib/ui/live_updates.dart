/// 把写应用的制作、单独办的事与 Remi 的回答接到通知栏的进行中通知上（见 lib/agent/live_status.dart）。
/// 外壳起来时开、关掉时停。
library;

import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/live_status.dart';
import '../l10n/l10n.dart';
import '../miniapp/builder/build_job.dart';
import '../reminders/reminder_plan.dart';
import '../state/assistant.dart';
import '../state/tasks.dart';
import 'assistant/answer_markdown.dart' show plainAnswer;
import 'assistant/assistant_labels.dart';

final liveChannelProvider = Provider<LiveChannel>((ref) => PlatformLive(), name: 'liveChannel');

/// 一个制作此刻该是什么样子；没在跑也没在等回答时为空。
/// 浏览器开着时在看的网站，通知里写一句，免得用户不知道它在后台开着网页。
String? webHost(BuildJob job) {
  if (!job.web.isOpen) return null;
  final url = job.web.at?.url;
  if (url == null) return null;
  final host = Uri.tryParse(url)?.host ?? '';
  return host.isEmpty ? null : host;
}

LiveNote? buildWorkingNote(BuildJob job, int key) {
  final target = OpenBuild(job.projectName);
  final todos = job.todos;
  final done = todos.where((t) => t.done).length;
  if (job.running && job.confirming != null) {
    return LiveNote(
      key: key,
      title: job.confirming!.action.web ? '「${job.name}」需要你确认网页操作' : '「${job.name}」需要你确认一步操作',
      text: job.confirming!.action.title,
      target: target,
      chip: '待确认',
      segments: todos.length,
      done: done,
      paused: true,
      alert: true,
    );
  }
  if (job.running) {
    final retry = switch (job.items.lastOrNull) {
      BuildNote(:final retry, :final text) when retry => text,
      _ => null,
    };
    final active = todos.where((t) => t.active).firstOrNull ?? todos.where((t) => !t.done).firstOrNull;
    final step = job.items.whereType<BuildStep>().lastOrNull;
    final doing = retry ?? active?.text ?? (step != null && step.result == null ? step.title : '正在制作');
    final text = switch (webHost(job)) {
      final host? => '$doing · 浏览 $host',
      null => doing,
    };
    return LiveNote(
      key: key,
      title: '正在制作「${job.name}」',
      text: text,
      target: target,
      chip: todos.isEmpty ? '制作中' : '$done/${todos.length}',
      segments: todos.length,
      done: done,
      indeterminate: todos.isEmpty,
      paused: retry != null,
      actions: const [LiveButton('stop', '停止')],
    );
  }
  if (job.telling && job.asked == null) return _tellingNote(key, '正在制作「${job.name}」', target);
  if (job.asked case final asked?) {
    final options = asked.options;
    // 通知最多三个按钮：选项多于三个时放前两个，第三个「其他」打开 App。
    final shown = options.length <= 3 ? options : options.take(2).toList();
    return LiveNote(
      key: key,
      title: '「${job.name}」需要你回答',
      text: asked.question,
      target: target,
      chip: '待回答',
      segments: todos.length,
      done: done,
      paused: true,
      alert: true,
      actions: [
        for (final (i, o) in shown.indexed) LiveButton('answer:$i', o),
        if (shown.length < 3) const LiveButton('other', '其他', open: true),
      ],
    );
  }
  return null;
}

/// 制作停下时换上的那条普通通知：做完了、没做完。用户自己停的不发。
LiveNote? buildResultNote(BuildJob job, int key) {
  if (job.error case final e?) {
    return LiveNote(
      key: key,
      title: '「${job.name}」未完成',
      text: e,
      target: OpenBuild(job.projectName),
      ongoing: false,
      alert: true,
      actions: const [LiveButton('retry', '重试'), LiveButton('open', '打开', open: true)],
    );
  }
  if (job.phase == BuildPhase.ready) {
    final said = job.items.whereType<BuildReply>().lastOrNull?.text.toString().trim() ?? '';
    return LiveNote(
      key: key,
      title: '「${job.name}」已完成',
      text: said.isEmpty ? '可以预览和添加了' : plainAnswer(said),
      target: OpenBuild(job.projectName),
      ongoing: false,
      alert: true,
      actions: [
        LiveButton('preview', '预览', open: true),
        LiveButton('add', job.installed == null ? '添加' : '更新', open: true),
      ],
    );
  }
  return null;
}

/// 做完了，结果还没告诉用户：这时也要连着网。
LiveNote _tellingNote(int key, String title, ReminderTarget target) => LiveNote(
      key: key,
      title: title,
      text: '正在整理结果',
      target: target,
      chip: '整理中',
      indeterminate: true,
    );

/// 主对话交代、单独办的一件事此刻的样子。[running] 为空是办完了，正在告诉用户。
LiveNote spawnedNote(String name, RunningTask? running, int key, L10n l10n) {
  final title = '正在办理「$name」';
  if (running == null) return _tellingNote(key, title, const OpenRemi());
  final step = running.reply?.steps.where((s) => s.run == null).lastOrNull;
  return LiveNote(
    key: key,
    title: title,
    text: step == null ? '正在思考' : stepDone(l10n, step.topic),
    target: const OpenRemi(),
    chip: '办理中',
    indeterminate: true,
    actions: const [LiveButton('stop', '停止')],
  );
}

/// Remi 这一问此刻的样子。
LiveNote remiWorkingNote(ChatState state, L10n l10n) {
  final last = state.turns.lastOrNull;
  var text = '正在思考';
  if (last is ReplyTurn) {
    final step = last.steps.where((s) => s.run == null).lastOrNull;
    if (step != null) text = stepDone(l10n, step.topic);
  }
  return LiveNote(
    key: remiKey,
    title: 'Remi 正在回答',
    text: text,
    target: const OpenRemi(),
    chip: 'Remi',
    indeterminate: true,
    actions: const [LiveButton('stop', '停止')],
  );
}

LiveNote? remiResultNote(ChatState state) {
  final last = state.turns.lastOrNull;
  if (last is! ReplyTurn) return null;
  return switch (last.status) {
    ReplyStatus.done when last.ask != null && !last.ask!.answered => LiveNote(
        key: remiKey,
        title: 'Remi 需要你回答',
        text: last.ask!.question,
        target: const OpenRemi(),
        ongoing: false,
        alert: true,
      ),
    ReplyStatus.done => LiveNote(
        key: remiKey,
        title: 'Remi 已回答',
        text: _plain(last.answer.isEmpty ? last.reaction ?? '' : last.answer),
        target: const OpenRemi(),
        ongoing: false,
        alert: true,
      ),
    ReplyStatus.failed => const LiveNote(
        key: remiKey,
        title: 'Remi 没能回答',
        text: '打开查看原因',
        target: OpenRemi(),
        ongoing: false,
        alert: true,
      ),
    _ => null,
  };
}

/// 回答正文去掉组件标签与 Markdown 记号，取头一段。
String _plain(String text) {
  final s = text
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll(RegExp(r'[*_`#>]+'), '')
      .replaceAll(RegExp(r'\[([^\]]*)\]\([^)]*\)'), r'$1')
      .trim();
  final line = s.split(RegExp(r'\n\s*\n')).first.trim();
  return line.length > 120 ? '${line.substring(0, 119)}…' : line;
}

const remiKey = 1;

/// 盯着制作、单独办的事与 Remi，发、改、撤通知；处理通知上不打开 App 的按钮。
class LiveUpdates {
  LiveUpdates._(this._ref, this._channel);

  final WidgetRef _ref;
  final LiveChannel _channel;
  final _slots = <String, (LiveSlot, BuildJob)>{};

  /// 单独办的事，按任务编号。
  final _spawned = <String, ({LiveSlot slot, String name})>{};
  final _watched = <RunningTask>{};
  var _nextKey = 10;
  late final LiveSlot _remi = LiveSlot(_channel, remiKey);
  StreamSubscription<(int, String)>? _actions;
  ProviderSubscription<ChatState>? _chat;
  BuildJobs? _jobs;
  RunningTasks? _tasks;

  static LiveUpdates start(WidgetRef ref) {
    final live = LiveUpdates._(ref, ref.read(liveChannelProvider));
    final BuildJobs jobs = ref.read(buildJobsProvider);
    live._jobs = jobs;
    jobs.onJobChanged = live._onJob;
    final RunningTasks tasks = ref.read(runningTasksProvider);
    live._tasks = tasks..addListener(live._onTasks);
    live._actions = live._channel.actions.listen(live._onAction);
    live._chat = ref.listenManual(assistantChatProvider, (_, next) => live._onChat(next));
    return live;
  }

  void _onJob(BuildJob job) {
    final (slot, _) = _slots[job.projectName] ??= (LiveSlot(_channel, _nextKey++), job);
    if (buildWorkingNote(job, slot.key) case final note?) {
      slot.working(note);
    } else {
      slot.finished(buildResultNote(job, slot.key));
    }
  }

  void _onTasks() {
    final tasks = _tasks!;
    _watched.removeWhere((r) => tasks.find(r.task.id) != r);
    for (final id in tasks.handling) {
      final running = tasks.find(id);
      if (running != null && running.task.spawned) {
        _spawned[id] ??= (slot: LiveSlot(_channel, _nextKey++), name: running.task.name);
        if (_watched.add(running)) running.addListener(_onTasks);
      }
      if (_spawned[id] case (:final slot, :final name)?) {
        slot.working(spawnedNote(name, running, slot.key, lookupL10n(const Locale('zh'))));
      }
    }
    // 结果的那条通知由办它的一方发。
    for (final id in [..._spawned.keys.where((id) => !tasks.handling.contains(id))]) {
      _spawned.remove(id)!.slot
        ..finished()
        ..dispose();
    }
  }

  void _onChat(ChatState state) {
    if (state.busy) {
      _remi.working(remiWorkingNote(state, lookupL10n(const Locale('zh'))));
    } else {
      _remi.finished(remiResultNote(state));
    }
  }

  void _onAction((int, String) event) {
    final (key, action) = event;
    if (key == remiKey) {
      if (action == 'stop') _ref.read(assistantChatProvider.notifier).stop();
      return;
    }
    if (_spawned.entries.where((e) => e.value.slot.key == key).firstOrNull case final spawned?) {
      if (action == 'stop') _tasks!.find(spawned.key)?.stop();
      return;
    }
    final job = _slots.values.where((e) => e.$1.key == key).firstOrNull?.$2;
    if (job == null) return;
    switch (action) {
      case 'stop':
        job.stop();
      case 'retry':
        unawaited(job.send('继续'));
      case final a when a.startsWith('answer:'):
        final i = int.tryParse(a.substring(7));
        final options = job.asked?.options ?? const [];
        if (i != null && i < options.length) unawaited(job.send(options[i]));
    }
  }

  void stop() {
    if (_jobs?.onJobChanged == _onJob) _jobs?.onJobChanged = null;
    unawaited(_actions?.cancel());
    _chat?.close();
    _tasks?.removeListener(_onTasks);
    for (final running in _watched) {
      running.removeListener(_onTasks);
    }
    for (final (:slot, name: _) in _spawned.values) {
      slot.dispose();
    }
    for (final (slot, _) in _slots.values) {
      slot.dispose();
    }
    _remi.dispose();
  }
}
