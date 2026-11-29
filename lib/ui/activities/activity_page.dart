import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/activities.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activity.dart';
import '../../systems/hall/guide.dart';
import '../async_view.dart';
import '../failure.dart';
import '../hall/guide_view.dart';
import '../web_page.dart';

final _site = Uri.parse('https://xwzx.ruc.edu.cn/');

/// 网页上这个活动的详情页，办不了的事（团队报名、上传材料、评价）转到这里。
Uri _webPage(int id) => Uri.parse('https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/$id/show');

/// 一个活动：海报、时间地点、报名信息、正文；底部是服务端说了算的那个按钮。
class ActivityPage extends ConsumerStatefulWidget {
  const ActivityPage({super.key, required this.id, required this.name});

  final int id;

  /// 列表上的名字，详情到之前先用它当标题。
  final String name;

  @override
  ConsumerState<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends ConsumerState<ActivityPage> {
  bool _busy = false;

  Widget _html(String html, {bool card = true, TextStyle? style}) {
    try {
      return GuideView(blocks: parseGuide(html, base: _site), card: card, style: style);
    } on FormatException catch (error) {
      return RucFailure(error: error, onRetry: null);
    }
  }

  /// 报名、取消之后：按钮状态与「即将参加」都要重取。
  void _refresh() => ref
    ..invalidate(activityRegistrationProvider(widget.id))
    ..invalidate(joinedActivitiesProvider);

  /// [failed] 把失败原因写成「哪个操作失败」的一句。
  Future<void> _run(Future<String> Function() action, String Function(String reason) failed) async {
    setState(() => _busy = true);
    final result = await AsyncValue.guard(action);
    if (!mounted) return;
    setState(() => _busy = false);
    final messenger = ScaffoldMessenger.of(context);
    switch (result) {
      case AsyncData(:final value):
        _refresh();
        if (value.isNotEmpty) messenger.showSnackBar(SnackBar(content: Text(value)));
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        // 学务中心的拒绝（CampusRefusal）是给人看的原话，接在「…失败：」后面；其余的原样示出，便于排查。
        _refresh();
        messenger.showSnackBar(SnackBar(content: Text(failed(errorReason(L10n.of(context), error)))));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  /// [dismiss] 是关掉对话框那个按钮的字；不给就用系统的「取消」。取消报名时要换成
  /// 别的说法，否则「取消」与「取消报名」并排，分不清哪个是哪个。
  Future<bool> _confirm(String title, String body, String action, {String? dismiss}) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          backgroundColor: context.colors.surface,
          title: Text(title, style: context.type.heading),
          content: Text(body, style: context.type.body),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(false),
              child: Text(dismiss ?? MaterialLocalizations.of(dialog).cancelButtonLabel),
            ),
            TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(action)),
          ],
        ),
      ) ==
      true;

  /// 照网页：报名前先确认联系方式。没登记手机号的要先填写并短信验证，那一步本应用
  /// 不做，转网页。
  /// [label] 是服务端给按钮的字（「我要报名」「候补报名」）。确认框照用它，候补
  /// 报名就不会被说成报名。
  Future<void> _register(ActivityDetail detail, String label) async {
    final l10n = L10n.of(context);
    setState(() => _busy = true);
    final phone = await AsyncValue.guard(() => ref.read(activitiesRepositoryProvider).contactPhone());
    if (!mounted) return;
    setState(() => _busy = false);
    switch (phone) {
      case AsyncData(value: null):
        await openInApp(context, _webPage(detail.id), detail.name);
        _refresh();
      case AsyncData(value: final String number):
        if (!await _confirm(label, l10n.activityRegisterBody(number), label)) {
          return;
        }
        await _run(() => ref.read(activitiesRepositoryProvider).register(detail.id), l10n.activityRegisterFailed);
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.activityRegisterFailed(errorReason(l10n, error)))));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _cancel(int registrationId) async {
    final l10n = L10n.of(context);
    if (!await _confirm(l10n.activityCancelTitle, l10n.activityCancelBody, l10n.activityCancel,
        dismiss: l10n.activityKeep)) {
      return;
    }
    await _run(() => ref.read(activitiesRepositoryProvider).cancel(registrationId), l10n.activityCancelFailed);
  }

  Widget _button(ActivityDetail detail, RegistrationState state) {
    Widget web() => RucButton(
          label: state.label,
          icon: Icons.north_east_rounded,
          onPressed: () async {
            await openInApp(context, _webPage(detail.id), detail.name);
            _refresh();
          },
        );
    return switch (state.action) {
      RegistrationAction.none => RucButton(label: state.label, onPressed: null),
      // 只许团队报名的，个人报名那一步在网页上不同，转网页。
      RegistrationAction.register when detail.teamOnly => web(),
      RegistrationAction.register =>
        RucButton(label: state.label, primary: true, busy: _busy, onPressed: _busy ? null : () => _register(detail, state.label)),
      RegistrationAction.cancel => RucButton(
          label: state.label,
          busy: _busy,
          onPressed: _busy
              ? null
              : () => _cancel(state.registrationId ??
                  (throw StateError('活动 ${detail.id} 可取消报名，却没有报名记录标识'))),
        ),
      RegistrationAction.upload || RegistrationAction.evaluate || RegistrationAction.team => web(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final detail = ref.watch(activityDetailProvider(widget.id));
    return Scaffold(
      body: RucAsyncPage(
        title: widget.name,
        longTitle: true,
        value: detail,
        onRetry: () => ref.invalidate(activityDetailProvider(widget.id)),
        data: (d) {
          final registration = ref.watch(activityRegistrationProvider(d.id));
          final locale = Localizations.localeOf(context).toString();
          return RucPage(
            title: d.name,
            longTitle: true,
            onRefresh: () async {
              ref
                ..invalidate(activityDetailProvider(d.id))
                ..invalidate(activityRegistrationProvider(d.id));
              await ref.read(activityDetailProvider(d.id).future);
            },
            padding: const EdgeInsets.only(bottom: Gap.xl),
            bottomBar: Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
              child: RucAsync(
                value: registration,
                onRetry: () => ref.invalidate(activityRegistrationProvider(d.id)),
                data: (state) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (state.note.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: Gap.s),
                        child: _html(state.note, card: false, style: t.rowMeta.copyWith(color: c.textSecondary)),
                      ),
                    _button(d, state),
                  ],
                ),
              ),
            ),
            // 大标题一行换成「标题＋海报缩略图」：海报是内容的一部分，但不该占掉第一屏。
            largeTitle: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text(d.name, style: t.heading)),
                if (d.poster case final Uri poster) ...[
                  const SizedBox(width: Gap.m),
                  _PosterThumb(poster: poster, name: d.name),
                ],
              ],
            ),
            children: [
              // 主角：什么时候、在哪。
              Container(
                margin: const EdgeInsets.symmetric(horizontal: pageInset),
                padding: const EdgeInsets.all(Gap.l + Gap.xs),
                decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_day(context, d.begin, d.end), style: t.rowTitle),
                    const SizedBox(height: Gap.xs),
                    Text.rich(TextSpan(children: [
                      TextSpan(text: DateFormat.Hm(locale).format(d.begin), style: t.figureL),
                      TextSpan(
                        text: '  – ${DateFormat.Hm(locale).format(d.end)}',
                        style: t.figureS.copyWith(color: c.textSecondary),
                      ),
                    ])),
                    if (d.location.isNotEmpty) ...[
                      const SizedBox(height: Gap.m),
                      Row(
                        children: [
                          Icon(Icons.place_outlined, size: 18, color: c.textSecondary),
                          const SizedBox(width: Gap.xs),
                          Expanded(child: Text(d.location, style: t.body.copyWith(color: c.textPrimary))),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (d.needsRegistration)
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
                  child: Row(
                    spacing: Gap.s,
                    children: [
                      Expanded(
                        child: _Stat(
                          figure: '${d.capacity}',
                          label: l10n.activityCapacityLabel,
                        ),
                      ),
                      Expanded(
                        child: _Stat(
                          figure: DateFormat.Md(locale).format(d.registrationCloses),
                          label: l10n.activityRegistrationCloses(DateFormat.Hm(locale).format(d.registrationCloses)),
                        ),
                      ),
                    ],
                  ),
                ),
              // 发起人填的附加信息（主讲人、指导老师……），取值在上、名称在下。
              for (final (i, e) in d.extras.indexed)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? Gap.s : 0),
                  child: RucGroupedItem(
                    first: i == 0,
                    last: i == d.extras.length - 1,
                    child: RucListRow(title: e.value, meta: e.label),
                  ),
                ),
              if (d.contacts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: Gap.s),
                  child: RucGroupedItem(
                    first: true,
                    last: true,
                    child: RucListRow(title: d.contacts, meta: l10n.activityContacts),
                  ),
                ),
              if (d.summary.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, 0),
                  child: Text(d.summary, style: t.body),
                ),
              if (d.description.isNotEmpty) ...[
                const SizedBox(height: Gap.l),
                _html(d.description),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// 「12月2日 周二」，跨天的写成「12月2日 周二 – 12月9日」。
String _day(BuildContext context, DateTime begin, DateTime end) {
  final locale = Localizations.localeOf(context).toString();
  final first = DateFormat.MMMEd(locale).format(begin);
  final sameDay = begin.year == end.year && begin.month == end.month && begin.day == end.day;
  return sameDay ? first : '$first – ${DateFormat.MMMd(locale).format(end)}';
}


/// 一个数字小格：上面数字，下面它是什么。
class _Stat extends StatelessWidget {
  const _Stat({required this.figure, required this.label});

  final String figure;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Container(
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: context.colors.surface, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(figure, style: t.figureM),
          const SizedBox(height: Gap.xs),
          Text(label, style: t.rowMeta),
        ],
      ),
    );
  }
}

/// 标题旁的海报缩略图，点开看整张。
class _PosterThumb extends StatelessWidget {
  const _PosterThumb({required this.poster, required this.name});

  final Uri poster;
  final String name;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: name,
      child: GestureDetector(
        onTap: () => showDialog<void>(
          context: context,
          builder: (dialog) => GestureDetector(
            onTap: () => Navigator.of(dialog).pop(),
            child: InteractiveViewer(child: Center(child: Image.network(poster.toString()))),
          ),
        ),
        child: ClipPath(
          clipper: ShapeBorderClipper(shape: rucShape(Radii.control)),
          child: Image.network(
            poster.toString(),
            width: 72,
            height: 96,
            fit: BoxFit.cover,
            cacheWidth: 216,
            errorBuilder: (_, _, _) => Container(width: 72, height: 96, color: c.surfaceMuted),
          ),
        ),
      ),
    );
  }
}
