/// 助手里统一的学期写法。
///
/// 学校各系统的学期各写各的：本科教务的代码是「2026-2027-1」、名字是「2026-2027学年秋季
/// 学期」；研究生系统的代码是「20261」、名字是「2026-2027学年 第一学期」。模型拿不准该
/// 写哪种，就换着写法各查一次。所以给模型的学期一律用本科教务学期字典的代码：学年加
/// 序号，序号的含义见 [termSuffixes]。各工具在内部换回学校系统自己的写法。
///
/// 换算只按学校给的代码与名字，对不上的不硬套：统一代码为空，留着学校的原名。
library;

import '../systems/graduate/timetable.dart';

/// 统一代码末尾序号的含义，照本科教务学期字典（`JwPublicXnxq`）里的代码与名字：
/// `2026-2027-1`「2026-2027学年秋季学期」、`-2`「春季学期」、`-3`「2026-2027-寒假」、
/// `-4`「国际小学期」。研究生系统只见过第一、第二学期，分别对上 1 与 2。
const termSuffixes = {1: '秋季学期', 2: '春季学期', 3: '寒假', 4: '国际小学期'};

final _undergrad = RegExp(r'^\d{4}-\d{4}-[1-4]$');

/// [s] 是不是统一代码的写法。
bool isTermCode(String s) => _undergrad.hasMatch(s);
final _graduate = RegExp(r'^(\d{4})([12])$');

/// 本科教务学期字典里的一个学期的统一代码：字典的代码本来就是这个写法，序号不在
/// [termSuffixes] 里的为空。
String? undergradTermCode(Term term) => _undergrad.hasMatch(term.code) ? term.code : null;

/// 本科成绩里的学期名换成统一代码：在教务的学期字典里按名字找（两边是同一个系统给
/// 的名字）。字典里没有的为空。
String? undergradTermCodeOf(String name, List<Term> dictionary) {
  final hit = dictionary.where((t) => _bare(t.name) == _bare(name)).firstOrNull;
  return hit == null ? null : undergradTermCode(hit);
}

/// 研究生系统的学期换成统一代码：代码是学年开始那一年加序号（「20261」），名字里写着
/// 第几学期，两样都对得上才换（第一学期 → 1，第二学期 → 2）。别的（没见过的第三学期、
/// 暑期之类）为空。
String? graduateTermCode(Term term) {
  final m = _graduate.firstMatch(term.code);
  if (m == null) return null;
  final n = m[2]!;
  if (!_bare(term.name).contains(n == '1' ? '第一学期' : '第二学期')) return null;
  final year = int.parse(m[1]!);
  return '$year-${year + 1}-$n';
}

/// 研究生的本学期。研究生系统不标哪个是本学期，清单（新的在前）里的第一个可能是提前
/// 开放的下学期：按 [today] 取开学日（[start]，取课表的第一周星期一）已到的、开学最晚
/// 的那个。清单新的在前，所以就是第一个开学日已到的。最多看前 [lookahead] 个；都拿
/// 不到开学日（课表还没排）时才退回清单第一个。
Future<Term?> graduateCurrentTerm(
  List<Term> terms,
  DateTime today,
  Future<DateTime?> Function(Term) start, {
  int lookahead = 3,
}) async {
  final day = DateTime(today.year, today.month, today.day);
  for (final term in terms.take(lookahead)) {
    final monday = await start(term);
    if (monday != null && !monday.isAfter(day)) return term;
  }
  return terms.firstOrNull;
}

/// 学期名比较时不计空白：研究生的名字里「学年」与「第一学期」之间有个空格。
bool sameTermName(String a, String b) => _bare(a) == _bare(b);

String _bare(String s) => s.replaceAll(RegExp(r'\s'), '');

/// 本学期，写进每一问的 `<context>`。
class CurrentTerm {
  const CurrentTerm({required this.term, required this.code, required this.week});

  /// 学校系统的学期（代码是学校的写法）。
  final Term term;

  /// 统一代码，换不成时为空。
  final String? code;

  /// 今天是第几教学周。学期之外或推不出来为空。
  final int? week;
}
