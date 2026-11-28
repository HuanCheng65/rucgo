import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import 'activities_page.dart';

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

  Future<void> _run(Future<String> Function() action) async {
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
        // 学务中心的拒绝（CampusRefusal）是给人看的原话；其余的原样示出，便于排查。
        _refresh();
        messenger.showSnackBar(SnackBar(content: Text('$error')));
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
  Future<void> _register(ActivityDetail detail) async {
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
        if (!await _confirm(l10n.activityRegisterTitle, l10n.activityRegisterBody(number), l10n.activityRegister)) {
          return;
        }
        await _run(() => ref.read(activitiesRepositoryProvider).register(detail.id));
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(context, ref, system);
      case AsyncError(:final error):
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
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
    await _run(() => ref.read(activitiesRepositoryProvider).cancel(registrationId));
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
      // 只许团队报名、设了自定义字段的，个人报名的那一步在网页上不同，转网页。
      RegistrationAction.register when detail.teamOnly || detail.hasCustomFields => web(),
      RegistrationAction.register =>
        RucButton(label: state.label, primary: true, busy: _busy, onPressed: _busy ? null : () => _register(detail)),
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
          // 时间与地点放在标题下面，不配名字：一眼看得出是什么。其余几项要名字才分得清。
          final facts = [
            if (d.needsRegistration) ...[
              (l10n.activityRegistrationWindow, activitySpan(context, d.registrationOpens, d.registrationCloses)),
              (l10n.activityCapacity, l10n.activityCapacityValue(d.capacity)),
            ],
            if (d.contacts.isNotEmpty) (l10n.activityContacts, d.contacts),
          ];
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
            children: [
              if (d.poster case final Uri poster)
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.l),
                  child: ClipPath(
                    clipper: ShapeBorderClipper(shape: rucShape(Radii.card)),
                    child: Image.network(
                      poster.toString(),
                      fit: BoxFit.fitWidth,
                      // 海报取不到时留一个缺图的记号，让人知道这里本该有图。
                      errorBuilder: (_, _, _) => Container(
                        height: 120,
                        color: c.surface,
                        alignment: Alignment.center,
                        child: Icon(Icons.broken_image_outlined, color: c.textTertiary),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.l),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(activitySpan(context, d.begin, d.end), style: t.heading),
                    if (d.location.isNotEmpty) ...[
                      const SizedBox(height: Gap.xs),
                      Text(d.location, style: t.body),
                    ],
                  ],
                ),
              ),
              for (final (i, (label, value)) in facts.indexed)
                RucGroupedItem(
                  first: i == 0,
                  last: i == facts.length - 1,
                  child: RucListRow(title: value, meta: label),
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
