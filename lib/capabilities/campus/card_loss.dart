/// 校园卡挂失与解挂。付款、改密码、绑银行卡不在这里开放。
library;

import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../capability.dart';
import 'common.dart';

List<Capability> cardLossCapabilities(CampusData data) {
  // 状态每次现取：可能刚在别处改过。
  Future<CardHolder> holder() async => (await data.read(smartcardRepositoryProvider)).cardHolder();

  Future<CardHolder> expect({required bool lost}) async {
    final h = await holder();
    if (h.lost != lost) throw refused(lost ? '校园卡没有挂失' : '校园卡已挂失');
    return h;
  }

  Capability change({required bool cancel}) => Capability(
        name: cancel ? 'card.loss.cancel' : 'card.loss.report',
        version: 1,
        consequence: Consequence.reversible,
        scope: 'card:loss',
        verb: cancel ? '解挂' : '挂失',
        destructive: !cancel,
        description: cancel
            ? '解挂校园卡，用户在确认卡上点头才办，办完恢复消费。没有挂失时报 school_error。'
            : '挂失校园卡，用户在确认卡上点头才办，办完不能消费，可以再解挂。已挂失时报 school_error。',
        summarize: (a) => school(() async {
          final h = await expect(lost: cancel);
          final who = '校园卡（学工号${tail(h.serial)}）';
          return cancel ? '解挂$who，解挂后恢复消费。' : '挂失$who，挂失后不能消费，可以再解挂。';
        }),
        run: (caller, a) async {
          final h = await school(() => expect(lost: cancel));
          final repo = await school(() => data.read(smartcardRepositoryProvider));
          await data.change(() => cancel ? repo.cancelLoss(h) : repo.reportLoss(h), stale: [cardHolderProvider]);
          return null;
        },
      );

  return [
    Capability(
      name: 'card.loss.get',
      version: 1,
      consequence: Consequence.read,
      scope: 'card:read',
      description: '校园卡有没有挂失：{lost, status}。status 是学校给的状态原文。',
      run: (caller, a) => school(() async {
        final h = await holder();
        return {'lost': h.lost, 'status': h.status};
      }),
    ),
    change(cancel: false),
    change(cancel: true),
  ];
}
