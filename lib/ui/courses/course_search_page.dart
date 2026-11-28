import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/academic.dart';
import '../../state/dependencies.dart';
import '../../systems/graduate/course_search.dart';
import '../../systems/graduate/timetable.dart';
import '../async_view.dart';

/// 全校课程查询（研究生系统「课表查询」）：上面是搜索框与学期，下面一门课一张卡。
class CourseSearchPage extends ConsumerStatefulWidget {
  const CourseSearchPage({super.key});

  @override
  ConsumerState<CourseSearchPage> createState() => _CourseSearchPageState();
}

class _CourseSearchPageState extends ConsumerState<CourseSearchPage> {
  final _keyword = TextEditingController();
  String _query = '';

  /// 选中的学期；null 是清单第一条（当前学期）。
  Term? _term;

  /// 第二页起往后取到的，按（学期, 关键字）分开存；第一页在 provider 里。
  final _more = <(String, String), List<CourseOffering>>{};
  bool _loadingMore = false;

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _loadMore(Term term, int loaded) async {
    setState(() => _loadingMore = true);
    final key = (term.code, _query);
    final result = await AsyncValue.guard(
        () => ref.read(graduateRepositoryProvider).searchCourses(term, _query, page: loaded ~/ 20 + 1));
    if (!mounted) return;
    setState(() => _loadingMore = false);
    switch (result) {
      case AsyncData(:final value):
        setState(() => (_more[key] ??= []).addAll(value.courses));
      case AsyncError(:final error):
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _pickTerm(List<Term> terms, Term current) async {
    final picked = await showModalBottomSheet<Term>(
      context: context,
      backgroundColor: context.colors.surface,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: Gap.s),
          children: [
            for (final term in terms)
              ListTile(
                title: Text(term.name, style: context.type.rowTitle),
                trailing: term.code == current.code ? Icon(Icons.check_rounded, color: context.colors.textPrimary) : null,
                onTap: () => Navigator.of(sheet).pop(term),
              ),
          ],
        ),
      ),
    );
    if (picked != null) setState(() => _term = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucAsyncPage(
        title: l10n.featureCourseSearch,
        value: ref.watch(courseTermsProvider),
        onRetry: () => ref.invalidate(courseTermsProvider),
        data: (terms) {
          final term = _term ?? terms.first;
          final page = ref.watch(courseSearchProvider((term, _query)));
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
                    hint: l10n.courseSearchHint,
                    onSubmitted: (value) => setState(() => _query = value.trim()),
                    onPage: true,
                  ),
                  const SizedBox(height: Gap.s),
                  RucChip(
                    label: term.name,
                    selected: false,
                    onPressed: () => _pickTerm(terms, term),
                  ),
                ],
              ),
            ),
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            children: [
              RucAsync(
                value: page,
                onRetry: () => ref.invalidate(courseSearchProvider((term, _query))),
                data: (first) {
                  final all = [...first.courses, ...?_more[(term.code, _query)]];
                  if (all.isEmpty) return RucMessage(text: l10n.courseSearchEmpty);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
                        child: Text(l10n.courseSearchCount(first.total), style: context.type.label),
                      ),
                      for (final c in all)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
                          child: _CourseCard(course: c),
                        ),
                      if (all.length < first.total)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
                          child: RucButton(
                            label: l10n.activitiesLoadMore,
                            busy: _loadingMore,
                            onPressed: _loadingMore ? null : () => _loadMore(term, all.length),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 一门课：名字与学分在上，开课单位、校区、教师一行，每段上课时间地点一行；右上
/// 是已选人数与课容量。
class _CourseCard extends StatelessWidget {
  const _CourseCard({required this.course});

  final CourseOffering course;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final k = course;
    final full = k.capacity > 0 && k.enrolled >= k.capacity;
    final credits = k.credits == k.credits.roundToDouble() ? '${k.credits.round()}' : '${k.credits}';
    return Container(
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(k.name, style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
                    if (k.className.isNotEmpty && k.className != k.name) ...[
                      const SizedBox(height: 2),
                      Text(k.className, style: t.rowMeta),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: Gap.m),
              // 已选人数在前、容量在后，满员的已选人数用警示色。
              Text.rich(TextSpan(children: [
                TextSpan(text: '${k.enrolled}', style: t.figureS.copyWith(color: full ? c.warning : c.textPrimary)),
                TextSpan(text: ' / ${l10n.courseSearchCapacity(k.capacity)}', style: t.rowMeta),
              ])),
            ],
          ),
          const SizedBox(height: Gap.s),
          Text(
            [l10n.courseCredits(credits), k.department, k.campus].where((s) => s.isNotEmpty).join(' · '),
            style: t.rowMeta,
          ),
          // 合上的课教师能有十几位，只留一行。
          if (k.teacher.isNotEmpty)
            Text(k.teacher, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (k.sessions.isNotEmpty) ...[
            const SizedBox(height: Gap.s),
            for (final s in k.sessions)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Icon(Icons.schedule_rounded, size: 14, color: c.textTertiary),
                    ),
                    const SizedBox(width: Gap.xs),
                    Expanded(child: Text(s, style: t.rowMeta.copyWith(color: c.textPrimary))),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
