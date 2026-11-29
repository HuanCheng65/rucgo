/// 网上查询系统（wcsys6.0）里「学生缴费及发放查询」那一页的两张表。
///
/// 两个接口的回包形状相同：`{timer, total, <表名>: [行…]}`，字段是全大写的拼音缩写，
/// 金额以元为单位、是 JSON 数字。**表里夹着合计行**，以 `ISZJ == "1"` 标出：缴费表
/// 末尾一行「合计」，发放表每个月之后一行「11月合计」。`total` 把合计行也算在内。
///
/// 金额一律换成分，用整数运算：合计要与学校给的合计行逐分核对，浮点数做不到。
library;

/// 一个收费年度里的一项费用，如 2026 年度的学费。
class FeeItem {
  const FeeItem({
    required this.year,
    required this.item,
    required this.due,
    required this.paid,
    required this.refunded,
    required this.waived,
    required this.owed,
  });

  /// 收费年度，即入学那一年起算的学年开头那一年。
  final int year;

  /// 收费项目，去掉了编号前缀：「01/学费」→「学费」。
  final String item;

  /// 应收、实收、退费、减免、欠费，单位分。
  final int due;
  final int paid;
  final int refunded;
  final int waived;
  final int owed;

  /// 到 [now] 时是否已开始缴纳。
  ///
  /// 学校的欠费把以后学年的也算在内，而它在页面上写明「各学年度学费、住宿费应收
  /// 款，自该学年 8 月起缴纳，不需提前缴纳」。照这句话算：收费年度 [year] 从当年
  /// 8 月 1 日起才算该交。
  bool payableBy(DateTime now) => !now.isBefore(DateTime(year, 8));
}

/// 到 [now] 时已开始缴纳、尚未交清的合计，单位分。
int owedBy(List<FeeItem> fees, DateTime now) => fees
    .where((f) => f.payableBy(now))
    .fold(0, (sum, f) => sum + f.owed);

/// 一笔发放：奖学金、助学金、助教津贴、劳务费等。
class Payout {
  const Payout({
    required this.year,
    required this.month,
    required this.category,
    required this.project,
    required this.summary,
    required this.gross,
    required this.tax,
    required this.deduction,
    required this.net,
    required this.recordedOn,
  });

  /// 申报的年月。**不是到账的日子**：学校在申报当月月末把当月各笔汇总成一笔发放。
  final int year;
  final int month;

  /// 发放项目，去掉了全角括号里的备注：「助学金（备案通过后填报）」→「助学金」。
  final String category;

  /// 经费项目的名称，原样保留。
  final String project;

  /// 摘要，学校录入时写的说明；可能为空。
  final String summary;

  /// 应发、税额、扣款、实发，单位分。实发 = 应发 − 税额 − 扣款。
  final int gross;
  final int tax;
  final int deduction;
  final int net;

  /// 录入日期。
  final DateTime recordedOn;

  /// 列表里给人看的名字：经费项目去掉前后的归类与编号。
  ///
  /// 经费项目名是财务处的写法，前面挂着归类、后面挂着编号：
  /// 「(奖助金)学业奖学金（5811）(6707)」「（劳务费）计算机“101计划”」
  /// 「劳务费基于商用存内计算的向量检索系统」。归类已经在 [category] 里，编号对人
  /// 没有意义。摘要不合用：劳务费的摘要是「某老师某月发放劳务费」，说的是谁发的，
  /// 不是为什么发。去完是空的就用发放项目。
  String get name {
    final stripped = project
        .replaceFirst(RegExp(r'^\s*[（(][^（）()]*[）)]'), '')
        .replaceFirst(RegExp('^${RegExp.escape(category)}'), '')
        .replaceFirst(RegExp(r'(\s*[（(]\d+[）)])+\s*$'), '')
        .trim();
    return stripped.isEmpty ? category : stripped;
  }
}

/// 某个申报月份的全部发放。
class PayoutMonth {
  const PayoutMonth(this.year, this.month, this.payouts);

  final int year;
  final int month;

  /// 按录入日期从早到晚。
  final List<Payout> payouts;

  int get gross => payouts.fold(0, (sum, p) => sum + p.gross);
  int get tax => payouts.fold(0, (sum, p) => sum + p.tax);
  int get net => payouts.fold(0, (sum, p) => sum + p.net);
}

/// 缴费表的行，合计行除外。
///
/// 顺序照学校的：年度从晚到早，同一年度里按项目编号。
List<FeeItem> parseFees(Map<String, dynamic> body) {
  final rows = _rows(body, 'sfxx');
  return [
    for (final row in rows)
      if (!_isTotal(row))
        FeeItem(
          year: _int(row, 'SFQJDM'),
          item: _stripCode(_string(row, 'SFXMMC')),
          due: _cents(row, 'YJJE'),
          paid: _cents(row, 'SJJE'),
          refunded: _cents(row, 'TFJE'),
          waived: _cents(row, 'JMJE'),
          owed: _cents(row, 'QFJE'),
        ),
  ];
}

/// 发放表，按申报月份分组，月份从近到远。
///
/// 每个月都与学校给的「N月合计」行逐分核对应发、税额与实发。对不上说明某一行没
/// 读对，或者学校改了表的结构，直接抛：一份算错的收入比打不开更坏。
List<PayoutMonth> parsePayouts(Map<String, dynamic> body) {
  final rows = _rows(body, 'xsbzjlcmx');
  final byMonth = <(int, int), List<Payout>>{};
  final totals = <(int, int), Map<String, dynamic>>{};

  for (final row in rows) {
    final year = _int(row, 'NIAN');
    if (_isTotal(row)) {
      final label = _string(row, 'YUE');
      final match = RegExp(r'^(\d{1,2})月合计$').firstMatch(label);
      if (match == null) {
        throw FormatException('发放表里有一行认不出的合计：YUE=$label');
      }
      totals[(year, int.parse(match.group(1)!))] = row;
      continue;
    }

    final payout = Payout(
      year: year,
      month: _int(row, 'YUE'),
      category: _stripRemark(_string(row, 'FFXMMC')),
      project: _string(row, 'XMMC'),
      summary: _string(row, 'BZ'),
      gross: _cents(row, 'JE'),
      tax: _cents(row, 'FFJE'),
      deduction: _cents(row, 'KKJE'),
      net: _cents(row, 'SFJE'),
      recordedOn: _date(row, 'LRRQ'),
    );
    if (payout.gross - payout.tax - payout.deduction != payout.net) {
      throw FormatException('${payout.year}年${payout.month}月的一笔发放：'
          '应发 ${payout.gross} − 税额 ${payout.tax} − 扣款 ${payout.deduction} '
          '≠ 实发 ${payout.net}（单位分）');
    }
    byMonth.putIfAbsent((payout.year, payout.month), () => []).add(payout);
  }

  if (!_sameKeys(byMonth.keys, totals.keys)) {
    throw FormatException('发放表的月份与合计行对不上：'
        '明细 ${byMonth.keys.toList()}，合计 ${totals.keys.toList()}');
  }

  final months = [
    for (final MapEntry(key: (year, month), value: payouts) in byMonth.entries)
      PayoutMonth(year, month,
          payouts..sort((a, b) => a.recordedOn.compareTo(b.recordedOn))),
  ]..sort((a, b) => (b.year * 12 + b.month).compareTo(a.year * 12 + a.month));

  for (final month in months) {
    final total = totals[(month.year, month.month)]!;
    final expected = (
      _cents(total, 'JE'),
      _cents(total, 'FFJE'),
      _cents(total, 'SFJE'),
    );
    if ((month.gross, month.tax, month.net) != expected) {
      throw FormatException('${month.year}年${month.month}月的发放与合计行对不上：'
          '逐笔加起来是 ${(month.gross, month.tax, month.net)}，'
          '合计行是 $expected（应发、税额、实发，单位分）');
    }
  }
  return months;
}

/// 存进缓存的只留界面用得到的字段。
///
/// 回包里每一行都带着学号、银行卡号、录入人、流水号与凭证号，界面一样都不显示，
/// 也就不该落到磁盘上。
Map<String, dynamic> keepDisplayedFields(Map<String, dynamic> body, String table) {
  const kept = {
    'ISZJ', 'SFQJDM', 'SFXMMC', 'YJJE', 'SJJE', 'TFJE', 'JMJE', 'QFJE', //
    'NIAN', 'YUE', 'FFXMMC', 'XMMC', 'BZ', 'JE', 'FFJE', 'KKJE', 'SFJE', 'LRRQ',
  };
  return {
    'total': body['total'],
    table: [
      for (final row in _rows(body, table))
        {
          for (final MapEntry(:key, :value) in row.entries)
            if (kept.contains(key)) key: value,
        },
    ],
  };
}

List<Map<String, dynamic>> _rows(Map<String, dynamic> body, String table) {
  final rows = body[table];
  if (rows is! List) {
    throw FormatException('回包里没有 $table 数组，顶层键是 ${body.keys.toList()}');
  }
  final total = body['total'];
  if (total is! int || total != rows.length) {
    // 一次取全表（见仓库），条数对不上就是只取到了一页。
    throw FormatException('$table 有 ${rows.length} 行，total 却是 $total');
  }
  return [
    for (final row in rows)
      if (row is Map<String, dynamic>)
        row
      else
        throw FormatException('$table 里有一行不是对象：${row.runtimeType}'),
  ];
}

bool _isTotal(Map<String, dynamic> row) => switch (row['ISZJ']) {
      '0' => false,
      '1' => true,
      final other => throw FormatException('ISZJ 是 $other，只认 "0" 与 "1"'),
    };

String _string(Map<String, dynamic> row, String key) {
  final value = row[key];
  if (value is! String) {
    throw FormatException('$key 应是字符串，实际是 ${value.runtimeType}');
  }
  return value.trim();
}

int _int(Map<String, dynamic> row, String key) {
  final text = _string(row, key);
  final value = int.tryParse(text);
  if (value == null) throw FormatException('$key 不是整数：$text');
  return value;
}

int _cents(Map<String, dynamic> row, String key) {
  final value = row[key];
  if (value is! num) {
    throw FormatException('$key 应是数字，实际是 ${value.runtimeType}');
  }
  return (value * 100).round();
}

DateTime _date(Map<String, dynamic> row, String key) {
  final text = _string(row, key);
  final match = RegExp(r'^(\d{4})(\d{2})(\d{2})$').firstMatch(text);
  if (match == null) throw FormatException('$key 不是 yyyyMMdd：$text');
  return DateTime(int.parse(match.group(1)!), int.parse(match.group(2)!),
      int.parse(match.group(3)!));
}

/// 「01/学费」→「学费」。
String _stripCode(String name) => name.replaceFirst(RegExp(r'^\d+/'), '');

/// 「助学金（备案通过后填报）」→「助学金」。括号里是给经办人看的填报要求。
String _stripRemark(String name) => name.replaceFirst(RegExp(r'（[^（）]*）$'), '');

bool _sameKeys(Iterable<Object> a, Iterable<Object> b) {
  final left = a.toSet();
  final right = b.toSet();
  return left.length == right.length && left.containsAll(right);
}
