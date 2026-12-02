/// 跑自动任务：后台每两小时、打开 App 时各跑一遍（见 `background/refresh.dart`）。
///
/// 每个任务：到点了没有 → 跑一次检查 → 与上次比，没有新的就结束（不调模型）→ 有新的
/// 按执行方式：仅通知直接发；由助手查看先看今日额度、再调模型；自动办理由代码比对授权
/// 范围，范围内就办、范围外做成待确认卡。办理只经这里的比对，不经授权关：后台只能做
/// 任务授权里的事，范围外的任何办理方式下都转待确认卡。
library;

import 'dart:async';

import '../../l10n/l10n.dart';
import '../../net/http_client.dart' show SessionExpired;
import '../../systems/booking/booking.dart' show Reservation;
import '../../systems/hall/hall.dart' show HallMatter;
import '../../systems/reserve/reserve.dart' show ReserveApproval, ReserveOrder;
import '../actions.dart';
import '../authorization.dart';
import '../chat.dart' show encodeToolResult;
import '../results.dart';
import '../tool.dart';
import '../tools/activities.dart';
import '../tools/evaluation.dart';
import '../tools/format.dart';
import '../tools/hall_fill.dart' show HallSubmitTool;
import '../tools/space_book.dart';
import '../views.dart' show SpacePlatform;
import 'checks.dart';
import 'scope_match.dart';
import 'task_application.dart';
import 'task.dart';
import 'task_log.dart';
import 'task_store.dart';

/// 一条要发的通知。[at] 不为空时排到那一刻（上课期间推迟到下课）。
class TaskNotice {
  const TaskNotice({required this.task, required this.title, required this.body, this.at, this.undoable = false, this.id});

  final AgentTask task;

  /// 通知编号：相对课表的各次各占一个（见 [TaskRunner.classNoticeBase]）；为空是这个任务
  /// 那一个（新的盖掉旧的）。
  final int? id;
  final String title;
  final String body;
  final DateTime? at;

  /// 带「撤销」按钮（自动预约成了）。按钮与点开通知都是打开这段任务对话。
  final bool undoable;
}

/// 每日后台模型调用的额度。
abstract interface class TaskBudget {
  /// 今天还能调。
  Future<bool> available(DateTime now);

  /// 记一次。
  Future<void> spend(DateTime now);
}

/// 跑任务要的东西。
class TaskEnv {
  TaskEnv({
    required this.store,
    required this.context,
    required this.campusSearch,
    required this.notify,
    required this.budget,
    required this.review,
    required this.now,
    required this.l10n,
    required this.classEnd,
    required this.quietInClass,
    required this.classes,
    required this.pendingNotices,
    required this.cancelNotice,
    required this.wakeAt,
  });

  final TaskStore store;

  /// 每个任务一份新的上下文（编号表从头算）。
  final ToolContext Function() context;
  final AgentTool Function() campusSearch;
  final Future<void> Function(TaskNotice notice) notify;
  final TaskBudget budget;

  /// 由助手查看：给模型这段 `<task_run>`，返回要说的话；不值得说返回空。出错抛出。
  final Future<String?> Function(AgentTask task, String note) review;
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

  /// 到 [at] 叫醒一遍：定时、相对课表的「由助手查看」「自动办理」到点要跑。
  final Future<void> Function(DateTime at) wakeAt;
}

class TaskRunner {
  TaskRunner(this.env);

  final TaskEnv env;

  /// 一个接一个地跑：打开 App 时的那遍与后台的那遍、闹钟的那遍可能挨在一起。
  static Future<void> _tail = Future.value();

  Future<void> runAll() {
    final result = _tail.then((_) async {
      for (final task in await env.store.all()) {
        if (task.active) await run(task.id);
      }
      await _wake();
    });
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// 课表更新了：相对课表的任务按新课表再过一遍。只通知的重排各次通知；到点查、办的
  /// 若已到点（打开 App 时课表还没回来那一遍跳过了）就跑，没到点的不动。下一次叫醒重算。
  Future<void> planClasses() {
    final result = _tail.then((_) async {
      for (final task in await env.store.all()) {
        if (task.active && task.classTrigger != null) await run(task.id);
      }
      await _wake();
    });
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// 通知开关或「上课期间不通知」变了：已交给系统的通知按现在的设置重排。相对课表的
  /// 同 [planClasses]；提前排好的定时通知，排到的那一刻还没到的，重新交一次（关着时
  /// 那一次没交出去，或被撤掉了）。
  Future<void> planNotices() {
    final result = _tail.then((_) async {
      final now = env.now();
      for (final task in await env.store.all()) {
        if (!task.active) continue;
        if (task.classTrigger != null) {
          await run(task.id);
        } else if (_prescheduled(task) && (task.lastCheck?.isAfter(now) ?? false)) {
          await _notifyTimed(task, task.lastCheck!);
        }
      }
      await _wake();
    });
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  static bool _prescheduled(AgentTask task) =>
      task.schedule != null && task.check == null && task.action == TaskAction.notify;

  /// 相对课表的通知编号段：300 万起的 100 万个，与提醒各段、任务各自那一个（200 万段）
  /// 分开。
  static const classNoticeBase = 3000000;
  static const classNoticeRange = 1000000;

  /// 定时、相对课表的任务里，到点要跑的（不是提前排好通知的）最早的下一次：排一次叫醒。
  /// 后台每两小时一遍赶不上「课前 10 分钟」。
  Future<void> _wake() async {
    final now = env.now();
    List<ClassSession>? sessions;
    var loaded = false;
    DateTime? earliest;
    for (final task in await env.store.all()) {
      if (!task.active || (task.check == null && task.action == TaskAction.notify)) continue;
      DateTime? due;
      if (task.schedule case final TaskSchedule s) due = s.next(task.lastCheck ?? task.created);
      if (task.classTrigger case final ClassTrigger t) {
        if (!loaded) {
          sessions = await env.classes();
          loaded = true;
        }
        due = sessions == null ? null : t.next(sessions, task.lastCheck ?? task.created);
      }
      if (due == null || !due.isAfter(now)) continue;
      if (task.until case final DateTime u when due.isAfter(u)) continue;
      if (earliest == null || due.isBefore(earliest)) earliest = due;
    }
    if (earliest != null) await env.wakeAt(earliest);
  }

  /// 跑一个任务。每次从盘上重读：前台与后台换手以后，内存里的可能是旧的。
  Future<void> run(String id) async {
    var task = await env.store.get(id);
    if (task == null || !task.active) return;
    final now = env.now();
    final until = task.until;
    final expired = until != null && !now.isBefore(until);
    // 过了结束时刻：定时办理的那一刻若在结束之前、却还没跑（后台没醒），先补跑这一次。
    final missed = expired &&
        task.check == null &&
        task.action != TaskAction.notify &&
        (task.schedule?.next(task.lastCheck ?? task.created)?.isBefore(until) ?? false);
    if (expired && !missed) return _expire(task, now);
    // 到点只发通知的：不等到点再跑（后台不一定那时醒着），提前排好精确闹钟。
    if (task.schedule case final TaskSchedule s when task.check == null && task.action == TaskAction.notify) {
      return _preschedule(task, s, now);
    }
    if (task.schedule case final TaskSchedule s) {
      final due = s.next(task.lastCheck ?? task.created);
      if (due == null || due.isAfter(now)) return;
    }
    if (task.classTrigger case final ClassTrigger t) {
      final sessions = await env.classes();
      // 课表还没取到（打开 App 时日程还没回来）：这一遍不动，取到时再排、再跑（见
      // [planClasses]）。
      if (sessions == null) return;
      if (task.check == null && task.action == TaskAction.notify) return _planClassNotices(task, t, sessions, now);
      final due = t.next(sessions, task.lastCheck ?? task.created);
      if (due == null || due.isAfter(now)) return;
    }
    final reconciled = await _reconcile(task, now);
    if (reconciled == null) return;
    task = reconciled;
    final check = task.check;
    if (check == null) {
      await _scheduled(task, now);
      if (expired) {
        final after = await env.store.get(task.id);
        if (after != null && after.active) await _expire(after, now);
      }
      return;
    }

    final context = env.context();
    final List<Candidate> candidates;
    final ToolOutput output;
    try {
      (:candidates, :output) = await runCheck(check, context, campusSearch: env.campusSearch);
    } on SessionExpired {
      // 登录态没了：交给这一遍的调用方（后台那遍会提示重新登录），不算这个任务的失败。
      rethrow;
    } on Exception catch (error) {
      return _failed(task, now, '$error');
    }
    task = task.copyWith(failures: 0, failureNoticed: false, lastCheck: now);
    final seen = {...task.baseline, ...task.surfaced, for (final a in task.attempts) if (a.done == true && !a.undone) a.key};
    final fresh = [for (final c in candidates) if (!seen.contains(c.key)) c];
    if (fresh.isEmpty) {
      await env.store.put(task);
      return;
    }
    switch (task.action) {
      case TaskAction.notify:
        await _say(task, now, fresh, headline: env.l10n.taskRunFound, text: _list(fresh));
      case TaskAction.review:
        if (!await env.budget.available(now)) {
          // 额度用完：这一次不看，也不记为说过，明天还会再看到。
          await env.store.put(task);
          return;
        }
        await env.budget.spend(now);
        final note = _note(task, now, fresh, encodeToolResult(output.data));
        String? text;
        try {
          text = await env.review(task, note);
        } on Exception catch (error) {
          return _failed(task, now, '$error');
        }
        task = task.copyWith(surfaced: [...task.surfaced, for (final c in fresh) c.key]);
        await env.store.put(task);
        if (text == null || text.trim().isEmpty) return;
        await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunReviewed, steps: const [], text: text, note: note));
        await _notice(task, now, text);
      case TaskAction.auto:
        try {
          await _auto(task, now, fresh, context);
        } on SessionExpired {
          rethrow;
        } on Exception catch (error) {
          // 办理前的查实（比对、拿「始终允许」的范围）没成：这一次不办，按失败记。办的
          // 那一步自己收拾（退回次数）后再抛到这里。
          final current = await env.store.get(task.id) ?? task;
          return _failed(current, now, '$error');
        }
    }
  }

  // -------------------------------------------------------------------------

  /// 定时、不带检查的：到点通知、到点由助手看、或到点办（提交评教）。
  Future<void> _scheduled(AgentTask task, DateTime now) async {
    final message = task.message ?? task.name;
    switch (task.action) {
      case TaskAction.notify:
        await _finishTimed(task, now);
        await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunTimed, steps: const [], text: message, note: _timedNote(task, now)));
        await _notice(task, now, message);
      case TaskAction.review:
        if (!await env.budget.available(now)) return;
        await env.budget.spend(now);
        final note = _timedNote(task, now);
        String? text;
        try {
          text = await env.review(task, note);
        } on Exception catch (error) {
          return _failed(task, now, '$error');
        }
        await _finishTimed(task, now);
        if (text == null || text.trim().isEmpty) return;
        await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunReviewed, steps: const [], text: text, note: note));
        await _notice(task, now, text);
      case TaskAction.auto:
        await _submitEvaluations(task, now);
    }
  }

  /// 到点只发通知的：排下一次的通知（[AgentTask.lastCheck] 记到排到的那一刻），排过
  /// 的那一刻没过之前不再排。只一次的、排过又过了的，结束。
  Future<void> _preschedule(AgentTask task, TaskSchedule s, DateTime now) async {
    final scheduledUntil = task.lastCheck;
    if (scheduledUntil != null && scheduledUntil.isAfter(now)) return;
    final next = s.next(scheduledUntil != null && scheduledUntil.isAfter(task.created) ? scheduledUntil : now);
    if (next == null || (task.until != null && next.isAfter(task.until!))) {
      await env.store.put(task.copyWith(state: TaskState.ended));
      return;
    }
    await env.store.put(task.copyWith(lastCheck: next));
    await env.store.append(task.id,
        TaskRunEntry(next, headline: env.l10n.taskRunTimed, steps: const [], text: task.message ?? task.name, note: _timedNote(task, next)));
    await _notifyTimed(task, next);
  }

  /// 把定时通知的 [at] 那一次交给系统；在上课的话推到下课。
  Future<void> _notifyTimed(AgentTask task, DateTime at) async {
    final end = env.quietInClass() ? await env.classEnd(at) : null;
    await env.notify(TaskNotice(task: task, title: task.name, body: task.message ?? task.name, at: end ?? at));
  }

  /// 相对课表、只通知的：已经响过的记进任务对话（按响的那一刻），还没响的撤掉，按最新
  /// 的课表把往后各次重新排上。课表只到下周日，更远的等下次取到课表时再排。
  Future<void> _planClassNotices(AgentTask task, ClassTrigger trigger, List<ClassSession> sessions, DateTime now) async {
    final message = task.message ?? task.name;
    final fired = [for (final p in task.planned) if (!p.at.isAfter(now)) p];
    for (final p in fired) {
      await env.store.append(task.id, TaskRunEntry(p.at, headline: env.l10n.taskRunTimed, steps: const [], text: message, note: _timedNote(task, p.at)));
    }
    for (final p in task.planned) {
      if (p.at.isAfter(now)) await env.cancelNotice(p.id);
    }
    final until = task.until;
    final taken = {...await env.pendingNotices()};
    final planned = <PlannedNotice>[];
    for (final at in trigger.times(sessions)) {
      if (!at.isAfter(now) || (until != null && at.isAfter(until))) continue;
      var id = classNoticeBase + (Object.hash(task.id, at) & 0x7fffffff) % classNoticeRange;
      while (!taken.add(id)) {
        id = classNoticeBase + (id - classNoticeBase + 1) % classNoticeRange;
      }
      final end = env.quietInClass() ? await env.classEnd(at) : null;
      await env.notify(TaskNotice(task: task, title: task.name, body: message, at: end ?? at, id: id));
      planned.add(PlannedNotice(at, id));
    }
    await env.store.put(task.copyWith(planned: planned, lastCheck: fired.lastOrNull?.at));
  }

  /// 定时的跑过一次：只一次的结束，重复的记下这一次。
  Future<void> _finishTimed(AgentTask task, DateTime now) =>
      env.store.put(task.copyWith(lastCheck: now, state: task.schedule?.once ?? false ? TaskState.ended : null));

  /// 到点自动提交评教：只交授权里的那一批、那几门（按课名比，不按说明文字）。
  Future<void> _submitEvaluations(AgentTask task, DateTime now) async {
    final scope = task.scope;
    if (scope is! EvaluationScope) throw StateError('任务 ${task.id} 到点自动办理，却不是评教授权');
    final Prepared prepared;
    try {
      prepared = await const EvaluationSubmitTool().prepareScoped(env.context(), batchName: scope.batch, courses: scope.courses);
    } on SessionExpired {
      rethrow;
    } on Exception catch (error) {
      return _failed(task, now, '$error');
    }
    if (prepared is NoAction) {
      await _finishTimed(task, now);
      final data = prepared.output.data as Map;
      if (data['out_of_scope'] case final String why) {
        final reason = env.l10n.taskEvaluationOutOfScope(scope.batch);
        await env.store.append(task.id, TaskRunEntry(now,
            headline: env.l10n.taskRunOutOfScope,
            steps: [(text: why, denied: reason)],
            text: reason,
            note: _timedNote(task, now),
            ok: false));
        await _notice(task, now, reason);
        return;
      }
      final text = env.l10n.taskEvaluationNothing;
      await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunTimed, steps: const [], text: text, note: _timedNote(task, now)));
      await _notice(task, now, text);
      return;
    }
    final step = prepared as WriteStep;
    final ToolOutput output;
    try {
      output = await step.execute();
    } on SessionExpired {
      rethrow;
    } on Exception catch (error) {
      // 交没交上说不准：下次到点前 prepareScoped 会看到已提交的课，不会重交。
      return _failed(task, now, '$error');
    }
    await env.store.put(task.copyWith(lastCheck: now, state: TaskState.ended, usesLeft: 0));
    final lines = [for (final c in output.cards) if (c case ActionResultCard(:final result)) ...result.lines];
    final text = env.l10n.taskEvaluationSubmitted(scope.batch);
    await env.store.append(task.id, TaskRunEntry(now,
        headline: env.l10n.taskRunDone,
        steps: const [],
        text: text,
        note: _timedNote(task, now),
        card: DoneRecord(title: scope.batch, lines: lines, action: 'evaluation')));
    await _notice(task, now, text);
  }

  /// 自动办理：比对、办、记。
  Future<void> _auto(AgentTask task, DateTime now, List<Candidate> fresh, ToolContext context) async {
    final scope = task.scope;
    switch (scope) {
      case BookScope():
        for (final c in fresh) {
          final space = c.space;
          if (space == null) continue;
          switch (matchBooking(scope, space)) {
            case NotRelevant():
              continue;
            case InScope(:final from, :final to) when task.usesLeft > 0:
              // 成长空间按整格约：在空闲时段与时间窗里挑出整格的一段，挑不出就不约这一处。
              final slot = space.platform == SpacePlatform.community ? await _communitySlot(scope, space, context) : (from, to);
              if (slot == null) continue;
              return _book(task, now, c, space, scope, slot.$1, slot.$2, context);
            case InScope():
              continue;
            case OutOfScope(:final reason, :final from, :final to):
              final slot = space.platform == SpacePlatform.community ? await _communitySlot(scope, space, context) : (from, to);
              if (slot == null) continue;
              return _outOfScope(task, now, c, space, scope, slot.$1, slot.$2, reason, context);
          }
        }
        // 有新的，但都与任务无关：记下来，下次不再比。
        await env.store.put(task.copyWith(surfaced: [...task.surfaced, for (final c in fresh) c.key]));
      case JoinScope():
        for (final c in fresh) {
          final activity = c.activity;
          if (activity == null) continue;
          switch (matchJoin(scope, activity)) {
            case InScope() when task.usesLeft > 0:
              return _join(task, now, c, activity, context);
            case OutOfScope(:final reason):
              await env.store.put(task.copyWith(surfaced: [...task.surfaced, c.key]));
              await env.store.append(task.id, TaskRunEntry(now,
                  headline: env.l10n.taskRunOutOfScope,
                  steps: [(text: c.title, denied: reason)],
                  text: env.l10n.taskOutOfScopeText(c.title),
                  note: _note(task, now, [c], reason),
                  ok: false));
              await _notice(task, now, env.l10n.taskOutOfScopeText(c.title));
              return;
            case NotRelevant() || InScope():
              continue;
          }
        }
        await env.store.put(task.copyWith(surfaced: [...task.surfaced, for (final c in fresh) c.key]));
      case EvaluationScope() || null:
        throw StateError('任务 ${task.id} 是数据变化类的自动办理，授权却是 ${scope.runtimeType}');
    }
  }

  /// 成长空间的候选在授权的时间窗里能约的整格一段；凑不出为空。
  Future<(Duration, Duration)?> _communitySlot(BookScope scope, SpaceCandidate space, ToolContext context) async {
    final link = context.refs.get<AppLink>(space.ref, '空间');
    if (link is! CommunityLink) throw StateError('${space.place} 是成长空间的候选，编号 ${space.ref} 却不是成长空间');
    final detail = await context.data.communityDetail(link.resourceId);
    final slots = await context.data.communitySlots(link.resourceId, space.date);
    return alignCommunity(scope, slots, space.free, slotLimit: detail.slotLimit);
  }

  /// 约下范围内的一段。先记下这次尝试、扣掉一次（写在前头），再约；约完补上结果。
  /// 成长空间约下后要交申请表的，接着见 [_application]。
  Future<void> _book(AgentTask task, DateTime now, Candidate c, SpaceCandidate space, BookScope scope, Duration from,
      Duration to, ToolContext context) async {
    final attempt = TaskAttempt(key: c.key, at: now);
    task = task.copyWith(usesLeft: task.usesLeft - 1, attempts: [...task.attempts, attempt]);
    await env.store.put(task);
    ToolOutput output;
    try {
      final step = await const SpaceBookTool().prepare(ToolArgs(_bookArgs(space, scope, from, to)), context);
      if (step is! WriteStep) throw StateError('预约缺参数：${encodeToolResult((step as NoAction).output.data)}');
      output = await step.execute();
    } on Exception catch (error) {
      // 约没约上说不准（请求发出去后断了也算）：尝试留着不结，下次先按预约记录核对，
      // 没约上的退回次数。这一处记为说过，不再重试同一处同一段。
      task = task.copyWith(surfaced: [...task.surfaced, c.key]);
      await env.store.put(task);
      if (error is SessionExpired) rethrow;
      return _failed(task, now, '$error');
    }
    final booking = [for (final card in output.cards) if (card case SpaceBookedCard(:final booking)) booking].firstOrNull;
    task = task.copyWith(
      attempts: [for (final a in task.attempts) if (a.key == attempt.key && a.at == attempt.at) a.copyWith(done: true) else a],
      state: task.usesLeft <= 0 ? TaskState.ended : null,
    );
    await env.store.put(task);
    if (booking == null) {
      // 没有约成的卡：成长空间占下了时段，还要交申请表。
      if ((output.data as Map)['held'] == null) throw StateError('预约的结果既不是约下也不是占下：${encodeToolResult(output.data)}');
      return _application(task, now, c, space, scope, from, to, output, context);
    }
    final record = booking.record;
    final steps = [(text: env.l10n.taskStepFreed(space.place, '${clockOf(from)}–${clockOf(to)}'), denied: null), (text: env.l10n.taskStepBooked, denied: null)];
    final text = env.l10n.taskBookedText(space.place);
    final note = _note(task, now, [c], encodeToolResult(output.data));
    final card = BookedRecord(
      place: space.place,
      date: space.date,
      from: from,
      to: to,
      people: space.platform == SpacePlatform.community ? null : scope.participants.length + 1,
      reservationId: switch (record) {
        RoomRecord(:final reservation) => reservation.id,
        _ => null,
      },
      meta: _meta(scope),
    );
    await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunBooked, steps: steps, text: text, note: note, card: card));
    // 锁屏上一眼看清办成了什么（原型）：标题写结果，正文写时间与人数。成长空间不按人数约。
    await _notice(task, now, switch (card.people) {
          final int people => env.l10n.taskBookedBody('${space.date.month}', space.date.day, '${space.date.weekday}', clockOf(from), clockOf(to), people),
          null => _slot(space.date, from, to),
        },
        title: env.l10n.taskBookedTitle(space.place),
        undoable: card.reservationId != null);
  }

  /// 成长空间占下了时段：填上任务里记着的申请表内容，授权里写明了约下后交表的就交。
  /// 交不了（缺栏、须知没确认过、这个事项第一次经助手交）转待确认：任务对话里放一张
  /// 申请卡，用户补好按「提交申请」。
  Future<void> _application(AgentTask task, DateTime now, Candidate c, SpaceCandidate space, BookScope scope,
      Duration from, Duration to, ToolOutput output, ToolContext context) async {
    final l10n = env.l10n;
    final matterRef = ((output.data as Map)['application'] as Map)['matter'] as String;
    final matter = context.refs.get<HallMatter>(matterRef, '事项');
    final filling = context.fillings.open(matter.id) ?? (throw StateError('占下 ${space.place} 以后没有打开「${matter.name}」'));
    final appointment = filling.reserveId ?? (throw StateError('「${matter.name}」没带预约号'));
    final reasons = <String>[];
    Object? interrupted;
    // 时段已经占下：此后出什么错都要给用户留一张申请卡（补交或取消），不能只记一次失败。
    try {
      final unfilled = await fillFromTask(filling, scope.form);
      if (unfilled.isNotEmpty) reasons.add(l10n.taskHeldUnfilled(unfilled.join('；')));
      if (!scope.submitsApplication) reasons.add(l10n.taskHeldNoAuth);
      if (reasons.isEmpty) {
        // 只问一次：同一份表第二次 prepare 会照现状交上（只提醒的问题第二次不再拦）。
        switch (await const HallSubmitTool().prepare(ToolArgs({'matter': matterRef}), context)) {
          case NoAction(:final output):
            reasons.addAll(_heldReasons(output));
          case WriteStep(needsUser: true):
            reasons.add(l10n.taskHeldFirst);
          case final WriteStep step:
            await step.execute();
            return await _applied(task, now, c, space, from, to, matter.name);
        }
      }
    } on Exception catch (error) {
      interrupted = error;
      reasons.add(l10n.taskHeldInterrupted('$error'));
    } finally {
      filling.release();
    }
    final current = await env.store.get(task.id) ?? task;
    await env.store.put(current.copyWith(pending: current.pending + 1));
    final slot = _slot(space.date, from, to);
    final why = reasons.join(l10n.taskReasonSeparator);
    await env.store.append(task.id, TaskRunEntry(now,
        headline: l10n.taskRunHeld,
        steps: [(text: l10n.taskStepFreed(space.place, '${clockOf(from)}–${clockOf(to)}'), denied: null), (text: l10n.taskStepHeld, denied: null)],
        text: l10n.taskHeldText(space.place, slot, why),
        note: _note(task, now, [c], '已占下，申请表「${matter.name}」没有提交：$why'),
        card: ApplicationRecord(
          place: space.place,
          date: space.date,
          from: from,
          to: to,
          matterId: matter.id,
          matter: matter.name,
          appointmentId: appointment,
          form: scope.form,
          reasons: reasons,
        ),
        ok: false));
    await _notice(task, now, l10n.taskHeldBody(why), title: l10n.taskHeldTitle(space.place));
    if (interrupted is SessionExpired) throw interrupted;
  }

  /// 申请表没交上的原因（hall_submit 挡下的），写给用户。
  List<String> _heldReasons(ToolOutput output) {
    final data = output.data as Map;
    final l10n = env.l10n;
    final missing = [...?(data['missing'] as List?)?.cast<String>(), ...?(data['missing_attachments'] as List?)?.cast<String>()];
    final problems = [...?(data['problems'] as List?)?.cast<String>(), ...?(data['warnings'] as List?)?.cast<String>()];
    final reasons = [
      if (missing.isNotEmpty) l10n.taskHeldMissing(missing.join(l10n.listSeparator)),
      if (problems.isNotEmpty) l10n.taskHeldProblems(problems.join(l10n.taskReasonSeparator)),
      if (output.cards.any((c) => c is DeclarationCard)) l10n.taskHeldDeclare,
    ];
    if (reasons.isEmpty) throw StateError('hall_submit 没有提交，也没说缺什么：${encodeToolResult(data)}');
    return reasons;
  }

  /// 约下并交上了申请表。备案制的到此约成；审批制的还要等审批。成长空间的预约不给撤销。
  Future<void> _applied(AgentTask task, DateTime now, Candidate c, SpaceCandidate space, Duration from, Duration to, String matter) async {
    final l10n = env.l10n;
    final approval = space.approval == ReserveApproval.approval ? 'yes' : 'no';
    final slot = _slot(space.date, from, to);
    await env.store.append(task.id, TaskRunEntry(now,
        headline: l10n.taskRunApplied,
        steps: [(text: l10n.taskStepFreed(space.place, '${clockOf(from)}–${clockOf(to)}'), denied: null), (text: l10n.taskStepSubmitted, denied: null)],
        text: l10n.taskAppliedText(approval, space.place),
        note: _note(task, now, [c], '已约下并提交「$matter」'),
        card: BookedRecord(place: space.place, date: space.date, from: from, to: to, meta: matter)));
    await _notice(task, now, l10n.taskAppliedBody(slot, approval),
        title: approval == 'yes' ? l10n.taskAppliedTitle(space.place) : l10n.taskBookedTitle(space.place));
  }

  /// 「12月4日 周五 14:00–16:00」。后台没有载入各语言的日期格式，按数字拼。
  String _slot(DateTime date, Duration from, Duration to) =>
      env.l10n.taskSlotBody('${date.month}', date.day, '${date.weekday}', clockOf(from), clockOf(to));

  /// 超出授权的一处：不办，做成待确认卡；原范围继续检查。
  Future<void> _outOfScope(AgentTask task, DateTime now, Candidate c, SpaceCandidate space, BookScope scope,
      Duration from, Duration to, String reason, ToolContext context) async {
    // 查实这一处能不能这样约，顺便拿到「始终允许」的范围；约不了的（缺参数、这一处
    // 不收这样的预约）照样放卡片，按下时再报原因。取数出错往上抛，按失败记。
    AllowScope? allow;
    try {
      final step = await const SpaceBookTool().prepare(ToolArgs(_bookArgs(space, scope, from, to)), context);
      if (step is WriteStep) allow = step.scope;
    } on ToolUnavailable {
      allow = null;
    }
    await env.store.put(task.copyWith(surfaced: [...task.surfaced, c.key], pending: task.pending + 1));
    final when = '${space.date.month}月${space.date.day}日 ${clockOf(from)}–${clockOf(to)}';
    final places = scope.places.join(env.l10n.listSeparator);
    final text = env.l10n.taskSpaceOutOfScopeText(places, '${space.place} $when');
    await env.store.append(task.id, TaskRunEntry(now,
        headline: env.l10n.taskRunOutOfScope,
        steps: [
          (text: env.l10n.taskStepFreed(space.place, '${clockOf(from)}–${clockOf(to)}'), denied: null),
          (text: env.l10n.taskStepWouldBook(space.place), denied: null),
          (text: '', denied: reason),
          (text: env.l10n.taskStepPending(places), denied: null),
        ],
        text: text,
        note: _note(task, now, [c], reason),
        card: PendingRecord(
          place: space.place,
          building: space.building,
          date: space.date,
          from: from,
          to: to,
          meta: _meta(scope),
          allow: allow,
          community: space.platform == SpacePlatform.community,
        ),
        ok: false));
    await _notice(task, now, text);
  }

  /// 报上范围内的一个活动。
  Future<void> _join(AgentTask task, DateTime now, Candidate c, ActivityCandidate activity, ToolContext context) async {
    final attempt = TaskAttempt(key: c.key, at: now);
    task = task.copyWith(usesLeft: task.usesLeft - 1, attempts: [...task.attempts, attempt], surfaced: [...task.surfaced, c.key]);
    await env.store.put(task);
    final Prepared prepared;
    try {
      prepared = await const ActivityJoinTool().prepare(ToolArgs({'activity': activity.ref}), context);
    } on ToolUnavailable {
      // 这个活动现在报不了（满了、要团队报名、已经报过）：不算失败，次数退回。
      await env.store.put(task.copyWith(
        usesLeft: task.usesLeft + 1,
        attempts: [for (final a in task.attempts) if (a.key == attempt.key && a.at == attempt.at) a.copyWith(done: false) else a],
      ));
      return;
    } on Exception catch (error) {
      task = task.copyWith(
        usesLeft: task.usesLeft + 1,
        attempts: [for (final a in task.attempts) if (a.key == attempt.key && a.at == attempt.at) a.copyWith(done: false) else a],
      );
      await env.store.put(task);
      if (error is SessionExpired) rethrow;
      return _failed(task, now, '$error');
    }
    if (prepared is! WriteStep) {
      await env.store.put(task.copyWith(
        usesLeft: task.usesLeft + 1,
        attempts: [for (final a in task.attempts) if (a.key == attempt.key && a.at == attempt.at) a.copyWith(done: false) else a],
      ));
      return;
    }
    final ToolOutput output;
    try {
      output = await prepared.execute();
    } on Exception catch (error) {
      // 报没报上说不准：尝试留着不结，下次核对时退回次数；这个活动已记为说过，不再报。
      if (error is SessionExpired) rethrow;
      return _failed(task, now, '$error');
    }
    await env.store.put(task.copyWith(
      attempts: [for (final a in task.attempts) if (a.key == attempt.key && a.at == attempt.at) a.copyWith(done: true) else a],
      state: task.usesLeft <= 0 ? TaskState.ended : null,
    ));
    final text = env.l10n.taskJoinedText(activity.name);
    await env.store.append(task.id, TaskRunEntry(now,
        headline: env.l10n.taskRunDone,
        steps: const [],
        text: text,
        note: _note(task, now, [c], encodeToolResult(output.data)),
        card: DoneRecord(title: activity.name, lines: [c.title], action: 'join')));
    await _notice(task, now, text);
  }

  /// 上次没回来的尝试（进程在约的中途没了）：按预约记录核对，约上了算办成，没有就退回
  /// 次数。不重约。
  /// 核对不成时这一次不跑（返回空），免得约两次；按失败记。
  Future<AgentTask?> _reconcile(AgentTask task, DateTime now) async {
    final open = [for (final a in task.attempts) if (a.done == null) a];
    if (open.isEmpty) return task;
    var done = <String>{};
    // 成长空间那一单：约到一半断了，申请表交没交说不准，告诉用户去预约记录里看。
    final orphans = <ReserveOrder>[];
    if (task.scope case final BookScope scope) {
      final List<Reservation> records;
      final List<ReserveOrder> orders;
      try {
        final data = env.context().data;
        records = await data.reservations();
        orders = scope.platform == SpacePlatform.rooms ? const [] : await data.communityOrders();
      } on SessionExpired {
        rethrow;
      } on Exception catch (error) {
        await _failed(task, now, '$error');
        return null;
      }
      for (final a in open) {
        if (records.any((r) => a.key.contains(' · ${r.roomName}:${ymd(r.date)}:') || a.key.contains(':${r.roomName}:${ymd(r.date)}:'))) {
          done.add(a.key);
        }
        for (final o in orders) {
          if (o.periods.any((p) => a.key.startsWith('space:${o.resourceName}:${ymd(p.date)}:'))) {
            done.add(a.key);
            orphans.add(o);
          }
        }
      }
    }
    final restored = open.where((a) => !done.contains(a.key)).length;
    final next = task.copyWith(
      usesLeft: task.usesLeft + restored,
      attempts: [for (final a in task.attempts) if (a.done == null) a.copyWith(done: done.contains(a.key)) else a],
    );
    await env.store.put(next);
    for (final o in orphans) {
      final text = env.l10n.taskReconciledCommunity(o.resourceName, o.statusText);
      await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunReconciled, steps: const [], text: text, note: text, ok: false));
      await _notice(task, now, text);
    }
    return next;
  }

  /// 过了结束时刻：结束。自动办理的还没办成就告诉一声（不然任务悄悄没了）。
  Future<void> _expire(AgentTask task, DateTime now) async {
    await env.store.put(task.copyWith(state: TaskState.ended));
    if (task.action != TaskAction.auto || task.usesLeft <= 0) return;
    final text = env.l10n.taskExpiredText;
    await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunExpired, steps: const [], text: text, note: _timedNote(task, now), ok: false));
    await _notice(task, now, text);
  }

  Future<void> _failed(AgentTask task, DateTime now, String reason) async {
    final failures = task.failures + 1;
    final notice = failures >= AgentTask.failureLimit && !task.failureNoticed;
    await env.store.put(task.copyWith(failures: failures, failureNoticed: task.failureNoticed || notice, lastCheck: now));
    if (!notice) return;
    final text = env.l10n.taskFailedText(failures, reason);
    await env.store.append(task.id, TaskRunEntry(now, headline: env.l10n.taskRunFailed, steps: const [], text: text, note: text, ok: false));
    await _notice(task, now, text);
  }

  /// 仅通知：列出新的几条，记为说过。
  Future<void> _say(AgentTask task, DateTime now, List<Candidate> fresh, {required String headline, required String text}) async {
    await env.store.put(task.copyWith(surfaced: [...task.surfaced, for (final c in fresh) c.key]));
    await env.store.append(task.id, TaskRunEntry(now, headline: headline, steps: const [], text: text, note: _note(task, now, fresh, '')));
    await _notice(task, now, text);
  }

  /// 发通知。上课期间（开着「上课期间不通知」）推迟到下课。
  /// 标题不给时是任务名。
  Future<void> _notice(AgentTask task, DateTime now, String body, {String? title, bool undoable = false}) async {
    final end = env.quietInClass() ? await env.classEnd(now) : null;
    await env.notify(TaskNotice(task: task, title: title ?? task.name, body: body, at: end, undoable: undoable));
  }

  String _list(List<Candidate> fresh) => [for (final c in fresh.take(5)) c.title].join('\n');

  Map<String, Object?> _bookArgs(SpaceCandidate space, BookScope scope, Duration from, Duration to) => {
        'space': space.ref,
        'date': ymd(space.date),
        'from': clockOf(from),
        'to': clockOf(to),
        'participants': scope.participants,
        'purpose': ?scope.purpose,
      };

  String _meta(BookScope scope) => [
        if (scope.participants.isNotEmpty) env.l10n.assistantWith(scope.participants.join('、')),
        if (scope.purpose case final p?) env.l10n.assistantPurposeIs(p),
      ].join(' · ');

  /// 发回模型的 `<task_run>` 块：由代码写，格式固定。
  static String _note(AgentTask task, DateTime now, List<Candidate> fresh, String detail) => [
        '<task_run>',
        '任务：${task.name}',
        '时刻：${ymd(now)}（${weekdayName(now)}）${hm(now)}',
        '新出现：',
        for (final c in fresh) '- ${c.title}',
        if (detail.isNotEmpty) '查询结果：$detail',
        '</task_run>',
      ].join('\n');

  static String _timedNote(AgentTask task, DateTime now) => [
        '<task_run>',
        '任务：${task.name}',
        '时刻：${ymd(now)}（${weekdayName(now)}）${hm(now)}',
        if (task.message case final m?) '到点要做：$m',
        '</task_run>',
      ].join('\n');
}
