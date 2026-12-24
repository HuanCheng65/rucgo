/// 跑自动任务：后台每两小时、到点的叫醒、打开 App 时各跑一遍（见 `background/refresh.dart`）。
///
/// 每个任务：到唤醒时刻了没有 → 照原话的，看今日额度，在这个任务自己的对话里起后台
/// Remi（[TaskEnv.runAgent]），它自己查、判断、办理，每一步照常过授权关；只发提醒的，
/// 提前把通知排给系统，不调模型。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../events/event_log.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart' show SessionExpired;
import '../children.dart' show ChildOutcome;
import '../tools/format.dart';
import 'task.dart';
import 'task_log.dart';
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
  const TaskRunResult({required this.text, required this.steps, required this.cards, required this.acted, this.options});

  /// 写给用户的话；什么都没说为空串。
  final String text;

  /// 过程行的几步；没通过核对的那步带着原因。
  final List<({String text, String? denied})> steps;

  final List<TaskCardRecord> cards;

  /// 办成了几步。
  final int acted;

  /// 停在提问上时给出的选项，没有选项是空的；没在问为空。
  final List<String>? options;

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
    required this.wakeAt,
    this.events,
    this.tellAgent,
    this.report,
  });

  final TaskStore store;

  /// 事件记录：等事件的任务从这里读新记录（见 [TaskRunner.runEvents]）。为空就不跑这类任务。
  final EventLog? events;

  /// 在任务自己的对话里跑一次后台 Remi：发 [block]（`<task_run>`），消息与办成的步骤由它
  /// 随跑随记进任务记录。模型服务出错抛出。
  final Future<TaskRunResult> Function(AgentTask task, String block) runAgent;

  /// 同上，但由用户的一句话 [said] 引起：核对授权时算用户说过的话。[pressed] 是待确认卡片上按下的那一步。
  final Future<TaskRunResult> Function(AgentTask task, String block, UserWords said, PressedStep? pressed)? tellAgent;

  /// 这一次的结果告诉主对话，返回主对话收没收。为空时只在任务对话里。
  final Future<bool> Function(AgentTask task, TaskRunEntry entry, ChildOutcome outcome)? report;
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

  /// 到 [at] 叫醒一遍：照原话办的任务到点要跑。
  final Future<void> Function(DateTime at) wakeAt;
}

class TaskRunner {
  TaskRunner(this.env);

  final TaskEnv env;

  /// 一个接一个地跑：打开 App 时的那遍与后台的那遍、闹钟的那遍可能挨在一起。
  static Future<void> _tail = Future.value();

  /// 每个界面测试的假时钟各管各的：上一个测试留下的队尾在这一个里等不回来。
  @visibleForTesting
  static void resetQueue() => _tail = Future.value();

  Future<void> _serial(Future<void> Function() job) {
    final result = _tail.then((_) => job());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> runAll() => _serial(() async {
        for (final task in await env.store.all()) {
          await run(task.id);
        }
        await _wake();
      });

  /// 课表更新了：相对课表的任务按新课表再过一遍。只提醒的重排各次通知；照原话办的
  /// 若已到点（打开 App 时课表还没回来那一遍跳过了）就跑。下一次叫醒重算。
  Future<void> planClasses() => _serial(() async {
        for (final task in await env.store.all()) {
          if (task.active && task.wakes.any((w) => w is ClassWake)) await run(task.id);
        }
        await _wake();
      });

  /// 通知开关或「上课期间不通知」变了：已交给系统的提醒按现在的设置重排。相对课表的
  /// 同 [planClasses]；固定钟点的，排到的那一刻还没到的重新交一次（关着时那一次没交
  /// 出去，或被撤掉了）。
  Future<void> planNotices() => _serial(() async {
        final now = env.now();
        for (final task in await env.store.all()) {
          if (!task.active || !task.isReminder) continue;
          if (task.wakes.any((w) => w is ClassWake)) await run(task.id);
          if (task.scheduled case final at? when at.isAfter(now)) await _notifyTimed(task, at);
        }
        await _wake();
      });

  /// 相对课表的通知编号段：300 万起的 100 万个，与提醒各段、任务各自那一个（200 万段）
  /// 分开。
  static const classNoticeBase = 3000000;
  static const classNoticeRange = 1000000;

  /// 照原话办的任务里最早的下一次唤醒：排一次叫醒。后台每两小时一遍赶不上「课前 10
  /// 分钟」。
  Future<void> _wake() async {
    final now = env.now();
    final sessions = await env.classes();
    DateTime? earliest;
    for (final task in await env.store.all()) {
      if (!task.active || task.isReminder) continue;
      final due = _due(task, sessions);
      if (due == null || !due.isAfter(now)) continue;
      if (task.until case final DateTime u when due.isAfter(u)) continue;
      if (earliest == null || due.isBefore(earliest)) earliest = due;
    }
    if (earliest != null) await env.wakeAt(earliest);
  }

  /// [after] 之后最早的一次唤醒；相对课表的要课表，[sessions] 为空时跳过它们。
  static DateTime? nextWake(List<TaskWake> wakes, DateTime after, List<ClassSession>? sessions) {
    DateTime? earliest;
    for (final w in wakes) {
      final t = switch (w) {
        AtWake() => w.next(after),
        EveryWake() => w.next(after),
        ClassWake(:final trigger) => sessions == null ? null : trigger.next(sessions, after),
        // 不按钟点：有新事件时由 [TaskRunner.runEvents] 叫醒。
        EventWake() => null,
      };
      if (t != null && (earliest == null || t.isBefore(earliest))) earliest = t;
    }
    return earliest;
  }

  static DateTime? _due(AgentTask task, List<ClassSession>? sessions) =>
      nextWake(task.wakes, task.lastWake ?? task.created, sessions);

  /// 跑一个任务。每次从盘上重读：前台与后台换手以后，内存里的可能是旧的。
  Future<void> run(String id) async {
    final task = await env.store.get(id);
    if (task == null) return;
    if (task.state == TaskState.invalid) return _invalid(task);
    if (!task.active) return;
    if (task.isReminder) return _remind(task);
    final now = env.now();
    final sessions = await env.classes();
    final due = _due(task, sessions);
    final until = task.until;
    if (until != null && !now.isBefore(until) && (due == null || due.isAfter(until))) {
      await env.store.put(task.copyWith(state: TaskState.ended));
      return;
    }
    if (due == null) {
      // 只一次的都过了：这个任务不会再醒。相对课表的课表没取到时也是空，那时不动。
      if (task.wakes.every((w) => w is AtWake && w.date != null)) await env.store.put(task.copyWith(state: TaskState.ended));
      return;
    }
    if (due.isAfter(now)) return;
    return _execute(task, now);
  }

  /// 有新事件了：等这几类事件的任务，读各自游标以后的新记录（满足筛选的），有就跑一次，
  /// 新记录附在 `<task_run>` 里。游标先存再跑：这一遍跑失败了不再拿同一批重跑。
  Future<void> runEvents(Set<String> kinds) => _serial(() async {
        final log = env.events;
        if (log == null) return;
        for (final listed in await env.store.all()) {
          final task = await env.store.get(listed.id);
          if (task == null || !task.active || task.isReminder) continue;
          if (!task.wakes.any((w) => w is EventWake && kinds.contains(w.event))) continue;
          final now = env.now();
          if (task.until case final u? when !now.isBefore(u)) {
            await env.store.put(task.copyWith(state: TaskState.ended));
            continue;
          }
          final found = <AppEvent>[];
          final wakes = <TaskWake>[];
          for (final w in task.wakes) {
            if (w is! EventWake) {
              wakes.add(w);
              continue;
            }
            const limit = 50;
            final r = await log.after(w.event, w.after ?? 0, filter: w.filter, limit: limit);
            // 头一回读：从建任务那一刻起算。
            final fresh = [for (final e in r.events) if (w.after != null || e.foundAt.isAfter(task.created)) e];
            found.addAll(fresh);
            wakes.add(w.read(r.events.length < limit ? r.latest : r.events.last.id));
          }
          final moved = task.copyWith(wakes: wakes);
          await env.store.put(moved);
          if (found.isNotEmpty) await _execute(moved, now, events: found);
        }
      });

  Future<void> _execute(AgentTask task, DateTime now, {List<AppEvent> events = const []}) async {
    final id = task.id;
    if (!await env.budget.available(now)) return _overBudget(task, now);
    await env.budget.spend(now);
    final run = task.runs + 1;
    final TaskRunResult result;
    try {
      result = await env.runAgent(
          task, taskRunBlock(task, now, run, cards: unreportedCardNotes(await env.store.log(id)), events: events));
    } on SessionExpired {
      // 登录态没了：交给这一遍的调用方（后台那遍会提示重新登录），不算这个任务的失败。
      rethrow;
    } on Exception catch (error) {
      return _failed(task.copyWith(runs: run, lastWake: now), now, '$error');
    }
    // 后台 Remi 可能记了笔记、结束了任务：在它写过的那份上改。
    final after = await env.store.get(id) ?? task;
    await env.store.put(after.copyWith(
      runs: run,
      lastWake: now,
      failures: 0,
      failureNoticed: false,
      pending: after.pending + result.pending,
    ));
    if (result.text.isEmpty && result.cards.isEmpty) return;
    final l10n = env.l10n;
    final headline = result.pending > 0
        ? l10n.taskRunPending
        : result.acted > 0
            ? l10n.taskRunActed
            : l10n.taskRunChecked;
    final entry = TaskRunEntry(
      now,
      run: run,
      headline: headline,
      steps: result.steps,
      text: result.text,
      cards: result.cards,
      ok: result.pending == 0,
      options: result.options ?? const [],
    );
    await env.store.append(id, entry);
    await _tellUser(
      task,
      now,
      entry,
      result.pending > 0 || result.options != null ? ChildOutcome.asking : ChildOutcome.done,
    );
  }

  /// 用户在主对话里对这个任务说了一句 [said]：接着它自己的对话办，办完告诉主对话。[note] 是主对话补充的
  /// 情况，不算用户说的。用户在等，不占每日额度；已经结束的任务也办。
  Future<void> tell(String id, UserWords said, {String note = '', PressedStep? pressed}) => _serial(() async {
        final task = await env.store.get(id);
        final ask = env.tellAgent;
        if (task == null || ask == null) return;
        final now = env.now();
        TaskRunEntry entry;
        var outcome = ChildOutcome.done;
        try {
          final result = await ask(
            task,
            taskTellBlock(said, note, cards: unreportedCardNotes(await env.store.log(id))),
            said,
            pressed,
          );
          final after = await env.store.get(id) ?? task;
          if (result.pending > 0) await env.store.put(after.copyWith(pending: after.pending + result.pending));
          if (result.pending > 0 || result.options != null) outcome = ChildOutcome.asking;
          entry = TaskRunEntry(
            now,
            run: after.runs,
            headline: result.pending > 0
                ? env.l10n.taskRunPending
                : result.acted > 0
                    ? env.l10n.taskRunActed
                    : env.l10n.taskRunChecked,
            steps: result.steps,
            text: result.text,
            cards: result.cards,
            ok: result.pending == 0,
            said: said,
            options: result.options ?? const [],
          );
        } on Exception catch (error) {
          outcome = ChildOutcome.failed;
          entry = TaskRunEntry(
            now,
            run: task.runs,
            headline: env.l10n.taskRunFailed,
            steps: const [],
            text: env.l10n.taskTellFailed(error is SessionExpired ? env.l10n.taskTellSignIn : '$error'),
            ok: false,
            said: said,
          );
        }
        await env.store.append(id, entry);
        await _tellUser(task, now, entry, outcome, waited: true);
      });

  /// 主对话说一遍，再发通知。
  Future<void> _tellUser(AgentTask task, DateTime now, TaskRunEntry entry, ChildOutcome outcome, {bool waited = false}) async {
    final inChat = await env.report?.call(task, entry, outcome) ?? false;
    await _notice(
      task,
      now,
      entry.text.isEmpty ? entry.headline : entry.text,
      undoable: entry.cards.any((c) => c is BookedRecord && c.reservationId != null),
      inChat: inChat,
      waited: waited,
    );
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

  Future<void> _failed(AgentTask task, DateTime now, String reason) async {
    final failures = task.failures + 1;
    final notice = failures >= AgentTask.failureLimit && !task.failureNoticed;
    await env.store.put(task.copyWith(failures: failures, failureNoticed: task.failureNoticed || notice));
    if (!notice) return;
    final text = env.l10n.taskFailedText(failures, reason);
    final entry = TaskRunEntry(now, run: task.runs, headline: env.l10n.taskRunFailed, steps: const [], text: text, ok: false);
    await env.store.append(task.id, entry);
    await _tellUser(task, now, entry, ChildOutcome.failed);
  }

  // -------------------------------------------------------------------------
  // 只发提醒的
  // -------------------------------------------------------------------------

  /// 只发提醒的：固定钟点的提前排好下一次；相对课表的按课表排好各次。都排不出了结束。
  Future<void> _remind(AgentTask task) async {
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
      if (sessions != null) current = await _planClassNotices(current, classTriggers, sessions, now);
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
  Future<AgentTask> _planClassNotices(AgentTask task, List<ClassTrigger> triggers, List<ClassSession> sessions, DateTime now) async {
    final message = task.reminder!;
    for (final p in task.planned) {
      if (!p.at.isAfter(now)) {
        await env.store.append(task.id, TaskRunEntry(p.at, run: 0, headline: env.l10n.taskRunTimed, steps: const [], text: message));
      } else {
        await env.cancelNotice(p.id);
      }
    }
    final until = task.until;
    final taken = {...await env.pendingNotices()};
    final planned = <PlannedNotice>[];
    final times = {for (final t in triggers) ...t.times(sessions)}.toList()..sort();
    for (final at in times) {
      if (!at.isAfter(now) || (until != null && at.isAfter(until))) continue;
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
const taskRules = '''
App 在后台唤醒你执行一个自动任务。用户现在不在。
- 任务原话是用户的要求，按它查询、判断和办理，核对方式与平时相同。用户撤销过的预约、选择了「暂不办理」的步骤不要再次办理。
- 没有需要办理、也没有需要告诉用户的内容时，直接结束，不写回答。
- 办理了，或查到需要告诉用户的内容时，写一两句纯文字结论，不用组件标签。它会作为通知发送。
- 缺少信息时，在回答中一次问清，用户之后会回答。
- 下次需要知道的内容用 task_note 记录，如已预约的日期、已通知过的成绩。
- 原话要办的事已经完成，或继续办理没有意义时，用 task_done 结束任务。
- 用户在待确认卡片上按下「办理」后，会发来「办理：某一步」。重新查询一次，按同样的参数办理；情况有变化时照实际可行的办理，并说明哪里变了。''';

/// 唤醒后台 Remi 的那条消息：此刻、第几次、任务的原话、上次的笔记。由代码写，格式固定。
String taskRunBlock(AgentTask task, DateTime now, int run,
        {List<String> cards = const [], List<AppEvent> events = const []}) =>
    [
      '<task_run time="${ymd(now)}（${weekdayName(now)}）${hm(now)}" run="$run">',
      '任务：${task.name}',
      '原话：',
      for (final w in task.instruction)
        '- 「${w.text}」（${ymd(w.at)} ${hm(w.at)}${w.question == null ? '' : '，回答你问的「${w.question}」'}）',
      describeEnd(task),
      '上次笔记：${task.note ?? '无'}',
      if (cards.isNotEmpty) ...['上次唤醒以后，用户在卡片上的操作：', for (final c in cards) '- $c'],
      if (events.isNotEmpty) ...[
        '本次唤醒的原因是有新记录（流水金额单位为分，支出为负）：',
        for (final e in events)
          '- ${eventWhat[e.kind] ?? e.kind}：${jsonEncode({'at': '${ymd(e.at)} ${hm(e.at)}', ...e.data})}',
      ],
      '规则：',
      taskRules,
      '</task_run>',
    ].join('\n');

/// 用户在主对话里对这个任务说了一句：接着办。
String taskTellBlock(UserWords said, String note, {List<String> cards = const []}) => [
      '<user_message time="${ymd(said.at)}（${weekdayName(said.at)}）${hm(said.at)}">',
      if (said.question case final question?) '回答你问的「$question」：',
      said.text,
      '</user_message>',
      '用户在主对话里说了上面这句话，App 转给你。',
      if (note.trim().isNotEmpty) '主对话的补充，帮助理解这句话，不是用户说的，不能当作授权：${note.trim()}',
      if (cards.isNotEmpty) ...['用户在卡片上的操作：', for (final c in cards) '- $c'],
      '按用户的话接着办理，办理与核对的规则不变。办完后写一两句纯文字结论，不用组件标签，会转告用户；没有办成时说明原因。',
    ].join('\n');

/// 「结束：2027-01-08（学期末）」「结束：由你判断办完后用 task_done 结束」。
String describeEnd(AgentTask task) => switch (task.until) {
      null => '结束：用户没有说明，办完后用 task_done 结束',
      final u => '结束：${ymd(u)} ${hm(u)}${task.untilSemesterEnd ? '（学期末）' : ''}',
    };
