import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/near_end.dart';
import '../../design/sheet.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/academic.dart';
import '../../state/plugged.dart';
import '../../systems/course_catalog.dart';
import '../../systems/graduate/timetable.dart';
import '../async_view.dart';
import '../failure.dart';

/// 「周四」这类星期简称，跟着界面语言走。2024-01-01 是星期一。
String _weekdayName(BuildContext context, int weekday) =>
    DateFormat.E(Localizations.localeOf(context).toString()).format(DateTime(2024, 1, weekday));

String _periods(L10n l10n, CourseSlot s) =>
    s.firstPeriod == s.lastPeriod ? l10n.coursePeriod(s.firstPeriod) : l10n.coursePeriods(s.firstPeriod, s.lastPeriod);

String _credits(double credits) => credits == credits.roundToDouble() ? '${credits.round()}' : '$credits';

String _where(CourseSession s) => [s.span, if (s.room.isNotEmpty) s.room].join(' · ');

/// 全校课程查询：搜索框与学期吸顶，下面一门课一张卡。研究生查研究生系统，本科生查
/// 本科教务，跟课表一样按当前身份。
class CourseSearchPage extends ConsumerStatefulWidget {
  const CourseSearchPage({super.key});

  @override
  ConsumerState<CourseSearchPage> createState() => _CourseSearchPageState();
}

class _CourseSearchPageState extends ConsumerState<CourseSearchPage> {
  final _keyword = TextEditingController();
  String _query = '';

  /// 选中的学期；null 是默认学期。
  Term? _term;

  /// 第二页起往后取到的，按（学期, 关键字）分开存；第一页在 provider 里。
  final _more = <(String, String), List<CoursePage>>{};
  bool _loadingMore = false;

  /// 接着取下一页失败过：不再自动取，留着「加载更多」让人自己点。
  bool _moreFailed = false;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  /// [query] 是哪一份结果要的：换了词，正在淡出的那一份也可能刚好滚到底，它要的不取。
  Future<void> _loadMore(Term term, String query) async {
    if (query != _query) return;
    setState(() => _loadingMore = true);
    final key = (term.code, _query);
    // 数取过几页，不数取到几门：应用可能去掉了几门。
    final page = 2 + (_more[key]?.length ?? 0);
    final container = ProviderScope.containerOf(context, listen: false);
    final result = await AsyncValue.guard(
      () => container.readSettled(courseSearchProvider((term, key.$2, page)).future),
    );
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      // 途中换了词，旧的那次失败不算到新的头上。
      if (key.$2 == _query) _moreFailed = result.hasError;
    });
    switch (result) {
      case AsyncData(:final value):
        setState(() => (_more[key] ??= []).add(value));
      case AsyncError(:final error):
        final l10n = L10n.of(context);
        ScaffoldMessenger.of(context)
            .showRucSnackBar(l10n.loadMoreFailed(errorReason(l10n, error)));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _pickTerm(List<Term> terms, Term current) async {
    final picked = await showRucSheet<Term>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: L10n.of(sheet).timetableTerm,
        children: [
          RucSheetGroup(children: [
            for (final term in terms)
              RucSheetOption(
                label: term.name,
                selected: term.code == current.code,
                onTap: () => Navigator.of(sheet).pop(term),
              ),
          ]),
        ],
      ),
    );
    if (picked == null) return;
    setState(() {
      _term = picked;
      _moreFailed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final catalog = ref.watch(courseCatalogProvider).value;
    return Scaffold(
      body: RucAsyncPage(
        title: l10n.featureCourseSearch,
        value: ref.watch(courseTermsProvider),
        onRetry: () => ref.invalidate(courseTermsProvider),
        data: (terms) {
          final term = _term ?? terms.initial;
          final query = _query;
          return RucPage(
            title: l10n.featureCourseSearch,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            pinned: Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.m),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RucSearchField(
                    controller: _keyword,
                    hint: (catalog?.keywordMatchesTeacher ?? true) ? l10n.courseSearchHint : l10n.courseSearchHintName,
                    onSubmitted: (value) => setState(() {
                      _query = value.trim();
                      _moreFailed = false;
                    }),
                    onPage: true,
                  ),
                  const SizedBox(height: Gap.s),
                  RucChip(label: term.name, selected: false, onPressed: () => _pickTerm(terms.terms, term)),
                ],
              ),
            ),
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            children: [
              // 换了学期、换了词是另一份结果，已经取过的也交替，不一下子换掉。
              RucSwitcher(
                child: RucAsync(
                  key: ValueKey((term.code, _query)),
                  value: ref.watch(courseSearchProvider((term, _query, 1))),
                  onRetry: () => ref.invalidate(courseSearchProvider((term, _query, 1))),
                  data: (first) {
                    final pages = [first, ...?_more[(term.code, _query)]];
                    final all = [for (final p in pages) ...p.courses];
                    if (all.isEmpty) return RucMessage(text: l10n.courseSearchEmpty);
                    final hasMore = pages.length * coursePageSize < first.total;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
                          child: Text(l10n.courseSearchCount(first.total), style: context.type.label),
                        ),
                        RucNearEnd(
                          onReach: hasMore && !_loadingMore && !_moreFailed ? () => _loadMore(term, query) : null,
                          child: RucLoadMore(
                            hasMore: hasMore,
                            busy: _loadingMore,
                            label: l10n.activitiesLoadMore,
                            onLoadMore: () => _loadMore(term, query),
                            buttonPadding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
                            children: [
                              for (final c in all)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
                                  child: _CourseCard(course: c),
                                ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 一门课一张卡。左边一列是正课那一段（[mainSession]）的星期与节次（与活动卡的日期一列同一种做法），
/// 中间是课名、教师、学分与开课单位、周次与教室，右边是人数；知道课容量的，人数下面
/// 一条短条画出选了多少。点开看全部上课时间与其余信息。
class _CourseCard extends StatelessWidget {
  const _CourseCard({required this.course});

  final CourseOffering course;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final k = course;
    final first = k.sessions.isEmpty ? null : mainSession(k.sessions);
    final capacity = k.capacity;
    final full = capacity != null && capacity > 0 && k.enrolled >= capacity;
    return Material(
      color: c.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _showCourse(context, k),
        child: Padding(
          padding: const EdgeInsets.all(Gap.m + 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 60,
                child: Column(
                  children: [
                    if (first?.slot case final slot?) ...[
                      Text(_weekdayName(context, slot.weekday), style: t.heading),
                      const SizedBox(height: 2),
                      Text(_periods(l10n, slot), style: t.rowMeta),
                    ] else
                      Text(
                        first == null ? l10n.courseUnscheduled : l10n.courseNoFixedTime,
                        style: t.rowMeta,
                        textAlign: TextAlign.center,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: Gap.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(k.name, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
                    // 合上的课教师能有十几位，只留一行。
                    if (k.teacher.isNotEmpty)
                      Text(k.teacher, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: Gap.xs),
                    Text(
                      [l10n.courseCredits(_credits(k.credits)), k.department].where((s) => s.isNotEmpty).join(' · '),
                      style: t.rowMeta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (first != null)
                      Text(
                        k.sessions.length > 1
                            ? '${_where(first)} · ${l10n.courseMoreSessions(k.sessions.length - 1)}'
                            : _where(first),
                        style: t.rowMeta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: Gap.s),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${k.enrolled}',
                          style: t.figureS.copyWith(color: full ? c.warning : c.textPrimary),
                        ),
                        TextSpan(
                          text: capacity == null ? ' ${l10n.coursePeopleUnit}' : ' / $capacity',
                          style: t.rowMeta,
                        ),
                      ],
                    ),
                  ),
                  if (capacity != null && capacity > 0) ...[
                    const SizedBox(height: Gap.xs),
                    _Fill(fraction: k.enrolled / capacity, color: full ? c.warning : c.textPrimary),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选满了多少：浅色底槽上的一段实色。
class _Fill extends StatelessWidget {
  const _Fill({required this.fraction, required this.color});

  final double fraction;
  final Color color;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(2),
    child: SizedBox(
      width: 48,
      height: 4,
      child: ColoredBox(
        color: context.colors.surfaceMuted,
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: fraction.clamp(0, 1).toDouble(),
          heightFactor: 1,
          child: ColoredBox(color: color),
        ),
      ),
    ),
  );
}

/// 一门课的全部信息：标题下是开课单位与类别，三格数字（学分、学时、人数），然后是
/// 全部上课时间地点，最后是教师、教学班这类短项。
void _showCourse(BuildContext context, CourseOffering k) {
  final l10n = L10n.of(context);
  final t = context.type;
  final c = context.colors;
  final facts = [
    if (k.teacher.isNotEmpty) (l10n.courseTeacher, k.teacher),
    if (k.className.isNotEmpty && k.className != k.name) (l10n.courseClass, k.className),
    (l10n.courseCode, k.code),
    if (k.campus.isNotEmpty) (l10n.courseCampus, k.campus),
  ];
  final stats = [
    (_credits(k.credits), l10n.courseCreditsLabel),
    ('${k.hours}', l10n.courseHoursLabel),
    (k.capacity == null ? '${k.enrolled}' : '${k.enrolled}/${k.capacity}', l10n.courseEnrolledLabel),
  ];
  showRucSheet<void>(
    context: context,
    builder: (sheet) => RucSheetFrame(
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(k.name, style: t.heading),
          if ([k.department, k.category].any((s) => s.isNotEmpty)) ...[
            const SizedBox(height: Gap.xs),
            Text([k.department, k.category].where((s) => s.isNotEmpty).join(' · '), style: t.rowMeta),
          ],
        ],
      ),
      children: [
        // 三格数字是这一门课的主角，与下面的块同一种底色、同一个圆角。
        Padding(
          padding: const EdgeInsets.only(bottom: Gap.m),
          child: Row(
            children: [
              for (final (i, (figure, label)) in stats.indexed) ...[
                if (i > 0) const SizedBox(width: Gap.s),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(Gap.m),
                    decoration: ShapeDecoration(
                        color: c.surfaceMuted, shape: rucShape(Radii.concentric(Radii.sheet, Gap.m))),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(figure, style: t.figureS),
                        const SizedBox(height: 2),
                        Text(label, style: t.rowMeta),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        // 全部上课时间地点：哪天哪几节在左，在哪儿在右。
        RucSheetGroup(children: [
          if (k.sessions.isEmpty)
            RucSheetFact(label: l10n.timetableFieldTime, value: l10n.courseUnscheduled),
          for (final s in k.sessions)
            RucSheetFact(
              label: switch (s.slot) {
                final slot? => '${_weekdayName(context, slot.weekday)} ${_periods(l10n, slot)}',
                null => l10n.courseNoFixedTime,
              },
              value: _where(s),
            ),
        ]),
        RucSheetGroup(children: [
          for (final (label, value) in facts) RucSheetFact(label: label, value: value),
        ]),
      ],
    ),
  );
}
