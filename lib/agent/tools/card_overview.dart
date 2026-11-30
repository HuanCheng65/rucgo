import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'format.dart';

/// 校园卡余额、近期消费、绑定宿舍的电量。
class CardOverviewTool extends AgentTool {
  const CardOverviewTool();

  /// 近期消费列几笔。
  static const tradeCount = 10;

  static const _parts = {'balance', 'trades', 'power'};

  @override
  String get name => 'card_overview';

  @override
  String get description => '查校园卡与宿舍电量。问「卡里还有多少钱」「这个月花了多少」「最近在哪消费」「宿舍还有多少电」时用。'
      'include 可选 balance 余额、trades 本月流水、power 宿舍电量，不给就全要。'
      '金额单位是元。电量是 App 里绑定的那间宿舍；没绑定时会说明。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'include': {
            'type': 'array',
            'items': {'type': 'string', 'enum': _parts.toList()},
            'description': '只要其中几项时给出',
          },
        },
      };

  @override
  Set<String> get sites => {Sites.smartcard};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CardTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final parts = args.choices('include', _parts) ?? _parts;
    final data = context.data;
    final result = <String, Object?>{};
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};
    final counts = <DataKind, int>{};
    int? balance;
    String? dorm;
    double? kwh;

    if (parts.contains('balance')) {
      try {
        final account = await data.cardAccount();
        balance = account.balance;
        result['balance'] = {'id': context.refs.name('bal', 'card'), 'amount': yuan(account.balance)};
        if (account.statusLabel.isNotEmpty) result['card_status'] = account.statusLabel;
        counts[DataKind.balance] = 1;
      } on Object catch (error) {
        missing.add(failureEntry('余额', error));
        missingKinds.add(DataKind.balance);
      }
    }

    if (parts.contains('trades')) {
      try {
        final trades = await data.monthTrades();
        final spent = trades.where((t) => t.amount < 0).fold<int>(0, (sum, t) => sum - t.amount);
        result['this_month'] = {
          'spent': yuan(spent),
          'count': trades.length,
          'recent': [
            for (final t in trades.take(tradeCount))
              {'time': '${ymd(t.at)} ${hm(t.at)}', 'merchant': t.merchant, 'amount': yuan(t.amount), 'kind': t.kind},
          ],
        };
        counts[DataKind.trades] = trades.length;
      } on Object catch (error) {
        missing.add(failureEntry('本月流水', error));
        missingKinds.add(DataKind.trades);
      }
    }

    if (parts.contains('power')) {
      try {
        final power = await data.dormPower();
        final room = power.dorm;
        if (room == null) {
          result['power'] = {'note': 'App 里还没有绑定宿舍。可以在回答里用 <open to="power"/> 放电费页，让用户去绑定。'};
        } else {
          dorm = '${room.building.name} ${room.room.number}';
          kwh = power.power!.kwh;
          result['power'] = {'id': context.refs.name('pw', 'dorm'), 'dorm': dorm, 'kwh': kwh};
          counts[DataKind.power] = 1;
        }
      } on Object catch (error) {
        missing.add(failureEntry('宿舍电量', error));
        missingKinds.add(DataKind.power);
      }
    }

    if (missing.isNotEmpty) result['missing'] = missing;
    final items = <String, ViewItem>{
      if (balance != null) context.refs.name('bal', 'card'): BalanceItem(balance),
      if (dorm != null && kwh != null) context.refs.name('pw', 'dorm'): PowerItem(dorm: dorm, kwh: kwh),
    };
    if (items.isNotEmpty) result['view'] = viewLine(ViewLayout.compare, items.keys.toList());
    return ToolOutput(
      items: items,
      data: result,
      counts: counts,
      missing: missingKinds,
      cards: [
        if (balance != null || kwh != null) BalanceCard(balance: balance, dorm: dorm, kwh: kwh),
      ],
    );
  }
}

/// 以分计的金额写成元，如 `-12.50`。
String yuan(int cents) {
  final sign = cents < 0 ? '-' : '';
  final abs = cents.abs();
  return '$sign${abs ~/ 100}.${two(abs % 100)}';
}
