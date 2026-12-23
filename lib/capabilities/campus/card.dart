/// 校园卡、宿舍电量、缴费与发放。金额一律是分。付款一类不开放，挂失见 card_loss.dart。
library;

import '../../plugins/record_services.dart' show financeData;
import '../../state/plugged.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart' show TradeKind;
import '../capability.dart';
import 'common.dart';

List<Capability> cardCapabilities(CampusData data) => [
      Capability(
        name: 'card.account.get',
        version: 1,
        consequence: Consequence.read,
        scope: 'card:read',
        description: '校园卡：{balance, status, validUntil, lastTradeAt}。balance 单位分。',
        run: (caller, a) => school(() async {
          final c = await data.get(cardAccountProvider.future);
          return {
            'balance': c.balance,
            'status': c.statusLabel,
            'validUntil': ymd(c.validUntil),
            'lastTradeAt': switch (c.lastTradeAt) { final d? => local(d), null => null },
          };
        }),
      ),
      Capability(
        name: 'card.trades.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'card:read',
        description: '某月（month: YYYY-MM，默认本月）的校园卡流水：[{at, merchant, kind, amount}]，'
            'amount 单位分，支出为负。',
        run: (caller, a) {
          final month = monthArg(a);
          return school(() async => [
                for (final t in await data.get(monthTradesProvider((month, TradeKind.all)).future))
                  {'at': local(t.at), 'merchant': t.merchant, 'kind': t.kind, 'amount': t.amount},
              ]);
        },
      ),
      Capability(
        name: 'card.bills.monthly',
        version: 1,
        consequence: Consequence.read,
        scope: 'card:read',
        description: '某月（month: YYYY-MM，默认本月）按类别汇总的消费：{total, items: [{category, amount}]}，单位分。',
        run: (caller, a) {
          final month = monthArg(a);
          return school(() async {
            final b = await data.get(monthlyBillProvider('${month.year}-${two(month.month)}').future);
            return {
              'total': b.total,
              'items': [for (final i in b.items) {'category': i.category, 'amount': i.amount}],
            };
          });
        },
      ),
      Capability(
        name: 'card.dorm.get',
        version: 1,
        consequence: Consequence.read,
        scope: 'card:read',
        description: '绑定的宿舍与剩余电量：{building, room, kwh, pricePerKwh}。没绑宿舍时 building、room 为 null；'
            '电量取不到时 kwh 为 null。',
        run: (caller, a) => school(() async {
          final d = await data.get(dormPowerProvider.future);
          return {
            'building': d.dorm?.building.name,
            'room': d.dorm?.room.number,
            'kwh': d.power?.kwh,
            'pricePerKwh': d.power?.pricePerKwh,
          };
        }),
      ),
      Capability(
        name: 'finance.records.list',
        version: 1,
        consequence: Consequence.read,
        scope: 'finance:read',
        description: '缴费与发放记录：{fees: [{year, item, due, paid, owed}], payouts: [{year, month, name, category, '
            'gross, tax, net, recordedOn}]}，金额单位分。',
        run: (caller, a) => school(() async {
          final r = await data.withContainer(
            (c) => c.plugged(financeData, null, c.read(financeRepositoryProvider).fetch()),
          );
          return {
            'fees': [
              for (final f in r.fees) {'year': f.year, 'item': f.item, 'due': f.due, 'paid': f.paid, 'owed': f.owed},
            ],
            'payouts': [
              for (final m in r.payouts)
                for (final p in m.payouts)
                  {
                    'year': p.year,
                    'month': p.month,
                    'name': p.name,
                    'category': p.category,
                    'gross': p.gross,
                    'tax': p.tax,
                    'net': p.net,
                    'recordedOn': ymd(p.recordedOn),
                  },
            ],
          };
        }),
      ),
    ];
