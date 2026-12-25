/// 自动任务这一侧：哪些到点了（[TaskRunner.look]）、怎么办一次（[TaskRunner.execute]）、一直没办成
/// 怎么收场（[TaskRunner.giveUp]）。什么时候叫、失败了再试由 `state/due.dart` 统一管。
///
/// 照原话的，看今日额度，在这个任务自己的对话里起后台 Remi（[TaskEnv.runAgent]），它自己查、判断、
/// 办理，每一步照常过授权关；只发提醒的，提前把通知排给系统，不调模型。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;

import '../long_answer.dart';
import '../sse.dart' show LlmError;
import '../../events/event_log.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart' show SessionExpired, isOffline;
import '../agents.dart' show AgentMessage, AgentRecord, ChildOutcome, MessageReceipt;
import '../tools/format.dart';
import '../views.dart' show ViewItem;
import 'task.dart';
import 'task_chat.dart' show laterWords;
import 'task_log.dart';
import 'task_result.dart' show spokenNote;
import 'task_store.dart';

/// 一条要发的通知。[at] 不为空时排到那一刻（上课期间推迟到下课）。
class TaskNotice {
  const TaskNotice({required this.task, required this.title, required this.body, this.at, this.id, this.undoable = false, this.inChat = false, this.waited = false});

  final AgentTask task;

  /// 通知编号：相对课表的各次各占一个（见 [TaskRunner.classNoticeBase]）；为空是这个任务
  /// 那一个（新的盖掉旧的）。
  final int? id;
  final String title;
  final String body;
  final DateTime? at;

  /// 这一次约下了能撤销的：通知上多一个「撤销」（打开任务对话，在卡片上撤）。
  final bool undoable;

  /// 主对话里也说了：点开到主对话，不去任务对话。
  final bool inChat;

  /// 用户刚在 App 里说了一句、正等着的：App 开着时不用通知。
  final bool waited;
}

/// 用户在待确认卡片上按下「办理」的那一步。
typedef PressedStep = ({String tool, String intent});

/// 每日后台模型调用的额度：一次唤醒算一次。
abstract interface class TaskBudget {
  /// 今天还能调。
  Future<bool> available(DateTime now);

  /// 记一次。
  Future<void> spend(DateTime now);

  /// 今天额度用完的事已经通知过。
  Future<bool> noticed(DateTime now);

  Future<void> markNoticed(DateTime now);
}

/// 后台 Remi 跑完一次交回来的：写给用户的话、过程行的几步、放出的卡。
class TaskRunResult {
  const TaskRunResult({
    required this.text,
    required this.steps,
    required this.cards,
    required this.acted,
    this.options,
    this.message,
    this.updates = 0,
    this.heard = const [],
    this.written = '',
    this.sources = const {},
    this.work = const [],
    this.calls = 0,
    this.took,
    this.files = const [],
    this.given = const [],
    this.stopped = false,
    this.result,
  });

  /// 直接写的话；什么都没说为空串。
  final String text;

  /// 交给用户的结果（[message]，没有的是 [text]）原文，来源标注还在；标注到的来源在 [sources]。
  final String written;
  final Map<String, ViewItem> sources;

  /// 过程行的几步，同类的并成一行；没通过核对的那步带着原因。
  final List<({String text, String? denied})> steps;

  /// 见 [TaskRunEntry.work]。
  final List<WorkRecord> work;

  /// 一共做了几步，用了多久。
  final int calls;
  final Duration? took;

  final List<TaskCardRecord> cards;

  /// 办成了几步。
  final int acted;

  /// 停在提问上时给出的选项，没有选项是空的；没在问为空。
  final List<String>? options;

  /// 停下时最后发给上级的那一条，或停下来问的问题；没有发的、没有上级的为空。
  final String? message;

  /// 途中已经送给主对话的几条。
  final int updates;

  /// 途中用户又说的几句。
  final List<UserWords> heard;

  /// 随 [message] 交给用户的、这一次收到的文件，工作区里的路径。
  final List<String> files;
  final List<String> given;

  /// 用户叫停的。
  final bool stopped;

  /// 这一次改过的结果全文，来源标注还在；没有改为空。
  final String? result;

  /// 要用户处理的几张（待确认、要补的申请表）。
  int get pending => cards.where((c) => c is ConfirmRecord || c is ApplicationRecord).length;
}

/// 跑任务要的东西。
class TaskEnv {
  TaskEnv({
    required this.store,
    required this.runAgent,
    required this.notify,
    required this.budget,
    required this.now,
    required this.l10n,
    required this.classEnd,
    required this.quietInClass,
    required this.classes,
    required this.pendingNotices,
    required this.cancelNotice,
    this.events,
    this.tellAgent,
    this.report,
    this.start,
    this.agentOf,
    this.onSettled,
    List<Future<void>>? telling,
  }) : telling = telling ?? [];

  final TaskStore store;

  /// 事件记录：等事件的任务从这里读新记录（见 [TaskRunner.runEvents]）。为空就不跑这类任务。
  final EventLog? events;

  /// 在任务自己的对话里跑一次后台 Remi：发 [block]（`<task_run>`），消息与办成的步骤由它
  /// 随跑随记进任务记录。模型服务出错抛出。
  final Future<TaskRunResult> Function(AgentTask task, String block) runAgent;

  /// 同上，但由主对话的一条消息引起，其中用户的原话核对授权时算用户说过的。[pressed] 是待确认卡片上按下的
  /// 那一步。
  final Future<TaskRunResult> Function(AgentTask task, String block, AgentMessage message, PressedStep? pressed)? tellAgent;

  /// 每次唤醒启动一个新的 Agent，定下它的上级。为空是没有上级（测试）。
  final Future<AgentRecord> Function(AgentTask task)? start;

  /// 最近办这个任务的 Agent。
  final Future<AgentRecord?> Function(AgentTask task)? agentOf;

  /// 主对话让办的一次记完了。
  final void Function(String id, TaskRunEnd end)? onSettled;

  /// 正在告诉用户的。主对话可能要等正在答的那一问答完：不占着队列，这一遍结束前等完。
  final List<Future<void>> telling;

  /// 这一次的结果发给上级，上级看过以后返回；没有上级、上级不收的为空，直接通知用户。
  /// [result] 是这一次交来或改过的结果全文，有几份时是排在最前的，没有为空。
  final Future<MessageReceipt?> Function(AgentTask task, TaskRunEntry entry, ChildOutcome outcome, {String? result})? report;
  final Future<void> Function(TaskNotice notice) notify;
  final TaskBudget budget;
  final DateTime Function() now;
  final L10n l10n;

  /// [at] 这一刻在上课的话，那节课几点下课；不在上课为空。上课那一刻不算在课上。
  final Future<DateTime?> Function(DateTime at) classEnd;

  /// 上课期间不通知。
  final bool Function() quietInClass;

  /// 缓存的课表（今天到下周日，已换上调课、补上漏的课）；还没取到为空。不为这个去取数。
  final Future<List<ClassSession>?> Function() classes;

  /// 排着的通知编号，相对课表的各次挑编号时避开。
  final Future<List<int>> Function() pendingNotices;
  final Future<void> Function(int id) cancelNotice;
}

/// 到点了的一次：本该什么时候，叫醒它的新记录（等事件的才有）。
class TaskDue {
  const TaskDue(this.task, this.at, {this.events = const []});

  final AgentTask task;
  final DateTime at;
  final List<AppEvent> events;
}

class TaskRunner {
  TaskRunner(this.env);

  final TaskEnv env;

  /// 一个接一个地跑：打开 App 时的那遍与后台的那遍、闹钟的那遍可能挨在一起。
  static Future<void> _tail = Future.value();

  /// 每个界面测试的假时钟各管各的：上一个测试留下的队尾在这一个里等不回来。
  @visibleForTesting
  static void resetQueue() => _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() job) async {
    final result = _tail.then((_) => job());
    _tail = result.then((_) {}, onError: (Object _) {});
    try {
      return await result;
    } finally {
      await Future.wait(env.telling);
    }
  }

  /// 看一遍全部任务：过了结束时刻的结束，只提醒的排好通知，照原话办的挑出到点了的和以后的各次。
  /// 不调模型。
  Future<({List<TaskDue> due, List<TaskDue> later})> look() => _serial(() async {
        final due = <TaskDue>[];
        final later = <TaskDue>[];
        final sessions = await env.classes();
        for (final listed in await env.store.all()) {
          final task = await _tidy(listed.id, sessions);
          if (task == null) continue;
          final now = env.now();
          final at = _due(task, sessions);
          if (at != null && !at.isAfter(now)) {
            due.add(TaskDue(task, at));
            continue;
          }
          if (await _arrived(task) case final found when found.isNotEmpty) {
            due.add(TaskDue(task, found.first.foundAt, events: found));
            continue;
          }
          if (at != null && !(task.until?.isBefore(at) ?? false)) later.add(TaskDue(task, at));
        }
        return (due: due, later: later);
      });

  /// 课表更新了：只提醒的、相对课表的重排各次通知。
  Future<void> planClasses() => _serial(() async {
        final sessions = await env.classes();
        for (final task in await env.store.all()) {
          if (task.active && task.isReminder && task.wakes.any((w) => w is ClassWake)) await _tidy(task.id, sessions, replan: true);
        }
      });

  /// 通知开关或「上课期间不通知」变了：已交给系统的提醒按现在的设置重排。相对课表的
  /// 同 [planClasses]；固定钟点的，排到的那一刻还没到的重新交一次（关着时那一次没交
  /// 出去，或被撤掉了）。
  Future<void> planNotices() => _serial(() async {
        final now = env.now();
        for (final task in await env.store.all()) {
          if (!task.active || !task.isReminder) continue;
          if (task.wakes.any((w) => w is ClassWake)) await _tidy(task.id, null, replan: true);
          if (task.scheduled case final at? when at.isAfter(now)) await _notifyTimed(task, at);
        }
      });

  /// 相对课表的通知编号段：300 万起的 100 万个，与提醒各段、任务各自那一个（200 万段）
  /// 分开。
  static const classNoticeBase = 3000000;
  static const classNoticeRange = 1000000;

  /// [after] 之后最早的一次唤醒；相对课表的要课表，[sessions] 为空时跳过它们。
  static DateTime? nextWake(List<TaskWake> wakes, DateTime after, List<ClassSession>? sessions) {
    DateTime? earliest;
    for (final w in wakes) {
      final t = switch (w) {
        AtWake() => w.next(after),
        EveryWake() => w.next(after),
        ClassWake(:final trigger) => sessions == null ? null : trigger.next(sessions, after),
        // 不按钟点：有新事件时由 [TaskRunner.look] 看。
        EventWake() => null,
      };
      if (t != null && (earliest == null || t.isBefore(earliest))) earliest = t;
    }
    return earliest;
  }

  static DateTime? _due(AgentTask task, List<ClassSession>? sessions) =>
      nextWake(task.wakes, task.lastWake ?? task.created, sessions);

  /// 整理一个任务，返回照原话办、还在进行的。每次从盘上重读：前台与后台换手以后，内存里的可能是旧的。
  Future<AgentTask?> _tidy(String id, List<ClassSession>? sessions, {bool replan = false}) async {
    final task = await env.store.get(id);
    if (task == null) return null;
    if (task.state == TaskState.invalid) {
      await _invalid(task);
      return null;
    }
    if (!task.active) return null;
    if (task.isReminder) {
      await _remind(task, replan: replan);
      return null;
    }
    final now = env.now();
    final due = _due(task, sessions);
    final over = task.until != null && !now.isBefore(task.until!) && (due == null || due.isAfter(task.until!));
    // 只一次的都过了：这个任务不会再醒。相对课表的课表没取到时也是空，那时不动。
    if (over || (due == null && task.wakes.every((w) => w is AtWake && w.date != null))) {
      await env.store.put(task.copyWith(state: TaskState.ended));
      return null;
    }
    return task;
  }

  /// 等事件的任务，各自游标以后的新记录（满足筛选的）。
  Future<List<AppEvent>> _arrived(AgentTask task) async => [
        for (final (_, r) in await _read(task)) ...r,
      ];

  static const _eventLimit = 50;

  /// 各条唤醒时机读过以后的样子，与读到的新记录。
  Future<List<(TaskWake, List<AppEvent>)>> _read(AgentTask task) async => [
        for (final w in task.wakes)
          if (w is! EventWake || env.events == null)
            (w, const [])
          else
            await () async {
              final r = await env.events!.after(w.event, w.after ?? 0, filter: w.filter, limit: _eventLimit);
              // 头一回读：从建任务那一刻起算。
              final fresh = [for (final e in r.events) if (w.after != null || e.foundAt.isAfter(task.created)) e];
              return (w.read(r.events.length < _eventLimit ? r.latest : r.events.last.id), fresh);
            }(),
      ];

  /// 办一次。没办成抛出原因，任务照旧；办完了记下，不会再给出这一次。
  Future<void> execute(TaskDue due) => _serial(() async {
        final id = due.task.id;
        final task = await env.store.get(id);
        if (task == null || !task.active) return;
        final now = env.now();
        final read = await _read(task);
        final wakes = [for (final (w, _) in read) w];
        if (!await env.budget.available(now)) return _overBudget(task.copyWith(wakes: wakes), now);
        await env.budget.spend(now);
        final run = task.runs + 1;
        final agent = await env.start?.call(task);
        final linked = agent?.reports ?? false;
        final log = await env.store.log(id);
        final result = await env.runAgent(
          task,
          taskRunBlock(
            task,
            now,
            run,
            due: due.at,
            later: laterWords(log),
            cards: unreportedCardNotes(log),
            events: [for (final (_, events) in read) ...events],
            linked: linked,
          ),
        );
        // 后台 Remi 可能记了笔记、结束了任务：在它写过的那份上改。
        final after = await env.store.get(id) ?? task;
        await env.store.put(after.copyWith(
          runs: run,
          lastWake: now,
          wakes: wakes,
          failures: 0,
          failureNoticed: false,
          pending: after.pending + result.pending,
        ));
        if (result.text.isEmpty && result.message == null && result.cards.isEmpty && result.heard.isEmpty) return;
        final entry = _entry(result, now, run: run, late: _lateBy(task, due.at, now)?.inMinutes);
        await env.store.append(id, entry);
        if (_silent(result, linked: linked, waited: result.heard.isNotEmpty)) return;
        _tellUser(task, now, entry, _outcome(result), waited: result.heard.isNotEmpty, result: result.result);
      });

  TaskRunEntry _entry(TaskRunResult result, DateTime now, {required int run, UserWords? said, int? late}) => TaskRunEntry(
        now,
        run: run,
        headline: result.pending > 0
            ? env.l10n.taskRunPending
            : result.stopped
            ? env.l10n.assistantStopped
            : result.acted > 0
                ? env.l10n.taskRunActed
                : env.l10n.taskRunChecked,
        steps: result.steps,
        text: result.message ?? result.text,
        cards: result.cards,
        ok: result.pending == 0,
        said: said,
        heard: result.heard,
        options: result.options ?? const [],
        answer: result.options != null || result.sources.isEmpty ? '' : result.written,
        work: result.work,
        calls: result.calls,
        took: result.took,
        sources: result.options != null ? const {} : result.sources,
        files: result.files,
        given: result.given,
        end: result.stopped
            ? TaskRunEnd.stopped
            : _outcome(result) == ChildOutcome.asking
            ? TaskRunEnd.asking
            : TaskRunEnd.done,
        late: late,
      );

  static ChildOutcome _outcome(TaskRunResult result) =>
      result.pending > 0 || result.options != null ? ChildOutcome.asking : ChildOutcome.done;

  /// 它没有给主对话发最后一条，就是没有要告诉用户的。办了事、要用户确认、用户正等着（[waited]）却一条都
  /// 没发的，照样说。
  bool _silent(TaskRunResult result, {required bool linked, required bool waited}) {
    if (result.stopped) return true;
    if (!linked || result.message != null || result.pending > 0 || result.options != null) return false;
    return result.updates > 0 || (result.acted == 0 && !waited);
  }

  /// 主对话给这个任务发了一条 [message]：接着它自己的对话办。用户在等，不占每日额度；已经结束的任务
  /// 也办。
  Future<void> tell(String id, AgentMessage message, {PressedStep? pressed}) async {
    final task = await env.store.get(id);
    final ask = env.tellAgent;
    if (task == null || ask == null) return;
    Future<void> job() => _tell(id, ask, message, pressed: pressed);
    if (!task.spawned) return _serial(job);
    // 主对话启动的各办各的，不和自动任务排队。
    try {
      await job();
    } finally {
      await Future.wait(env.telling);
    }
  }

  Future<void> _tell(
    String id,
    Future<TaskRunResult> Function(AgentTask, String, AgentMessage, PressedStep?) ask,
    AgentMessage message, {
    PressedStep? pressed,
  }) async {
        final task = await env.store.get(id);
        if (task == null) return;
        final linked = (await env.agentOf?.call(task))?.reports ?? false;
        final now = env.now();
        TaskRunEntry entry;
        String? changed;
        var outcome = ChildOutcome.done;
        var silent = false;
        try {
          final log = await env.store.log(id);
          final result = await ask(
            task,
            taskTellBlock(message, cards: unreportedCardNotes(log), saved: task.spawned ? spokenNote(log) : null),
            message,
            pressed,
          );
          final after = await env.store.get(id) ?? task;
          if (result.pending > 0) await env.store.put(after.copyWith(pending: after.pending + result.pending));
          outcome = _outcome(result);
          silent = _silent(result, linked: linked, waited: message.words != null || result.heard.isNotEmpty);
          entry = _entry(result, now, run: after.runs, said: message.words);
          changed = result.result;
        } on Exception catch (error) {
          outcome = ChildOutcome.failed;
          entry = TaskRunEntry(
            now,
            run: task.runs,
            headline: env.l10n.taskRunFailed,
            steps: const [],
            text: env.l10n.taskTellFailed(_reason(error)),
            error: '$error',
            ok: false,
            said: message.words,
            given: message.files,
            end: TaskRunEnd.failed,
          );
        }
        try {
          await env.store.append(id, entry);
        } finally {
          env.onSettled?.call(id, entry.end);
        }
        if (!silent) _tellUser(task, now, entry, outcome, waited: true, result: changed);
  }

  /// 主对话说一遍，再发通知。
  ///
  /// 主对话收了的，通知写它说的那句；它觉得不用告诉用户的，也不通知。
  void _tellUser(AgentTask task, DateTime now, TaskRunEntry entry, ChildOutcome outcome, {bool waited = false, String? result}) {
    final telling = () async {
      final heard = await env.report?.call(task, entry, outcome, result: result);
      if (heard != null && heard.said == null) return;
      await _notice(
        task,
        now,
        heard?.said ?? (entry.text.isEmpty ? entry.headline : briefOf(entry.text)),
        undoable: entry.cards.any((c) => c is BookedRecord && c.reservationId != null),
        inChat: heard != null,
        waited: waited,
      );
    }();
    // 出的错由 [_serial] 报出来。
    env.telling.add(telling..ignore());
  }

  /// 旧格式的任务：标「已失效」，撤掉它排着的通知（存进去时由存储撤），通知一次。旧版里
  /// 已经结束或取消的不再列出，连同读不懂的记录删去。
  Future<void> _invalid(AgentTask task) async {
    if (task.legacyEnded) return env.store.delete(task.id);
    if (task.invalidNoticed) return;
    await env.store.put(task.copyWith(invalidNoticed: true));
    await env.notify(TaskNotice(task: task, title: task.name, body: env.l10n.taskInvalidBody));
  }

  /// 额度用完：这一次跳过（记为醒过，当天不再试），当天只通知一次。
  Future<void> _overBudget(AgentTask task, DateTime now) async {
    await env.store.put(task.copyWith(lastWake: now));
    if (await env.budget.noticed(now)) return;
    await env.budget.markNoticed(now);
    await env.notify(TaskNotice(task: task, title: env.l10n.taskBudgetTitle, body: env.l10n.taskBudgetBody));
  }

  /// 没有办成的原因，写给用户的：App 自己出的错不写原文。
  String _reason(Object error) => switch (error) {
        SessionExpired() => env.l10n.taskTellSignIn,
        LlmError(:final message) when message.isNotEmpty => env.l10n.taskModelFailed(message),
        _ when isOffline(error) => env.l10n.stateOffline,
        _ => env.l10n.taskAppFailed,
      };

  /// 试了 [tries] 次都没办成：这一次不再办，告诉用户。会再醒的任务接连没办成时只说一回。
  Future<void> giveUp(TaskDue due, Object error, {required int tries}) => _serial(() async {
        final task = await env.store.get(due.task.id);
        if (task == null || !task.active) return;
        final now = env.now();
        final wakes = [for (final (w, _) in await _read(task)) w];
        final done = task.copyWith(runs: task.runs + 1, lastWake: now, wakes: wakes, failures: tries, failureNoticed: true);
        await env.store.put(done);
        final again = nextWake(wakes, now, await env.classes()) != null || wakes.any((w) => w is! AtWake);
        if (again && task.failureNoticed) return;
        final entry = TaskRunEntry(
          now,
          run: done.runs,
          headline: env.l10n.taskRunFailed,
          steps: const [],
          text: again ? env.l10n.taskFailedText(tries, _reason(error)) : env.l10n.taskFailedOnce(tries, _reason(error)),
          error: '$error',
          ok: false,
          options: again ? const [] : [env.l10n.taskTryAgain, env.l10n.taskLeaveIt],
          end: TaskRunEnd.failed,
        );
        await env.store.append(task.id, entry);
        _tellUser(task, now, entry, ChildOutcome.failed);
      });

  // -------------------------------------------------------------------------
  // 只发提醒的
  // -------------------------------------------------------------------------

  /// 只发提醒的：固定钟点的提前排好下一次；相对课表的按课表排好各次。都排不出了结束。
  ///
  /// 每看一遍都会过来，各次的时刻没变时什么也不写，除非 [replan]：通知的设置变了。
  Future<void> _remind(AgentTask task, {required bool replan}) async {
    final now = env.now();
    if (task.until case final u? when !now.isBefore(u)) {
      await env.store.put(task.copyWith(state: TaskState.ended));
      return;
    }
    final timed = [for (final w in task.wakes) if (w is! ClassWake) w];
    final classTriggers = [for (final w in task.wakes) if (w case ClassWake(:final trigger)) trigger];
    var current = task;
    if (timed.isNotEmpty) current = await _preschedule(current, timed, now);
    if (classTriggers.isNotEmpty) {
      final sessions = await env.classes();
      // 课表还没取到（打开 App 时日程还没回来）：这一遍不动，取到时再排（见 [planClasses]）。
      if (sessions != null) current = await _planClassNotices(current, classTriggers, sessions, now, replan: replan);
    }
    if (classTriggers.isEmpty && current.scheduled == null) {
      await env.store.put(current.copyWith(state: TaskState.ended));
    }
  }

  /// 排下一次的通知（[AgentTask.scheduled] 记到排到的那一刻），排过的那一刻没过之前
  /// 不再排。排过的那一刻过了，它已响过，记进任务对话。排不出下一次（只一次的过了、
  /// 过了结束时刻）时 [AgentTask.scheduled] 清空。
  Future<AgentTask> _preschedule(AgentTask task, List<TaskWake> timed, DateTime now) async {
    final scheduled = task.scheduled;
    if (scheduled != null && scheduled.isAfter(now)) return task;
    if (scheduled != null) {
      await env.store.append(task.id, TaskRunEntry(scheduled, run: 0, headline: env.l10n.taskRunTimed, steps: const [], text: task.reminder!));
    }
    final next = nextWake(timed, now, null);
    final updated = next == null || (task.until != null && next.isAfter(task.until!))
        ? task.copyWith(unschedule: true)
        : task.copyWith(scheduled: next);
    await env.store.put(updated);
    if (updated.scheduled case final at?) await _notifyTimed(task, at);
    return updated;
  }

  /// 把固定钟点的提醒 [at] 那一次交给系统；在上课的话推到下课。
  Future<void> _notifyTimed(AgentTask task, DateTime at) async {
    final end = env.quietInClass() ? await env.classEnd(at) : null;
    await env.notify(TaskNotice(task: task, title: task.name, body: task.reminder!, at: end ?? at));
  }

  /// 相对课表的提醒：已经响过的记进任务对话（按响的那一刻），还没响的撤掉，按最新的
  /// 课表把往后各次重新排上。课表只到下周日，更远的等下次取到课表时再排。
  Future<AgentTask> _planClassNotices(AgentTask task, List<ClassTrigger> triggers, List<ClassSession> sessions, DateTime now, {required bool replan}) async {
    final message = task.reminder!;
    final until = task.until;
    final times = [
      for (final at in {for (final t in triggers) ...t.times(sessions)})
        if (at.isAfter(now) && (until == null || !at.isAfter(until))) at,
    ]..sort();
    if (!replan && listEquals([for (final p in task.planned) p.at], times)) return task;
    for (final p in task.planned) {
      if (!p.at.isAfter(now)) {
        await env.store.append(task.id, TaskRunEntry(p.at, run: 0, headline: env.l10n.taskRunTimed, steps: const [], text: message));
      } else {
        await env.cancelNotice(p.id);
      }
    }
    final taken = {...await env.pendingNotices()};
    final planned = <PlannedNotice>[];
    for (final at in times) {
      var id = classNoticeBase + (Object.hash(task.id, at) & 0x7fffffff) % classNoticeRange;
      while (!taken.add(id)) {
        id = classNoticeBase + (id - classNoticeBase + 1) % classNoticeRange;
      }
      final end = env.quietInClass() ? await env.classEnd(at) : null;
      await env.notify(TaskNotice(task: task, title: task.name, body: message, at: end ?? at, id: id));
      planned.add(PlannedNotice(at, id));
    }
    final updated = task.copyWith(planned: planned);
    await env.store.put(updated);
    return updated;
  }

  /// 发通知。上课期间（开着「上课期间不通知」）推迟到下课。
  Future<void> _notice(AgentTask task, DateTime now, String body, {bool undoable = false, bool inChat = false, bool waited = false}) async {
    final end = env.quietInClass() ? await env.classEnd(now) : null;
    await env.notify(TaskNotice(task: task, title: task.name, body: body, at: end, undoable: undoable, inChat: inChat, waited: waited));
  }
}

/// 后台唤醒时的规则。只写在 `<task_run>` 里，不进系统提示：平时的对话用不上。
final taskRules = _rules('''
- 没有需要办理、也没有需要告诉用户的内容时，直接结束，不写回答。
- 办理了，或查到需要告诉用户的内容时，写一两句纯文字结论，不用组件标签。它会作为通知发送。
- 缺少信息时，在回答中一次问清，用户之后会回答。''');

/// 有上级时的规则。怎么发消息写在系统提示的 `<agent>` 里。
final linkedTaskRules = _rules('''
- 没有需要办理、也没有需要告诉用户的内容时，直接结束，不发消息，也不写别的。''');

String _rules(String telling) => '''
App 在后台唤醒你执行一个自动任务。用户现在不在。
- 任务原话是用户的要求，按它查询、判断和办理，核对方式与平时相同。用户撤销过的预约、选择了「暂不办理」的步骤不要再次办理。
$telling
- 下次需要知道的内容用 task_note 记录，如已预约的日期、已通知过的成绩。
- 原话要办的事已经完成，或继续办理没有意义时，用 task_done 结束任务。
- 用户在待确认卡片上按下「办理」后，会发来「办理：某一步」。重新查询一次，按同样的参数办理；情况有变化时照实际可行的办理，并说明哪里变了。''';

/// 准时的任务晚了这么久才算晚。
const _late = Duration(minutes: 3);

/// 要准时的任务晚了多久；没晚的、不要求准时的为空。
Duration? _lateBy(AgentTask task, DateTime? due, DateTime now) {
  if (!task.exact || due == null) return null;
  final by = now.difference(due);
  return by < _late ? null : by;
}

/// 唤醒后台 Remi 的那条消息：此刻、第几次、任务的原话、上次的笔记。由代码写，格式固定。
String taskRunBlock(AgentTask task, DateTime now, int run,
        {DateTime? due, List<UserWords> later = const [], List<String> cards = const [], List<AppEvent> events = const [], bool linked = false}) =>
    [
      '<task_run time="${ymd(now)}（${weekdayName(now)}）${hm(now)}" run="$run">',
      '任务：${task.name}',
      if (_lateBy(task, due, now) case final late?)
        '这个任务要准时开始，本该 ${ymd(due!)} ${hm(due)} 开始，晚了 ${late.inMinutes} 分钟。结论里说明晚了多久、对结果有没有影响。',
      '原话：',
      for (final w in task.instruction) _quote(w),
      if (later.isNotEmpty) ...['用户后来又说过：', for (final w in later) _quote(w)],
      describeEnd(task),
      '上次笔记：${task.note ?? '无'}',
      if (cards.isNotEmpty) ...['上次唤醒以后，用户在卡片上的操作：', for (final c in cards) '- $c'],
      if (events.isNotEmpty) ...[
        '本次唤醒的原因是有新记录（流水金额单位为分，支出为负）：',
        for (final e in events)
          '- ${eventWhat[e.kind] ?? e.kind}：${jsonEncode({'at': '${ymd(e.at)} ${hm(e.at)}', ...e.data})}',
      ],
      '规则：',
      linked ? linkedTaskRules : taskRules,
      '</task_run>',
    ].join('\n');

String _quote(UserWords w) =>
    '- 「${w.text}」（${ymd(w.at)} ${hm(w.at)}${w.question == null ? '' : '，回答你问的「${w.question}」'}）';

/// 上级发来一条消息：接着办。
String taskTellBlock(AgentMessage message, {List<String> cards = const [], String? saved}) => [
      message.block(),
      ?saved,
      if (cards.isNotEmpty) ...['用户在页面上的操作：', for (final c in cards) '- $c'],
    ].join('\n');

/// 「结束：2027-01-08（学期末）」「结束：由你判断办完后用 task_done 结束」。
String describeEnd(AgentTask task) => switch (task.until) {
      null => '结束：用户没有说明，办完后用 task_done 结束',
      final u => '结束：${ymd(u)} ${hm(u)}${task.untilSemesterEnd ? '（学期末）' : ''}',
    };
