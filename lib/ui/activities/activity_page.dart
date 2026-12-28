import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../net/disk_image.dart';
import '../../net/http_client.dart';
import '../../state/activities.dart';
import '../../state/campus_actions.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activity.dart';
import '../../systems/hall/guide.dart';
import '../async_view.dart';
import '../failure.dart';
import '../hall/guide_view.dart';
import '../browser/browser.dart';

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

  /// 重取报名状态，等它回来。按钮一直转圈到新状态到达：先停转再换字，中间会闪出
  /// 旧的那个按钮，而且还能再点一次。
  Future<void> _refreshed() async {
    _refresh();
    // 重取失败不在这里处理：底栏的 RucAsync 看着同一个 provider，会把这次失败画出来。
    await AsyncValue.guard(() => ref.read(activityRegistrationProvider(widget.id).future));
  }

  /// [failed] 把失败原因写成「哪个操作失败」的一句。登录过期的，登录回来接着做：到这里都已
  /// 确认过，不再问。只重来一次（[again]）。
  Future<void> _run(Future<String> Function() action, String Function(String reason) failed,
      {bool again = false}) async {
    setState(() => _busy = true);
    final result = await AsyncValue.guard(action);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    switch (result) {
      case AsyncData(:final value):
        if (value.isNotEmpty) messenger.showRucSnackBar(value);
        await _refreshed();
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(error: SessionExpired(:final system)):
        setState(() => _busy = false);
        if (await signIn(context, ref, system) && mounted && !again) await _run(action, failed, again: true);
        return;
      case AsyncError(:final error):
        // 学务中心的拒绝（CampusRefusal）是给人看的原话，接在「…失败：」后面；其余的原样示出，便于排查。
        messenger.showRucSnackBar(failed(errorReason(L10n.of(context), error)));
        await _refreshed();
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
    if (mounted) setState(() => _busy = false);
  }

  /// [dismiss] 是关掉对话框那个按钮的字；不给就用系统的「取消」。取消报名时要换成
  /// 别的说法，否则「取消」与「取消报名」并排，分不清哪个是哪个。
  Future<bool> _confirm(String title, String body, String action,
          {required String dismiss, bool destructive = false}) =>
      showRucConfirm(
        context,
        title: title,
        body: body,
        confirm: action,
        dismiss: dismiss,
        destructive: destructive,
      );

  /// 照网页：报名前先确认联系方式。没登记手机号的要先填写并短信验证，那一步本应用
  /// 不做，转网页。
  /// [label] 是服务端给按钮的字（「我要报名」「候补报名」）。确认框照用它，候补
  /// 报名就不会被说成报名。
  Future<void> _register(ActivityDetail detail, String label, {bool again = false}) async {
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
        if (!await _confirm(label, l10n.activityRegisterBody(number), label, dismiss: l10n.actionCancel)) {
          return;
        }
        await _run(() => ref.read(campusActionsProvider).joinActivity(detail.id, detail: detail), l10n.activityRegisterFailed);
      case AsyncError(error: SessionExpired(:final system)):
        if (await signIn(context, ref, system) && mounted && !again) await _register(detail, label, again: true);
      case AsyncError(:final error):
        ScaffoldMessenger.of(context)
            .showRucSnackBar(l10n.activityRegisterFailed(errorReason(l10n, error)));
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _cancel(int registrationId) async {
    final l10n = L10n.of(context);
    if (!await _confirm(l10n.activityCancelTitle, l10n.activityCancelBody, l10n.activityCancel,
        dismiss: l10n.activityKeep, destructive: true)) {
      return;
    }
    await _run(() => ref.read(campusActionsProvider).leaveActivity(registrationId), l10n.activityCancelFailed);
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
          danger: true,
          busy: _busy,
          onPressed: _busy
              ? null
              : () => _cancel(state.registrationId ??
                  (throw StateError('活动 ${detail.id} 可取消报名，却没有报名记录标识'))),
        ),
      RegistrationAction.upload || RegistrationAction.evaluate || RegistrationAction.team => web(),
    };
  }

  /// 换了一种按钮（报名换成取消报名）时，新旧按钮在原地交替淡入淡出，而不是字与底色硬切。
  Widget _switchedButton(ActivityDetail detail, RegistrationState state) => RucSwitcher(
        fast: true,
        alignment: Alignment.center,
        child: KeyedSubtree(key: ValueKey(state.action), child: _button(detail, state)),
      );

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
                // 与按钮同高：默认的加载块比按钮高一倍，底栏一开页就往回缩，正文跟着跳。
                loading: const SizedBox(height: actionHeight),
                data: (state) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 报名前后说明会出现、消失、换一段：展开收起，按钮跟着平移，不跳。
                    RucMaybe(
                      child: state.note.isEmpty
                          ? null
                          : RucSwitcher(
                              child: Padding(
                                key: ValueKey(state.note),
                                padding: const EdgeInsets.only(bottom: Gap.s),
                                child: _html(state.note, card: false, style: t.rowMeta.copyWith(color: c.textSecondary)),
                              ),
                            ),
                    ),
                    _switchedButton(d, state),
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
              PluginSlot(
                point: activityDetail,
                data: (id: d.id, name: d.name, begin: d.begin, end: d.end, location: d.location),
              ),
              if (d.needsRegistration || d.points != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
                  child: Row(
                    spacing: Gap.s,
                    children: [
                      if (d.points case final int points)
                        Expanded(
                          child: _Stat(
                            figure: l10n.activityScoreRecordValue(points),
                            label: l10n.activityPointsLabel,
                          ),
                        ),
                      if (d.needsRegistration)
                        Expanded(
                          child: _Stat(
                            figure: '${d.capacity}',
                            label: l10n.activityCapacityLabel,
                          ),
                        ),
                      if (d.registrationCloses case final DateTime closes when d.needsRegistration)
                        Expanded(
                          child: _Stat(
                            figure: DateFormat.Md(locale).format(closes),
                            label: l10n.activityRegistrationCloses(DateFormat.Hm(locale).format(closes)),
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
///
/// 大图从缩略图的位置展开，关上时缩回去：看得出这张大图就是标题旁那一张。对话框
/// 那种弹层里 [Hero] 不会飞，所以换成一个不遮死底下的页面路由。减少动态效果时
/// 不飞，只淡入淡出。
class _PosterThumb extends StatelessWidget {
  const _PosterThumb({required this.poster, required this.name});

  final Uri poster;
  final String name;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // 与下面缩略图同一个缓存键（RucNetworkImage 的 cacheWidth 就是这样包的）。
    final thumb = ResizeImage(DiskNetworkImage(poster), width: 216);
    return Semantics(
      button: true,
      label: name,
      child: GestureDetector(
        onTap: () => Navigator.of(context).push(PageRouteBuilder<void>(
          opaque: false,
          barrierDismissible: true,
          barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
          transitionDuration: Motion.page,
          // 收回去的路有大半屏长，与底部面板同一档。
          reverseTransitionDuration: Motion.sheetExit,
          pageBuilder: (_, _, _) => _PosterView(poster: poster, thumb: thumb),
          transitionsBuilder: (_, animation, _, child) => _PosterFade(animation: animation, child: child),
        )),
        child: HeroMode(
          enabled: !Motion.reduced(context),
          child: _PosterHero(
            poster: poster,
            child: ClipPath(
              clipper: ShapeBorderClipper(shape: rucShape(Radii.control)),
              child: RucNetworkImage(
                poster,
                width: 72,
                height: 96,
                fit: BoxFit.cover,
                cacheWidth: 216,
                placeholder: ColoredBox(color: c.surfaceMuted),
                errorBuilder: (_, _, _) => Container(width: 72, height: 96, color: c.surfaceMuted),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 看大图那一页的淡入淡出。曲线留着一条，关到一半再点开接得上。
class _PosterFade extends StatefulWidget {
  const _PosterFade({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  State<_PosterFade> createState() => _PosterFadeState();
}

class _PosterFadeState extends State<_PosterFade> {
  late CurvedAnimation _curve = _make();

  CurvedAnimation _make() =>
      CurvedAnimation(parent: widget.animation, curve: Motion.pageCurve, reverseCurve: Motion.backCurve);

  @override
  void didUpdateWidget(_PosterFade old) {
    super.didUpdateWidget(old);
    if (old.animation == widget.animation) return;
    _curve.dispose();
    _curve = _make();
  }

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _curve, child: widget.child);
}

/// 缩略图与大图之间飞的那一段：直线过去，曲线取页面转场那一档。默认的弧线与曲线是
/// Material 另一套。
class _PosterHero extends StatelessWidget {
  const _PosterHero({required this.poster, required this.child});

  final Uri poster;
  final Widget child;

  @override
  Widget build(BuildContext context) => Hero(
        tag: poster,
        curve: Motion.pageCurve,
        createRectTween: (begin, end) => RectTween(begin: begin, end: end),
        child: child,
      );
}

/// 整张海报，可以捏合放大。点一下关上。
///
/// 底下压暗的那层画在页面里，随页面一起淡入：路由自带的遮罩用它自己的曲线，不取令牌。
class _PosterView extends StatelessWidget {
  const _PosterView({required this.poster, required this.thumb});

  final Uri poster;

  /// 缩略图那一份。整张还没取到时先用它垫着，飞过来的不是一块空白。
  final ImageProvider thumb;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: () => Navigator.of(context).pop(),
        child: ColoredBox(
          color: Colors.black54,
          child: InteractiveViewer(
            child: _PosterHero(
              poster: poster,
              // 撑满、按比例放进去：垫着的缩略图与整张占同一块地方，飞过来落的位置不会在
              // 整张到达时再变。
              child: RucNetworkImage(
                poster,
                width: double.infinity,
                height: double.infinity,
                fit: BoxFit.contain,
                placeholder: Image(image: thumb, fit: BoxFit.contain),
                // 原图取不到时照样垫着缩略图，但要说出来：不说的话，人会以为这张糊图就是原图。
                errorBuilder: (context, _, _) => Stack(
                  fit: StackFit.expand,
                  children: [
                    Image(image: thumb, fit: BoxFit.contain),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.all(Gap.xl),
                        child: RucBadge(label: L10n.of(context).activityPosterFailed),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}
