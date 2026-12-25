/// 回答里的来源标注：模型在句末写 `[n_3]`，界面画成一个数字角标，点了看来源。
///
/// 认的写法比提示里教的宽：`[n_3]`、`[n_3][l_5]`、`[n_3, l_5]`、`【n_3】`、`[^n_3]`
/// 都算。括号里是别的编号（`[m_2]`）的也认成标注，只是不画：那是写错了的编号，露
/// 出来用户看不懂。
library;

import 'campus/session.dart';
import 'views.dart';

/// 一处标注：方括号（或全角方括号）里一个或几个编号。后面紧跟「(」的是 Markdown 链
/// 接，不算。
final citeMark = RegExp(
  r'(?:\[\^?|【)\s*([a-z]{1,3}_\d+(?:\s*[,，、;；]\s*[a-z]{1,3}_\d+)*)\s*(?:\]|】)(?!\()',
);

/// 能当来源的编号前缀：门户通知、搜索结果与邮件 n_、页面里的链接 l_、附件 f_。
const citablePrefixes = {'n', 'l', 'f'};

bool isCitable(String ref) => citablePrefixes.contains(ref.split('_').first);

/// 一处标注里的几个编号。
List<String> refsOf(RegExpMatch m) => m[1]!.split(RegExp(r'\s*[,，、;；]\s*'));

const _bare = r'([nlf]_\d+(?:\s*[,，、;；/]\s*[nlf]_\d+)*)';

/// 没加方括号的编号：表格里单独占一格的「n_3 / l_5」，圆括号里的「（n_3）」。
final _bareCell = RegExp('(?<=\\|)[ \\t]*$_bare[ \\t]*(?=\\||\$)', multiLine: true);
final _bareParens = RegExp('(?<!\\])[（(]\\s*$_bare\\s*[）)]');

/// 把没加方括号的编号换成 [citeMark] 的写法。没读过标注说明的 Agent（单独办事的）常这样写。
String normalizeCites(String text) {
  String marks(Match m) => [for (final ref in m[1]!.split(RegExp(r'\s*[,，、;；/]\s*'))) '[$ref]'].join();
  return text.replaceAllMapped(_bareCell, (m) => ' ${marks(m)} ').replaceAllMapped(_bareParens, marks);
}

/// 去掉全部标注：复制、记进对话原文时用。
String stripCites(String text) => normalizeCites(text).replaceAll(citeMark, '');

/// [text] 里标注到的来源，按编号。记下来，以后还能打开。
Map<String, ViewItem> citedItems(String text, Map<String, ViewItem> items) => {
      for (final m in citeMark.allMatches(normalizeCites(text)))
        for (final ref in refsOf(m))
          if (isCitable(ref))
            if (items[ref] case final item? when CitedSource.of(item) != null) ref: item,
    };

/// 一次回答引用到的来源，按第一次出现的先后编号 1、2、3。同一个网址（同一条通知）
/// 不论用哪个编号写都算同一个来源、同一个号。
class Citations {
  Citations._(this.sources, this._numbers);

  /// 从回答的正文排出编号。[lookup] 按编号找数据，找不到或不是来源的丢掉。[also]
  /// 是正文里没标、但要列进来源的编号（写在 `<open>` 里的网页与通知），排在标过的
  /// 后面。
  factory Citations.of(String text, ViewItem? Function(String id) lookup, {Iterable<String> also = const []}) {
    final sources = <CitedSource>[];
    final byKey = <String, int>{};
    final numbers = <String, int>{};
    void add(String ref) {
      if (numbers.containsKey(ref) || !isCitable(ref)) return;
      final source = CitedSource.of(lookup(ref));
      if (source == null) return;
      final n = byKey[source.key] ??= () {
        sources.add(source);
        return sources.length;
      }();
      numbers[ref] = n;
    }

    text = normalizeCites(text);
    for (final m in citeMark.allMatches(text)) {
      final refs = refsOf(m)..forEach(add);
      final before = stripCites(text.substring(0, m.start));
      final quote = RegExp(r'[^。！？!?\n]*[。！？!?]?\s*$').firstMatch(before)![0]!.trim();
      for (final ref in refs) {
        if (numbers[ref] case final int n when quote.isNotEmpty) sources[n - 1].quotes.add(quote);
      }
    }
    also.forEach(add);
    return Citations._(sources, numbers);
  }

  static final empty = Citations._(const [], const {});

  /// 按号排好的来源，第 i 个的号是 i + 1。
  final List<CitedSource> sources;
  final Map<String, int> _numbers;

  /// 编号 [ref] 画成第几号；不是来源、找不到的为空。
  int? number(String ref) => _numbers[ref];

  bool get isEmpty => sources.isEmpty;
}

/// 一个来源：一条门户通知，学校网站上的一页、一个附件，或邮箱里的一封邮件。
class CitedSource {
  CitedSource._(this.item, this.key);

  static CitedSource? of(ViewItem? item) => switch (item) {
        NoticeItem(:final notice) => CitedSource._(
            item,
            notice.external == null ? 'notice:${notice.id}' : CampusSession.key(notice.external!),
          ),
        PageItem(:final page) => CitedSource._(item, CampusSession.key(page.url)),
        MailItem(:final mail) => CitedSource._(item, 'mail:${mail.key}'),
        _ => null,
      };

  /// [NoticeItem]、[PageItem] 或 [MailItem]。
  final ViewItem item;

  /// 标着它的那几句，打开邮件时据此标出对应的段落。
  final quotes = <String>[];

  /// 认同一个来源用的键：网址，或门户通知的标识。
  final String key;
}
