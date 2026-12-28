/// 网上办事大厅的数据：计数、事项目录、我的申请、处理记录、通知消息，以及申请
/// 状态的变化（「看过的」游标，见 [WatchedSource]）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/hall/engine.dart';
import '../systems/hall/form.dart';
import '../systems/hall/form_draft.dart';
import '../systems/hall/hall.dart';
import '../systems/hall/hall_repository.dart';
import '../systems/watch.dart';
import 'campus_actions.dart';
import 'dependencies.dart';
import 'grade_watch.dart';
import 'snapshots.dart';
import 'sources.dart';
import 'plugged.dart';

HallRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(hallRepositoryProvider);
}

/// 未读消息与待办的条数。标已读之后作废。
final hallCountsProvider = FutureProvider<HallCounts>(
  (ref) => _repo(ref).counts(),
  name: 'hallCounts',
);

/// 当前身份能办的事项目录：[school] 是学校列着哪些，[matters] 是套过插件的，访问量高的在前。要重取就作废它。
final hallCatalogProvider = FutureProvider<({Set<HallMatterRef> school, List<HallMatter> matters})>((ref) async {
  bool listed(HallMatter m) => m is! HallReserveMatter || m.listed;
  final fetched = _repo(ref).matters();
  final matters = await ref.plugged(hallMattersData, null, fetched);
  return (
    school: {for (final m in await fetched) if (listed(m)) m.ref},
    matters: [for (final m in matters) if (listed(m)) m]..sort((a, b) => b.views.compareTo(a.views)),
  );
}, name: 'hallCatalog');

/// 目录里的事项。
final hallMattersProvider = FutureProvider<List<HallMatter>>(
  (ref) async => (await ref.watch(hallCatalogProvider.future)).matters,
  name: 'hallMatters',
);

/// 把首页各栏引用的事项换成目录里的事项。首页各栏与目录同按当前身份给出，引用到
/// 目录里没有的事项说明两边对不上，报错而不是少列一项。应用从目录里去掉的，这里也不列。
List<HallMatter> _resolve(
  ({Set<HallMatterRef> school, List<HallMatter> matters}) catalog,
  List<HallMatterRef> refs,
  String what,
) {
  final byRef = {for (final m in catalog.matters) m.ref: m};
  return [
    for (final r in refs)
      if (byRef[r] case final matter?)
        matter
      else if (!catalog.school.contains(r))
        throw StateError('$what 引用的事项 ${r.reserve ? '预约 ' : ''}${r.id} 不在目录里'),
  ];
}

/// 办事大厅首页：按人群推荐的三栏（学生服务、教工服务、便民服务）与专题服务。
typedef HallHome = ({List<List<HallMatter>> crowds, List<HallMatter> topics});

final hallHomeProvider = FutureProvider<HallHome>((ref) async {
  final repo = _repo(ref);
  final catalog = await ref.watch(hallCatalogProvider.future);
  final (students, staff, everyone, topics) =
      await (repo.crowd(1), repo.crowd(2), repo.crowd(3), repo.topics()).wait;
  return (
    crowds: [
      _resolve(catalog, students, '学生服务'),
      _resolve(catalog, staff, '教工服务'),
      _resolve(catalog, everyone, '便民服务'),
    ],
    topics: _resolve(catalog, topics, '专题服务'),
  );
}, name: 'hallHome');

/// 各分类与其中的事项（全部事项页）。
final hallTagsProvider = FutureProvider.autoDispose<List<({HallTag tag, List<HallMatter> matters})>>((ref) async {
  final catalog = await ref.watch(hallCatalogProvider.future);
  final tags = await _repo(ref).tags();
  return [for (final t in tags) (tag: t, matters: _resolve(catalog, t.matters, '分类「${t.name}」'))];
}, name: 'hallTags');

/// 一个专题。
final hallTopicProvider = FutureProvider.autoDispose.family<HallTopic, int>(
  (ref, id) => _repo(ref).topic(id),
  name: 'hallTopic',
);

/// 我的申请取多少条。
///
/// 一次取够，不做翻页：申请是一个人自己发起的，一学期也就几条；还在办的总是最新
/// 的几条，监视状态变化只看这一页就够。取满了说明可能还有更早的，界面据此给出
/// 「在网页中查看全部」。
const hallApplicationsPageSize = 50;

final hallApplicationsProvider = FutureProvider<List<HallApplication>>(
  (ref) => ref.plugged(
    applicationsData,
    null,
    ref.source(Sources.hallApplications, () => _repo(ref).applications(pageSize: hallApplicationsPageSize),
        snapshot: hallApplicationsCodec, plugs: const [applicationsData]),
  ),
  name: Sources.hallApplications.name,
);

/// 一条申请的处理记录。
final hallLogProvider = FutureProvider.autoDispose.family<List<HallLogEntry>, HallApplication>(
  (ref, application) => _repo(ref).log(application),
  name: 'hallLog',
);

/// 一条申请提交了的表单。
final hallApplicationFormsProvider =
    FutureProvider.autoDispose.family<List<FilledHallForm>, HallApplication>(
  (ref, application) => _repo(ref).applicationForms(application),
  name: 'hallApplicationForms',
);

/// 发起一个表单事项要的东西。不随页面留着：每次进来都按当时的身份与权限重取。
///
/// 分步骤的事项在这里换步：每一步提交后重取，服务端给的就是下一步。
final hallLaunchProvider =
    AsyncNotifierProvider.autoDispose.family<HallLaunchState, HallLaunch, ({HallFormMatter matter, int? reserveId})>(
  HallLaunchState.new,
  name: 'hallLaunch',
);

/// 这一步已经交上去了，下一步的发起数据没取到。
class HallNextStepFailed implements Exception {
  const HallNextStepFailed(this.cause);

  final Object cause;

  @override
  String toString() => 'HallNextStepFailed($cause)';
}

class HallLaunchState extends AsyncNotifier<HallLaunch> {
  HallLaunchState(this.target);

  /// 办哪个事项；从预约进来的带着预约号。
  final ({HallFormMatter matter, int? reserveId}) target;

  HallFormMatter get matter => target.matter;

  /// 已经取到的不因为重新登录而重取：填到一半登录过期、登录回来，重取会换掉整张表，
  /// 填的内容就没了。还没取到的（多半就是在等登录）登录后重取。
  @override
  Future<HallLaunch> build() {
    ref.listen(signInEpochProvider, (_, _) {
      if (state.error is HallNextStepFailed) {
        loadNext();
      } else if (!state.hasValue) {
        ref.invalidateSelf();
      }
    });
    return ref.watch(hallRepositoryProvider).launch(matter, reserveId: target.reserveId);
  }

  /// 提交当前这一步，交上就删掉它的本机草稿。还有下一步时换成下一步，返回
  /// [HallSubmitOutcome.nextStep]。
  ///
  /// 抛错只说明没交成：下一步取不到不从这里抛，见 [loadNext]，否则已经交了的一步会被再交一遍。
  Future<HallSubmitOutcome> submit(Map<int, Map<String, Object?>> formData) async {
    final launch = state.requireValue;
    final outcome = await ref.read(campusActionsProvider).submitHall(launch, formData);
    unawaited(ref.read(hallDraftsProvider.notifier).remove(launch));
    if (outcome == HallSubmitOutcome.nextStep) await loadNext();
    return outcome;
  }

  /// 取下一步，只取，不提交。取不到时状态是 [HallNextStepFailed]，页面给「重试」再来这里。
  Future<void> loadNext() async {
    if (state.hasError) state = const AsyncLoading();
    final next =
        await AsyncValue.guard(() => ref.read(hallRepositoryProvider).launch(matter, reserveId: target.reserveId));
    if (!ref.mounted) return;
    state = switch (next) {
      AsyncError(:final error, :final stackTrace) => AsyncError(HallNextStepFailed(error), stackTrace),
      _ => next,
    };
  }

  /// 退回上一步：先把这一步存一下（不检查），再取上一步。填的已经存在学校那边，退回来会
  /// 带着，本机的草稿不再用。
  Future<void> back(Map<int, Map<String, Object?>> formData) async {
    final repo = ref.read(hallRepositoryProvider);
    final launch = state.requireValue;
    await ref.read(campusActionsProvider).saveHallStep(launch, formData);
    unawaited(ref.read(hallDraftsProvider.notifier).remove(launch));
    state = AsyncData(await repo.launch(matter, back: true, reserveId: target.reserveId));
  }
}

/// 正在填的这一步：草稿（含规则引擎）跟着这次发起（这一步的 [HallLaunch]）走，不跟
/// 着页面。页面被重建、或安卓返回手势这类情形下被整个重新挂载时，拿到的还是同一份
/// 草稿：填过的不丢，须知不重弹。页面真正关掉、没人再听时释放引擎。
///
/// 引擎起不来（脚本加载失败 [HallEngineError]，或安卓上 QuickJS 动态库载不进的
/// `ArgumentError`）时给出原因，由页面转网页。
final hallDraftProvider = FutureProvider.autoDispose.family<({HallDraft? draft, Object? failure}), HallLaunch>(
  (ref, launch) async {
    final sources = await ref.watch(hallEngineSourcesProvider.future);
    final HallDraft draft;
    try {
      draft = await HallDraft.start(
        await ref.read(hallEngineStarterProvider)(sources),
        [for (final f in launch.forms) f.form as HallForm],
        {for (final f in launch.forms) (f.form as HallForm).id: f.prefill},
        appId: launch.appId,
        env: {if (launch.reserveId case final int id) 'reserve_id': '$id'},
      );
    } on HallEngineError catch (error) {
      return (draft: null, failure: error);
    } on ArgumentError catch (error) {
      return (draft: null, failure: error);
    }
    // 引擎还在起的时候页面就关了：没人会再用它，直接关掉。
    if (!ref.mounted) {
      draft.dispose();
      return (draft: null, failure: null);
    }
    ref.onDispose(draft.dispose);
    return (draft: draft, failure: null);
  },
  name: 'hallDraft',
);

/// 本机草稿存在哪个键下，见 [HallDrafts]。
const hallDraftsKey = 'hall.drafts';

/// 办理表单的本机草稿：填到一半离开时存下，下次打开同一个事项时填回去，提交成功后
/// 删掉。只存在本机，不向学校提交任何东西。
class HallDrafts extends Notifier<Map<String, List<HallSavedField>>> {
  /// 最多留几份，旧的先丢：从预约进来的按预约号各存一份，不会再打开的没有别的时机删。
  static const _keep = 20;

  /// 哪一次办理。从预约进来的与单独发起的分开存。
  static String keyOf(HallLaunch launch) =>
      launch.reserveId == null ? '${launch.appId}' : '${launch.appId}:${launch.reserveId}';

  @override
  Map<String, List<HallSavedField>> build() {
    final text = ref.watch(preferencesProvider).getString(hallDraftsKey);
    if (text == null) return const {};
    return {
      for (final MapEntry(:key, :value) in (jsonDecode(text) as Map<String, dynamic>).entries)
        key: [for (final f in value as List) HallSavedField.fromJson(f as Map<String, dynamic>)],
    };
  }

  Future<void> save(HallLaunch launch, List<HallSavedField> fields) {
    final key = keyOf(launch);
    final next = {...state}..remove(key);
    next[key] = fields;
    while (next.length > _keep) {
      next.remove(next.keys.first);
    }
    return _write(next);
  }

  Future<void> remove(HallLaunch launch) async {
    final key = keyOf(launch);
    if (state.containsKey(key)) await _write({...state}..remove(key));
  }

  Future<void> _write(Map<String, List<HallSavedField>> next) {
    state = next;
    return ref.read(preferencesProvider).setString(
          hallDraftsKey,
          jsonEncode({
            for (final MapEntry(:key, :value) in next.entries) key: [for (final f in value) f.toJson()],
          }),
        );
  }
}

final hallDraftsProvider =
    NotifierProvider<HallDrafts, Map<String, List<HallSavedField>>>(HallDrafts.new, name: 'hallDrafts');

/// 怎么起规则引擎。应用里起在后台 isolate；界面测试的时钟是假的，等不到别的
/// isolate 的回信，换成在当前 isolate 里执行的。
final hallEngineStarterProvider =
    Provider<Future<HallEngine> Function(HallEngineSources)>((ref) => HallEngine.spawn, name: 'hallEngineStarter');

/// 地区栏的省市区，取一次就留着。
final hallRegionsProvider = FutureProvider<List<RegionNode>>((ref) => _repo(ref).regions(), name: 'hallRegions');

/// 国家栏的国家，取一次就留着。
final hallCountriesProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) => _repo(ref).countries(), name: 'hallCountries');

/// 规则引擎要加载的脚本，从资源包读一次就留着。
final hallEngineSourcesProvider = FutureProvider<HallEngineSources>((ref) async {
  final bundle = rootBundle;
  return HallEngineSources(
    moment: await bundle.loadString('assets/hall/moment.min.js'),
    pinyin: await bundle.loadString('assets/hall/pinyin-pro.js'),
    engine: await bundle.loadString('assets/hall/form_engine.js'),
  );
}, name: 'hallEngineSources');

/// 通知消息，一次一页，往下翻再取。
class HallMessages extends AsyncNotifier<HallMessagePage> {
  static const pageSize = 20;

  @override
  Future<HallMessagePage> build() => _repo(ref).messages(pageSize: pageSize);

  /// 再取一页，接在后面。已经取完时不做事。
  ///
  /// 取失败就抛给调用方，已有的那些照旧留着：翻页失败不该把已经看到的消息也
  /// 换成一张报错卡片。
  Future<void> more() async {
    final current = state.requireValue;
    if (current.messages.length >= current.total) return;
    final next = current.messages.length ~/ pageSize + 1;
    final page = await ref.read(hallRepositoryProvider).messages(page: next, pageSize: pageSize);
    state = AsyncData(HallMessagePage(
      messages: [...current.messages, ...page.messages],
      // 总数说还有、取回来却是空的：以取到的为准，否则翻到底会一直取下去。
      total: page.messages.isEmpty ? current.messages.length : page.total,
    ));
  }

  /// 标为已读，就地改这一条，并让未读计数重取。
  Future<void> markRead(HallMessage message) async {
    await ref.read(hallRepositoryProvider).markRead(message);
    final current = state.value;
    if (current != null) {
      state = AsyncData(HallMessagePage(
        messages: [
          for (final m in current.messages)
            m.id == message.id ? m.markedRead() : m,
        ],
        total: current.total,
      ));
    }
    ref.invalidate(hallCountsProvider);
  }
}

final hallMessagesProvider =
    AsyncNotifierProvider<HallMessages, HallMessagePage>(HallMessages.new, name: 'hallMessages');

/// 申请的「看过的」游标：打开「我的申请」时前移。以后的进度推送用 `notified`。
const hallSeenCursor = 'seen';
const hallNotifiedCursor = 'notified';
final hallWatchKeys = {
  PrefsWatchStore.key('hall', hallSeenCursor),
  PrefsWatchStore.key('hall', hallNotifiedCursor),
};

final hallSourceProvider = Provider<WatchedSource<HallApplication>>(
  (ref) => WatchedSource('hall', PrefsWatchStore(ref.watch(preferencesProvider))),
);

/// 上次看「我的申请」以来新出现的、状态或节点变了的申请。
final hallChangesProvider = FutureProvider<Changes<HallApplication>>((ref) async {
  final applications = await ref.watch(hallApplicationsProvider.future);
  return ref.watch(hallSourceProvider).changes(applications, hallSeenCursor);
}, name: 'hallChanges');

/// 有了结果、值得提醒的申请：状态或环节变了的，以及新出现时已经办结的（例如
/// 在网页上提交、很快就批了的）。**自己刚提交、还在办的新申请不算**：那是自己
/// 刚做的事，不是消息。
final hallUpdatesProvider = FutureProvider<List<HallApplication>>((ref) async {
  final changes = await ref.watch(hallChangesProvider.future);
  return worthTelling(changes);
}, name: 'hallUpdates');

/// 见 [hallUpdatesProvider]。后台发通知用同一条规矩。
List<HallApplication> worthTelling(Changes<HallApplication> changes) =>
    [...changes.changed, for (final a in changes.added) if (!a.ongoing) a];

/// 看过我的申请了：把「看过的」前移到现在的样子。「推送过的」一起前移：在 App 里
/// 看到了，后台就不必再为它发通知。
Future<void> markHallSeen(WidgetRef ref) async {
  final applications = await ref.read(hallApplicationsProvider.future);
  final source = ref.read(hallSourceProvider);
  await source.advance(applications, hallSeenCursor);
  await source.advance(applications, hallNotifiedCursor);
  ref.invalidate(hallChangesProvider);
  ref.read(seenRevisionProvider.notifier).bump();
}
