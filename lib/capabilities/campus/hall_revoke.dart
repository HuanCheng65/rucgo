/// 撤回办事大厅的申请。发起申请要用户自己看过表再交：应用用 page.open 打开 `hall.apply`。
library;

import '../../state/dependencies.dart';
import '../../state/hall.dart';
import '../../systems/hall/hall.dart';
import '../capability.dart';
import 'common.dart';

List<Capability> hallRevokeCapabilities(CampusData data) {
  Future<HallApplication> application(Map<String, Object?> a) async {
    final id = a.need<num>('id').toInt();
    final all = await (await data.read(hallRepositoryProvider)).applications(pageSize: hallApplicationsPageSize);
    final found = all.where((x) => x.instId == id).firstOrNull ?? (throw invalid('没有申请 $id'));
    if (!found.revocable) throw refused('这条申请现在不能撤回（${found.statusText}）');
    return found;
  }

  return [
    Capability(
      name: 'hall.applications.revoke',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'hall:revoke',
      verb: '撤回申请',
      destructive: true,
      description: '撤回一条还在审批的申请 {id}（id 来自 hall.applications.list，revocable 为 true 的才能撤回），'
          '用户在确认卡上点头才撤回，撤回后要重新提交。',
      summarize: (a) => school(() async {
        final x = await application(a);
        return '撤回「${x.name}」，${dayText(x.created)}提交，现在${x.node == null ? x.statusText : '在「${x.node}」'}。撤回后要重新提交。';
      }),
      run: (caller, a) async {
        final x = await school(() => application(a));
        final repo = await school(() => data.read(hallRepositoryProvider));
        await data.change(() => repo.revoke(x.instId), stale: [hallApplicationsProvider, hallCountsProvider]);
        return null;
      },
    ),
  ];
}
