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
  String get description => '查校园卡与宿舍电量。问「卡里还有多少钱」「这个月花了多少」「上个月在哪花得最多」「最近在哪消费」「宿舍还有多少电」时用。'
      'include 可选 balance 余额、trades 流水、power 宿舍电量，不给就全要。'
      'month 是查哪个月的流水，YYYY-MM，不给就是本月；给了还按类别（餐饮、洗浴等）分出这个月的支出。'
      '流水里 spent 是支出合计，merchants 是支出最多的几处商户，recent 是最近几笔。'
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
          'month': {'type': 'string', 'description': '查哪个月的流水，YYYY-MM，如 2026-10；不给是本月'},
        },
      };

  @override
  Set<String> get sites => {Sites.smartcard};

  /// 支出最多的商户列几处。
  static const merchantCount = 8;

  /// 要查的那个月的头一天；不给是本月，为空。
  static DateTime? _month(ToolArgs args, DateTime today) {
    final text = args.string('month');
    if (text == null) return null;
    final m = RegExp(r'^(\d{4})-(\d{1,2})$').firstMatch(text);
    final month = m == null ? null : int.parse(m[2]!);
    if (m == null || month! < 1 || month > 12) {
      throw ToolArgumentError('month 应写成 YYYY-MM，如 2026-10，收到的是「$text」');
    }
    final first = DateTime(int.parse(m[1]!), month);
    if (first.isAfter(today)) throw ToolArgumentError('${m[1]}年$month月还没到，没有流水');
    return first.year == today.year && first.month == today.month ? null : first;
  }

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    try {
      return CardTopic(month: _month(args, context.today));
    } on ToolArgumentError {
      return const CardTopic();
    }
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final parts = args.choices('include', _parts) ?? _parts;
    final month = _month(args, context.today);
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
      final label = month == null ? '本月流水' : '${month.year}年${month.month}月的流水';
      try {
        final trades = month == null ? await data.monthTrades() : await data.tradesIn(month);
        final spending = trades.where((t) => t.amount < 0);
        final spent = spending.fold<int>(0, (sum, t) => sum - t.amount);
        final byMerchant = <String, (int, int)>{};
        for (final t in spending) {
          final (sum, n) = byMerchant[t.merchant] ?? (0, 0);
          byMerchant[t.merchant] = (sum - t.amount, n + 1);
        }
        final merchants = byMerchant.entries.toList()..sort((a, b) => b.value.$1.compareTo(a.value.$1));
        result[month == null ? 'this_month' : 'month_trades'] = {
          if (month != null) 'month': '${month.year}-${two(month.month)}',
          'spent': yuan(spent),
          'count': trades.length,
          if (merchants.length > 1)
            'merchants': [
              for (final e in merchants.take(merchantCount))
                {'merchant': e.key, 'spent': yuan(e.value.$1), 'times': e.value.$2},
            ],
          'recent': [
            for (final t in trades.take(tradeCount))
              {'time': '${ymd(t.at)} ${hm(t.at)}', 'merchant': t.merchant, 'amount': yuan(t.amount), 'kind': t.kind},
          ],
        };
        counts[DataKind.trades] = trades.length;
      } on Object catch (error) {
        missing.add(failureEntry(label, error));
        missingKinds.add(DataKind.trades);
      }
      if (month != null) {
        // 类别是学校账单页分好的，与流水是两个接口：取不到只缺这一项。
        try {
          final bill = await data.monthlyBill(month);
          final entry = (result['month_trades'] ??= <String, Object?>{'month': '${month.year}-${two(month.month)}'})
              as Map<String, Object?>;
          entry['by_category'] = [
            for (final item in bill.items) {'category': item.category, 'amount': yuan(item.amount)},
          ];
        } on Object catch (error) {
          missing.add(failureEntry('${month.year}年${month.month}月按类别的支出', error));
        }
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
