import '../../systems/finance/finance.dart';
import '../../systems/finance/finance_repository.dart';
import '../results.dart';
import '../tool.dart';
import 'card_overview.dart' show yuan;
import 'format.dart';

/// 学费等缴费，与奖学金、助学金、助教津贴、劳务费等发放。来源是财务处「学生缴费及
/// 发放查询」，只在校园网里连得上；连不上时给上次存下的那份并说明。
class FinanceOverviewTool extends AgentTool {
  const FinanceOverviewTool();

  /// 不限年份时发放列最近几个月。
  static const recentMonths = 12;

  static const _parts = {'fees', 'payouts'};

  @override
  String get name => 'finance_overview';

  @override
  String get returns => '{fees: {year: number, item: string, due: string, paid: string, owed: string, note?: string}[], owed_now: string, payouts: {months: {month: string /* YYYY-MM */, net: string, items: {name: string, category: string, gross: string, tax?: string, net: string}[]}[], net_total: string}}（金额是元，字符串）';

  @override
  String get description => '''
查询学费等费用的缴纳情况，以及奖学金、助学金、津贴和劳务费的发放记录。金额单位是元。
- include：fees 缴费、payouts 发放；不传时都查。
- year、keyword：筛选发放记录，如 2026、「奖学金」。
发放的月份是学校申报的月份，不是到账日期。结果中有 stale 时，说明数据的查询时间。''';

  @override
  Map<String, Object?> get parameters => {
    'type': 'object',
    'properties': {
      'include': {
        'type': 'array',
        'items': {'type': 'string', 'enum': _parts.toList()},
        'description': '只需要其中一项时传入',
      },
      'year': {'type': 'integer', 'description': '只看这一年申报的发放，如 2026'},
      'keyword': {'type': 'string', 'description': '只看发放项目或名称里含这几个字的'},
    },
  };

  @override
  Set<String> get sites => {Sites.finance};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const FinanceTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final parts = args.choices('include', _parts) ?? _parts;
    final year = args.integer('year');
    final keyword = args.string('keyword');
    final data = context.data;

    FinanceRecord record;
    String? stale;
    try {
      record = await data.finance();
    } on Object catch (error) {
      final cached = await data.cachedFinance();
      if (cached == null) rethrow;
      record = cached;
      stale = '这次没取到（${describeFailure(error)}），以下是 ${ymd(cached.fetchedAt)} ${hm(cached.fetchedAt)} 取到的数据';
    }

    final result = <String, Object?>{'stale': ?stale};
    final counts = <DataKind, int>{};

    if (parts.contains('fees')) {
      result['fees'] = [
        for (final f in record.fees)
          {
            'year': f.year,
            'item': f.item,
            'due': yuan(f.due),
            'paid': yuan(f.paid),
            if (f.refunded != 0) 'refunded': yuan(f.refunded),
            if (f.waived != 0) 'waived': yuan(f.waived),
            'owed': yuan(f.owed),
            if (f.owed > 0 && !f.payableBy(context.now)) 'note': '${f.year}年8月起才需缴纳',
          },
      ];
      result['owed_now'] = yuan(owedBy(record.fees, context.now));
      counts[DataKind.fees] = record.fees.length;
    }

    if (parts.contains('payouts')) {
      bool wanted(Payout p) =>
          keyword == null || p.category.contains(keyword) || p.name.contains(keyword) || p.project.contains(keyword);
      final months = [
        for (final m in record.payouts)
          if (year == null || m.year == year)
            if ([
                  for (final p in m.payouts)
                    if (wanted(p)) p,
                ]
                case final ps when ps.isNotEmpty)
              PayoutMonth(m.year, m.month, ps),
      ];
      final shown = year == null && keyword == null ? months.take(recentMonths).toList() : months;
      final total = shown.fold<int>(0, (sum, m) => sum + m.net);
      result['payouts'] = {
        'year': ?year,
        'keyword': ?keyword,
        'months': [
          for (final m in shown)
            {
              'month': '${m.year}-${two(m.month)}',
              'net': yuan(m.net),
              'items': [
                for (final p in m.payouts)
                  {
                    'name': p.name,
                    'category': p.category,
                    'gross': yuan(p.gross),
                    if (p.tax != 0) 'tax': yuan(p.tax),
                    if (p.deduction != 0) 'deduction': yuan(p.deduction),
                    'net': yuan(p.net),
                    if (p.summary.isNotEmpty) 'summary': p.summary,
                  },
              ],
            },
        ],
        'net_total': yuan(total),
        if (shown.length < months.length) 'earlier_months': months.length - shown.length,
        if (months.isEmpty) 'note': '没有符合条件的发放记录',
      };
      counts[DataKind.payouts] = shown.fold(0, (n, m) => n + m.payouts.length);
    }

    return ToolOutput(data: result, counts: counts);
  }
}
