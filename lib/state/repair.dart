/// 报修：三张表的定义与个人信息、我的报修、每单的详情，以及本机的草稿与上次的地点。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../plugins/record_services.dart';
import '../systems/repair/repair.dart';
import '../systems/repair/repair_repository.dart';
import '../systems/watch.dart';
import 'dependencies.dart';
import 'grade_watch.dart';
import 'sources.dart';
import 'plugged.dart';

final repairRepositoryProvider = Provider<RepairRepository>(
  (ref) => RepairRepository(ref.watch(sessionManagerProvider), ref.watch(downloadsProvider)),
  name: 'repair',
);

RepairRepository _repo(Ref ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(repairRepositoryProvider);
}

/// 一张表的定义。学校改表的时候少，取一次就留着；详情页也要它来认栏目。
final repairFormProvider = FutureProvider.family<RepairForm, RepairKind>(
  (ref, kind) => _repo(ref).form(kind),
  name: 'repairForm',
);

/// 填一张表要的三样：定义、个人信息（预填与身份栏）、提交的去向。
typedef RepairSetup = ({RepairForm form, RepairIdentity identity, RepairRoute route});

final repairSetupProvider = FutureProvider.autoDispose.family<RepairSetup, RepairKind>((ref, kind) async {
  // 一前一后地取：并发的 `.wait` 出错时抛的是包了一层的 ParallelWaitError，会话失效
  // 就认不出来，页面给不出登录入口。
  final form = await ref.watch(repairFormProvider(kind).future);
  final identity = await _repo(ref).identity();
  final route = await _repo(ref).route(kind);
  return (form: form, identity: identity, route: route);
}, name: 'repairSetup');

/// 本人的报修单，新的在前。
final repairTicketsProvider = FutureProvider.autoDispose<List<RepairTicket>>(
  (ref) => ref.plugged(repairsData, null, ref.source(Sources.repairTickets, () async {
    final prefs = ref.read(preferencesProvider);
    final tickets = await _repo(ref).tickets();
    await prefs.setBool(RepairKeys.pending, tickets.any((t) => t.state == RepairState.processing));
    // 在网页上报过修的，在这里看到了也算。
    if (tickets.isNotEmpty && !(prefs.getBool(RepairKeys.submitted) ?? false)) {
      await prefs.setBool(RepairKeys.submitted, true);
      if (ref.mounted) ref.invalidate(repairSubmittedProvider);
    }
    return tickets;
  }, plugs: const [repairsData])),
  name: Sources.repairTickets.name,
);

/// 一单的进度与填写的内容。列表行的称呼（「无线网络 · 知行1号楼 532」）也从这里来。
final repairDetailProvider = FutureProvider.autoDispose.family<RepairDetail, RepairTicket>((ref, ticket) async {
  final form = await ref.watch(repairFormProvider(ticket.kind).future);
  return _repo(ref).detail(ticket, form);
}, name: 'repairDetail');

/// 一张照片的本地文件。
final repairPhotoProvider = FutureProvider.autoDispose.family<File, String>(
  (ref, stored) => _repo(ref).photo(stored),
  name: 'repairPhoto',
);

// ---------------------------------------------------------------------------
// 草稿与上次的地点
// ---------------------------------------------------------------------------

abstract final class RepairKeys {
  /// 草稿：表号 → [RepairValues] 的 JSON。
  static const drafts = 'repair.drafts';

  /// 上次提交时填的地点。
  static const lastPlace = 'repair.lastPlace';

  /// 报过修：在 App 里提交过，或者取到过自己的报修单。「今天」页只对这些人取报修单。
  static const submitted = 'repair.submitted';

  /// 上一次取到时，还有没有在办理中的。后台据此决定要不要取，见 [repairPending]。
  static const pending = 'repair.pending';

  static final all = {
    drafts,
    lastPlace,
    submitted,
    pending,
    PrefsWatchStore.key('repair', repairNotifiedCursor),
    PrefsWatchStore.key('repair', repairSeenCursor),
  };
}

// ---------------------------------------------------------------------------
// 办结通知
// ---------------------------------------------------------------------------

/// 报修单的「推送过的」游标：后台发过通知、或在报修页上看到过，就前移。
const repairNotifiedCursor = 'notified';

/// 报修单的「看过的」游标：在报修页上看到过就前移。「今天」页说的「报修有了结果」
/// 跟它比，后台发过通知的照样说，直到人打开报修页。
const repairSeenCursor = 'seen';

final repairSourceProvider = Provider<WatchedSource<RepairTicket>>(
  (ref) => WatchedSource('repair', PrefsWatchStore(ref.watch(preferencesProvider))),
);

/// 值得发通知的：状态变了、不再是办理中的（办结、退回、取消），以及新出现时已经
/// 不在办理中的（在网页上交、很快就办完的）。自己刚交、还在办的不算。
List<RepairTicket> repairNews(Changes<RepairTicket> changes) => [
      for (final t in changes.all)
        if (t.state != RepairState.processing) t,
    ];

/// 在报修页上看到了现在的样子：后台不必再为它们发通知，「今天」页也不再说。
Future<void> markRepairsSeen(WidgetRef ref, List<RepairTicket> tickets) async {
  final source = ref.read(repairSourceProvider);
  await source.advance(tickets, repairNotifiedCursor);
  await source.advance(tickets, repairSeenCursor);
  ref.read(seenRevisionProvider.notifier).bump();
}

/// 还有没办完的报修，后台要接着查。升级前没记过的，按报没报过修算。
bool repairPending(SharedPreferencesWithCache prefs) =>
    prefs.getBool(RepairKeys.pending) ?? prefs.getBool(RepairKeys.submitted) ?? false;

/// 报过修，见 [RepairKeys.submitted]。
final repairSubmittedProvider = Provider<bool>(
  (ref) => ref.watch(preferencesProvider).getBool(RepairKeys.submitted) ?? false,
  name: 'repairSubmitted',
);

Future<void> rememberRepairSubmitted(WidgetRef ref) async {
  await ref.read(preferencesProvider).setBool(RepairKeys.pending, true);
  if (ref.read(repairSubmittedProvider)) return;
  await ref.read(preferencesProvider).setBool(RepairKeys.submitted, true);
  ref.invalidate(repairSubmittedProvider);
}

/// 本机的草稿。中途返回时存下，提交成功后删掉。
class RepairDrafts extends Notifier<Map<RepairKind, RepairValues>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  Map<RepairKind, RepairValues> build() {
    final text = ref.watch(preferencesProvider).getString(RepairKeys.drafts);
    if (text == null) return const {};
    final json = jsonDecode(text) as Map<String, dynamic>;
    return {
      for (final e in json.entries)
        RepairKind.ofFormId(int.parse(e.key))!: RepairValues.fromJson(e.value as Map<String, dynamic>),
    };
  }

  Future<void> save(RepairKind kind, RepairValues values) => _write({...state, kind: values});

  Future<void> remove(RepairKind kind) => _write({...state}..remove(kind));

  /// 撤销删除。删掉之后又新写了一份的，留新的。
  Future<void> restore(RepairKind kind, RepairValues values) async {
    if (!state.containsKey(kind)) await save(kind, values);
  }

  Future<void> _write(Map<RepairKind, RepairValues> next) async {
    state = next;
    await _prefs.setString(
      RepairKeys.drafts,
      jsonEncode({for (final e in next.entries) '${e.key.formId}': e.value.toJson()}),
    );
  }
}

final repairDraftsProvider =
    NotifierProvider<RepairDrafts, Map<RepairKind, RepairValues>>(RepairDrafts.new, name: 'repairDrafts');

/// 上次报修填的地点，地点栏的建议之一。
final repairLastPlaceProvider = Provider<String?>(
  (ref) => ref.watch(preferencesProvider).getString(RepairKeys.lastPlace),
  name: 'repairLastPlace',
);

Future<void> rememberRepairPlace(WidgetRef ref, String place) async {
  await ref.read(preferencesProvider).setString(RepairKeys.lastPlace, place);
  ref.invalidate(repairLastPlaceProvider);
}
