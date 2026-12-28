import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../design/sheet.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_client.dart';
import '../../state/assistant_config.dart';
import '../../state/mail_tasks.dart';
import '../../state/mailbox.dart';
import '../assistant/assistant_model_page.dart' show ModelSettingsPage;
import '../format.dart';
import 'mail_page.dart';
import 'mail_task_kinds.dart';
import 'mail_tile.dart';

const _width = 252.0;
const _height = 148.0;
const _gap = 10.0;

/// 收件箱顶上的「待处理」：横着滑的几张卡片，一张一件事。没有事时什么也不占。
class MailTaskStrip extends ConsumerStatefulWidget {
  const MailTaskStrip({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  ConsumerState<MailTaskStrip> createState() => _MailTaskStripState();
}

class _MailTaskStripState extends ConsumerState<MailTaskStrip> {
  /// 上一次有哪几张。后来多出的展开着进来；整条刚出现时跟着整条一起出来。
  Set<String> _shown = const {};

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final views = ref.watch(mailTaskViewsProvider);
    final before = _shown;
    _shown = {for (final v in views) v.task.id};
    final on = ref.watch(mailPrefsProvider.select((p) => p.todo)) ?? false;
    final failed = on && ref.watch(mailTasksProvider.select((t) => t.value?.error)) != null;
    // 最后一件做完时数据已经空了，整条收起的途中还照原来的高度画。
    if (views.isEmpty && !failed) return const RucMaybe(child: null);
    return RucMaybe(
      child: Padding(
        padding: const EdgeInsets.only(bottom: Gap.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
              child: Row(
                children: [
                  Text(l10n.mailTasks, style: context.type.label),
                  if (views.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    RucRollingNumber(value: views.length, style: context.type.label.copyWith(color: context.colors.textTertiary)),
                  ],
                ],
              ),
            ),
            if (views.isNotEmpty)
              SizedBox(
                // 字号调大时跟着长高，不裁字。
                height: math.max(_height, MediaQuery.textScalerOf(context).scale(_height * 0.72) + _height * 0.28),
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  physics: const _Snap(parent: BouncingScrollPhysics()),
                  padding: const EdgeInsets.only(left: pageInset, right: pageInset - _gap),
                  children: [
                    for (final v in views)
                      _Card(key: ValueKey(v.task.id), view: v, entering: before.isNotEmpty && !before.contains(v.task.id)),
                  ],
                ),
              ),
            RucMaybe(
              child: !failed
                  ? null
                  : Padding(
                      padding: EdgeInsets.fromLTRB(pageInset + Gap.xs, views.isEmpty ? 0 : Gap.s, pageInset, 0),
                      child: Row(
                        children: [
                          Expanded(child: Text(l10n.mailTasksFailed, style: context.type.body)),
                          RucTextButton(label: l10n.mailRetry, onPressed: widget.onRetry),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 松手后停在整张卡片上。
class _Snap extends ScrollPhysics {
  const _Snap({super.parent});

  @override
  _Snap applyTo(ScrollPhysics? ancestor) => _Snap(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if (position.outOfRange) return super.createBallisticSimulation(position, velocity);
    const step = _width + _gap;
    var page = position.pixels / step;
    // 轻轻一甩走一张，用力的多走几张。
    page = velocity.abs() < 120 ? page.roundToDouble() : (page + velocity / 2600 + (velocity > 0 ? 0.5 : -0.5)).roundToDouble();
    final target = (page * step).clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 0.5) return null;
    return ScrollSpringSimulation(
      Motion.spring,
      position.pixels,
      target,
      velocity,
      tolerance: toleranceFor(position),
    );
  }

  @override
  bool get allowImplicitScrolling => false;
}

class _Card extends ConsumerStatefulWidget {
  const _Card({super.key, required this.view, required this.entering});

  final MailTaskView view;

  /// 是后来加进来的一张。
  final bool entering;

  @override
  ConsumerState<_Card> createState() => _CardState();
}

class _CardState extends ConsumerState<_Card> with SingleTickerProviderStateMixin {
  late final _out = AnimationController(vsync: this, duration: Motion.enter, value: widget.entering ? 1 : 0);
  late final _curve = CurvedAnimation(parent: _out, curve: Motion.enterCurve, reverseCurve: Motion.backCurve);
  late final _widthFactor = ReverseAnimation(_curve);
  late final _opacity = ReverseAnimation(_curve.drive(CurveTween(curve: const Interval(0, 0.6))));
  bool _busy = false;

  /// 入场只有一次：收走以后换了主题、转了屏，不能又弹回来。
  bool _entered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entered) return;
    _entered = true;
    if (!widget.entering) return;
    Motion.reduced(context) ? _out.value = 0 : _out.reverse();
  }

  @override
  void dispose() {
    _curve.dispose();
    _out.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _busy = true);
    final done = await runMailTask(context, widget.view);
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) await _leave(() => settleMailTask(ref.read(mailTasksProvider.notifier), widget.view.task.id));
  }

  /// 收窄、淡出，后面的跟上来。
  Future<void> _leave(FutureOr<void> Function() then) async {
    if (!Motion.reduced(context)) await _out.forward();
    await then();
  }

  /// 几封里挑一封打开。
  Future<void> _pickMail() async {
    final MailTask(:mails, :found) = widget.view.task;
    final mail = await showRucSheet<MailSummary>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: found.title,
        children: [
          RucSheetGroup(
            children: [
              for (final m in mails.reversed)
                RucSheetOption(
                  label: m.subject,
                  meta: '${m.from.label}，${formatMoment(L10n.of(sheet), m.date)}',
                  chevron: true,
                  onTap: () => Navigator.of(sheet).pop(m),
                ),
            ],
          ),
        ],
      ),
    );
    if (mail != null && mounted) await MailPage.open(context, mail);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final MailTaskView(:task, :urgent) = widget.view;
    final when = widget.view.when?.call(l10n) ?? '';
    final before = widget.view.before?.call(l10n);
    final time = t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final card = RucLongPressMenu(
      semanticLabel: task.found.title,
      groups: () => [
        if (task.mentions.length > 1)
          [
            if (task.mails.length > 1)
              RucMenuItem(
                icon: Icons.mail_outline_rounded,
                label: l10n.mailTaskMails(task.mails.length),
                onTap: () => unawaited(_pickMail()),
              ),
            RucMenuItem(
              icon: Icons.call_split_rounded,
              label: l10n.mailTaskSplit(task.mentions.length),
              onTap: () => unawaited(ref.read(mailTasksProvider.notifier).split(task.id)),
            ),
          ],
        [
          RucMenuItem(
            icon: Icons.visibility_off_outlined,
            label: l10n.mailTaskHide,
            onTap: () => unawaited(_leave(() => hideMailTask(this.context, task))),
          ),
        ],
      ],
      builder: (context, open) => RucPressScale(
        scale: 0.98,
        child: Material(
          color: c.surface,
          shape: rucShape(Radii.card),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => MailPage.open(context, task.mail),
            onLongPress: open,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.m, Gap.m),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      MailAvatar(person: task.mail.from, size: 24),
                      const SizedBox(width: Gap.s),
                      Expanded(
                        child: Text(task.mail.from.label, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      if (task.mails.length > 1) ...[
                        const SizedBox(width: Gap.s),
                        Text(l10n.mailCount(task.mails.length), style: t.rowMeta),
                        const SizedBox(width: Gap.xs),
                      ],
                    ],
                  ),
                  const SizedBox(height: Gap.s),
                  Expanded(
                    child: Text(
                      task.found.title,
                      style: t.barTitle.copyWith(height: 1.35),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          label: before == null ? null : l10n.mailTaskMoved(before, when),
                          excludeSemantics: before != null,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (before != null)
                                Text(
                                  before,
                                  style: time.copyWith(color: c.textTertiary, decoration: TextDecoration.lineThrough),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              Text(
                                when,
                                style: time.copyWith(color: urgent ? c.brand : null),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: Gap.s),
                      MailPill(label: widget.view.action(l10n), busy: _busy, onTap: _run),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return FadeTransition(
      opacity: _opacity,
      child: AnimatedBuilder(
        animation: _widthFactor,
        builder: (context, child) => ClipRect(
          clipper: const _RightEdge(),
          child: Align(alignment: Alignment.centerLeft, widthFactor: _widthFactor.value, child: child),
        ),
        child: Padding(padding: const EdgeInsets.only(right: _gap), child: SizedBox(width: _width, child: card)),
      ),
    );
  }
}

/// 收窄时只裁右边。长按时卡片会放大一点，四边都裁就把边和圆角切掉了。
class _RightEdge extends CustomClipper<Rect> {
  const _RightEdge();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(-_gap, -_gap, size.width, size.height + _gap);

  @override
  bool shouldReclip(_RightEdge old) => false;
}

/// 卡片与横条里的小按钮。
class MailPill extends StatelessWidget {
  const MailPill({super.key, required this.label, required this.onTap, this.busy = false, this.onMuted = false});

  final String label;
  final VoidCallback onTap;
  final bool busy;

  /// 放在浅灰底上，按钮就用白底。
  final bool onMuted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      child: RucPressScale(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: busy ? null : onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Container(
                constraints: const BoxConstraints(minHeight: 36, minWidth: 60),
                padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                decoration: ShapeDecoration(color: onMuted ? c.surface : c.surfaceMuted, shape: const StadiumBorder()),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AnimatedOpacity(
                        opacity: busy ? 0 : 1,
                        duration: Motion.press,
                        curve: Motion.pressCurve,
                        child: Text(label, style: context.type.button),
                      ),
                      if (busy) const RucDelayedSpinner(size: 16),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 问要不要列出待处理的邮件。只问一次，以后在邮件设置里改。
class MailTaskAsk extends ConsumerWidget {
  const MailTaskAsk({super.key, required this.onStart});

  final VoidCallback onStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    // 没有配好模型的不问：开了也做不了。
    final ready = ref.watch(assistantConfigProvider).value?.llm.complete ?? false;
    final asked = ref.watch(mailPrefsProvider.select((p) => p.todo)) != null;
    final prefs = ref.read(mailPrefsProvider.notifier);
    return RucExpand(
      open: ready && !asked,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.xl),
        child: Material(
          color: context.colors.surface,
          shape: rucShape(Radii.card),
          child: Padding(
            padding: const EdgeInsets.all(Gap.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l10n.mailTasksAsk, style: context.type.barTitle),
                const SizedBox(height: Gap.xs),
                Text(l10n.mailTasksAskBody, style: context.type.body),
                const SizedBox(height: Gap.l),
                Row(
                  children: [
                    Expanded(
                      child: RucButton(
                        label: l10n.mailTasksOff,
                        muted: true,
                        onPressed: () => prefs.change((p) => p.copyWith(todo: false)),
                      ),
                    ),
                    const SizedBox(width: Gap.s),
                    Expanded(
                      child: RucButton(
                        label: l10n.mailTasksOn,
                        primary: true,
                        onPressed: () {
                          prefs.change((p) => p.copyWith(todo: true));
                          onStart();
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 开关「列出待处理的邮件」。没有配好模型就带去配置，不开。
Future<void> setMailTasks(BuildContext context, WidgetRef ref, bool on) async {
  if (on && !(ref.read(assistantConfigProvider).value?.llm.complete ?? false)) {
    unawaited(ModelSettingsPage.open(context));
    return;
  }
  ref.read(mailPrefsProvider.notifier).change((p) => p.copyWith(todo: on));
  if (!on) await ref.read(mailTasksProvider.notifier).forget();
}

/// 开关自动翻译。模型还没设置时先去设置。
Future<void> setMailTranslate(BuildContext context, WidgetRef ref, bool on) async {
  if (on && !(ref.read(assistantConfigProvider).value?.llm.complete ?? false)) {
    unawaited(ModelSettingsPage.open(context));
    return;
  }
  ref.read(mailPrefsProvider.notifier).change((p) => p.copyWith(translate: on));
}
