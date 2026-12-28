/// 期末评教。本科在教务，研究生在研究生系统，见 [EvaluationSource]。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/portal/identity.dart';
import '../systems/evaluation.dart';
import 'campus_actions.dart';
import 'dependencies.dart';
import 'identity.dart';
import 'snapshots.dart';
import 'sources.dart';
import 'plugged.dart';

/// 评教在哪个系统，就问哪个仓库。
final evaluationSourceProvider = Provider.family<EvaluationSource, EvaluationSystem>((ref, system) => switch (system) {
      EvaluationSystem.undergraduate => ref.watch(undergraduateRepositoryProvider),
      EvaluationSystem.graduate => ref.watch(graduateRepositoryProvider),
    }, name: 'evaluationSource');

/// 全部评教批次，学期新的在前。不是学生的身份没有评教，一个批次也没有。「今天」页的评教磁贴也读它，所以不随页面丢。
final evaluationBatchesProvider = FutureProvider<List<EvaluationBatch>>((ref) => ref.plugged(evaluationsData, null, ref.source(Sources.evaluationBatches, () async {
  ref.watch(signInEpochProvider);
  final system = switch ((await ref.watch(accountProvider.future)).current.level) {
    StudyLevel.undergraduate => EvaluationSystem.undergraduate,
    StudyLevel.graduate => EvaluationSystem.graduate,
    StudyLevel.other || null => null,
  };
  if (system == null) return const [];
  return ref.watch(evaluationSourceProvider(system)).evaluationBatches();
},
        snapshot: evaluationBatchesCodec,
        // 批次开始、截止时，开没开着跟着变：到点重取。
        expiresAt: (batches) => nextAfter([for (final b in batches) ...[b.start, b.end]], DateTime.now()),
        plugs: const [evaluationsData])),
    name: Sources.evaluationBatches.name);

/// 评教页默认看的批次：此刻开着的；没有开着的，就是还没开始的里最早的；都过了，
/// 就是最近一个。一个批次都没有时为 null。
EvaluationBatch? defaultBatch(List<EvaluationBatch> batches, DateTime now) =>
    batches.where((b) => b.isOpen(now)).firstOrNull ??
    (batches.where((b) => b.notStarted(now)).toList()..sort((a, b) => a.start.compareTo(b.start)))
        .firstOrNull ??
    batches.firstOrNull;

/// 一个批次里本人的情况：是否被禁评、各门课评到哪了。
class EvaluationRound {
  const EvaluationRound({required this.batch, required this.forbidden, required this.courses});

  final EvaluationBatch batch;
  final bool forbidden;

  /// 服务端给的顺序。
  final List<EvaluationCourse> courses;

  /// 还没提交的。
  List<EvaluationCourse> get pending => [for (final c in courses) if (!c.submitted) c];

  /// 已保存、可以提交的。
  List<EvaluationCourse> get submittable => [for (final c in courses) if (c.saved && !c.submitted) c];

  /// 还没保存过的。
  List<EvaluationCourse> get unsaved => [for (final c in courses) if (!c.saved && !c.submitted) c];
}

/// 网页的做法：先问禁评，被禁就不进列表。这里同样被禁时不取课程。
final evaluationRoundProvider =
    FutureProvider.family<EvaluationRound, EvaluationBatch>((ref, batch) => ref.source(Sources.evaluationRound, () async {
  ref.watch(signInEpochProvider);
  final repo = ref.watch(evaluationSourceProvider(batch.system));
  if (await repo.evaluationForbidden(batch)) {
    return EvaluationRound(batch: batch, forbidden: true, courses: const []);
  }
  return EvaluationRound(batch: batch, forbidden: false, courses: await repo.evaluationCourses(batch));
},
        argument: batch,
        snapshot: SnapshotCodec(
          encode: (round) => evaluationRoundCodec.encode((round.forbidden, round.courses)),
          decode: (json) {
            final (forbidden, courses) = evaluationRoundCodec.decode(json);
            return EvaluationRound(batch: batch, forbidden: forbidden, courses: courses);
          },
        ),
        snapshotKey: 'evaluationRound-${batch.id}'), name: Sources.evaluationRound.name);

/// 一门课的问卷，与它保存过的答案（没保存过是 null）。打开那门课时取，离开就丢。
final evaluationFormProvider = FutureProvider.autoDispose
    .family<(Questionnaire, EvaluationAnswers?), (EvaluationBatch, EvaluationCourse)>((ref, key) {
  ref.watch(signInEpochProvider);
  return ref.watch(evaluationSourceProvider(key.$1.system)).evaluationForm(key.$1, key.$2);
}, name: 'evaluationForm');

/// 「今天」页要提醒的评教：此刻开着的批次里还有没提交的课。
///
/// 只是数据，不管画在哪：「此刻」、磁贴都从这里读剩几天、几门、紧不紧急。
class EvaluationReminder {
  const EvaluationReminder({required this.round});

  final EvaluationRound round;

  EvaluationBatch get batch => round.batch;
  List<EvaluationCourse> get pending => round.pending;

  /// 离截止还有几天，截止当天是 0。
  int daysLeft(DateTime now) => batch.daysLeft(now);

  /// 最后三天算紧急。
  bool urgent(DateTime now) => daysLeft(now) <= 2;
}

/// 没有要提醒的（没有开着的批次、被禁评、都提交了）是 null。
final evaluationReminderProvider = FutureProvider<EvaluationReminder?>((ref) async {
  final now = DateTime.now();
  final open = (await ref.watch(evaluationBatchesProvider.future)).where((b) => b.isOpen(now)).firstOrNull;
  if (open == null) return null;
  final round = await ref.watch(evaluationRoundProvider(open).future);
  if (round.forbidden || round.pending.isEmpty) return null;
  return EvaluationReminder(round: round);
}, name: 'evaluationReminder');

/// 「全部好评并保存」做完的情况。
class BulkSaveResult {
  const BulkSaveResult({required this.saved, required this.skipped, this.empty = const []});

  /// 已按默认答案保存的。
  final List<EvaluationCourse> saved;

  /// 问卷里有默认答案给不出的题（见 [defaultBlocker]）、自己也还没答的，要本人逐门填。
  final List<EvaluationCourse> skipped;

  /// 学校没给配问卷的（见 [EmptyQuestionnaire]），现在评不了。
  final List<EvaluationCourse> empty;
}

/// 一门一门地按默认答案保存 [courses]，不并发：学校系统对频繁请求会限流。
///
/// 自己答过的一律留着，只补没答的：先看本机改过没保存的，再看学校那边存着的。
///
/// 学校没配问卷的那几门记在 [BulkSaveResult.empty]，照常往下走。其余情况
/// 中途哪一门保存失败就停在那里、把错误抛出去；已经保存的不撤回，列表刷新后看
/// 得到。
Future<BulkSaveResult> saveAllWithDefaults(
    WidgetRef ref, EvaluationBatch batch, List<EvaluationCourse> courses) async {
  final repo = ref.read(evaluationSourceProvider(batch.system));
  final saved = <EvaluationCourse>[];
  final skipped = <EvaluationCourse>[];
  final empty = <EvaluationCourse>[];
  try {
    for (final course in courses) {
      final Questionnaire form;
      final EvaluationAnswers? draft;
      try {
        (form, draft) = await repo.evaluationForm(batch, course);
      } on EmptyQuestionnaire {
        // 这一门评不了，不耽误其余的。
        empty.add(course);
        continue;
      }
      final defaults = defaultAnswers(form);
      // 本机那份是从学校存着的开始改的，有它就不用再叠学校的：叠了反而把改掉的带回来。
      final mine = ref.read(evaluationDraftsProvider)[EvaluationDrafts.key(batch, course)] ?? draft;
      final answers = mine?.over(defaults) ?? defaults;
      // 自己答过的可能正好补上了默认答案给不出的那几题，按合起来的算。
      final blocked =
          mine == null ? defaultBlocker(batch, form) != null : checkAnswers(batch, form, answers).isNotEmpty;
      if (blocked) {
        skipped.add(course);
        continue;
      }
      // 每存一门就重取清单会撞上限流，全部存完再取一次。
      await ref
          .read(campusActionsProvider)
          .saveEvaluation(batch, course, form, answers, refresh: false);
      // 之前点进去改过、没保存的，这次一起存上了。
      ref.read(evaluationDraftsProvider.notifier).drop(EvaluationDrafts.key(batch, course));
      saved.add(course);
    }
  } finally {
    ref.invalidate(evaluationRoundProvider(batch));
  }
  return BulkSaveResult(saved: saved, skipped: skipped, empty: empty);
}

/// 改了还没保存的答案，按「批次/课」存在内存里：从表单退回列表再点进来，填过的还在。
/// 保存成功就丢掉。不落盘：评教是一次坐下来做完的事，跨重启留草稿不值得。
class EvaluationDrafts extends Notifier<Map<String, EvaluationAnswers>> {
  @override
  Map<String, EvaluationAnswers> build() => const {};

  static String key(EvaluationBatch batch, EvaluationCourse course) => '${batch.id}/${course.id}';

  void put(String key, EvaluationAnswers answers) => state = {...state, key: answers};

  void drop(String key) => state = {...state}..remove(key);
}

final evaluationDraftsProvider =
    NotifierProvider<EvaluationDrafts, Map<String, EvaluationAnswers>>(EvaluationDrafts.new, name: 'evaluationDrafts');
