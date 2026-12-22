/// 活动报名与取消。能不能报、按钮叫什么都以学校此刻给的为准。
library;

import '../../actions/campus.dart';
import '../../actions/statement.dart';
import '../../state/campus_actions.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activity.dart';
import '../capability.dart';
import 'common.dart';

List<Capability> activityRegistrationCapabilities(CampusData data) {
  int idOf(Map<String, Object?> a) => a.need<num>('id').toInt();

  Future<RegistrationState> state(int id) async => (await data.read(activitiesRepositoryProvider)).registration(id);

  Future<(ActivityDetail, RegistrationState, String phone)> joining(int id) async {
    final repo = await data.read(activitiesRepositoryProvider);
    final detail = await repo.detail(id);
    final s = await repo.registration(id);
    checkJoinActivity(detail, s);
    final phone = await repo.contactPhone() ?? (throw noContactPhone);
    return (detail, s, phone);
  }

  Future<(ActivityDetail, int registration)> leaving(int id) async {
    final registration = checkLeaveActivity(await state(id));
    return (await (await data.read(activitiesRepositoryProvider)).detail(id), registration);
  }

  return [
    Capability(
      name: 'activities.registration.get',
      version: 1,
      consequence: Consequence.read,
      scope: 'activities:read',
      description: '一个活动 {id} 现在能不能报名：{canRegister, canCancel, label, note}。label 是学校按钮上的字（「报名」'
          '「名额已满」），note 是学校的说明；canCancel 为 true 是已报名、还能取消。要传材料、团队报名的两个都是 false。',
      run: (caller, a) {
        final id = idOf(a);
        return school(() async {
          final s = await state(id);
          return {
            'canRegister': s.action == RegistrationAction.register,
            'canCancel': s.action == RegistrationAction.cancel && s.registrationId != null,
            'label': s.label,
            'note': registrationNote(s),
          };
        });
      },
    ),
    Capability(
      name: 'activities.register',
      version: 1,
      consequence: Consequence.reversible,
      scope: 'activities:join',
      verb: '报名',
      description: '报名一个活动 {id}，用户在确认卡上点头才报。用学务中心登记的手机号。返回 {message}，是学校的答复。'
          '名额已满等报 school_error，只能团队报名、没登记手机号等报 not_available。',
      summarize: (a) {
        final id = idOf(a);
        return school(() async {
          final (d, s, phone) = await joining(id);
          return joinActivityStatement(d, s, phone).card;
        });
      },
      run: (caller, a) async {
        final id = idOf(a);
        final (detail, _, _) = await school(() => joining(id));
        final actions = await data.read(campusActionsProvider);
        final message = await data.change(() => actions.joinActivity(id, detail: detail));
        return {'message': message.trim()};
      },
    ),
    Capability(
      name: 'activities.cancel',
      version: 1,
      consequence: Consequence.irreversible,
      scope: 'activities:join',
      verb: '取消报名',
      destructive: true,
      description: '取消一个活动 {id} 的报名，用户在确认卡上点头才取消。返回 {message}，是学校的答复。',
      summarize: (a) {
        final id = idOf(a);
        return school(() async {
          final (d, _) = await leaving(id);
          return leaveActivityStatement(d.name, When.span(d.begin, d.end)).card;
        });
      },
      run: (caller, a) async {
        final id = idOf(a);
        final (_, registration) = await school(() => leaving(id));
        final actions = await data.read(campusActionsProvider);
        final message = await data.change(() => actions.leaveActivity(registration));
        return {'message': message.trim()};
      },
    ),
  ];
}
