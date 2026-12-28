import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../capabilities/campus/mail.dart' show mailKeyProvider;
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart' show MailSummary;
import '../../mail/mailbox.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/mail.dart';
import '../format.dart';

/// 头像的底色：按地址固定，同一个人在哪里都是同一个颜色。都够深，上面放白字。
const _tints = [
  Color(0xFFA3602F),
  Color(0xFF7A4E78),
  Color(0xFF47695A),
  Color(0xFF3E5F93),
  Color(0xFF2B6C7B),
  Color(0xFF8C1D24),
  Color(0xFF59569A),
  Color(0xFF7D6A2C),
];

/// 系统来信与订阅。
const mailBulkTint = Color(0xFF6F6862);

/// 发件人的头像：名字的第一个字。[checked] 时翻成一个勾。
class MailAvatar extends StatelessWidget {
  const MailAvatar({super.key, required this.person, this.size = 40, this.checked = false, this.text});

  final MailPerson person;
  final double size;
  final bool checked;

  /// 不用名字的第一个字时写什么。
  final String? text;

  static Color tint(MailPerson p) {
    var sum = 0;
    for (final u in p.address.toLowerCase().codeUnits) {
      sum = (sum * 31 + u) & 0x3fffffff;
    }
    return _tints[sum % _tints.length];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = text ?? person.label.characters.firstOrNull?.toUpperCase() ?? '';
    return ExcludeSemantics(
      child: AnimatedContainer(
        // 换底色不是位移，减少动态效果时也留着，与里面的勾同一拍。
        duration: Motion.press,
        curve: Motion.pressCurve,
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: checked ? c.textPrimary : tint(person),
          shape: BoxShape.circle,
        ),
        child: RucSwitcher(
          fast: true,
          scale: true,
          alignment: Alignment.center,
          child: checked
              ? Icon(Icons.check_rounded, key: const ValueKey('check'), size: size * 0.55, color: c.surface)
              : Text(
                  label,
                  key: const ValueKey('initial'),
                  textScaler: TextScaler.noScaling,
                  style: context.type.button.copyWith(color: Colors.white, fontSize: size * 0.4, height: 1.2),
                ),
        ),
      ),
    );
  }
}

/// 收件箱里的一封交给迷你应用的样子：[builder] 收到 null 时照原样画（别的文件夹里的、密钥还没读出来）。
class SharedMail extends ConsumerWidget {
  const SharedMail({super.key, required this.mail, required this.builder});

  final MailSummary mail;
  final Widget Function(MailProps? props) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (mail.folder.toUpperCase() != MailFolder.inbox.path || !PluginSlot.anyUsed(context, const [mailItem, mailDetail])) {
      return builder(null);
    }
    final key = ref.watch(mailKeyProvider).value;
    final account = ref.watch(mailAccountsProvider).value?.where((a) => a.id == mail.account).firstOrNull;
    return builder(key == null || account == null ? null : (mail: mail, address: account.address, key: key));
  }
}

/// 列表里的一段往来。
///
/// 点头像或长按开始多选；左滑删除，右滑标已读未读。
class MailTile extends StatefulWidget {
  const MailTile({
    super.key,
    required this.thread,
    required this.now,
    required this.onTap,
    required this.onStar,
    this.onSelect,
    this.onDelete,
    this.onToggleRead,
    this.selecting = false,
    this.selected = false,
    this.outgoing = false,
    this.dated = false,
    this.echo,
  });

  final MailThread thread;
  final DateTime now;
  final VoidCallback onTap;
  final VoidCallback onStar;
  final VoidCallback? onSelect;

  /// 结果为真是已经从列表里拿掉；没删（问了一句又取消）的话滑开的这一行自己回来。
  final Future<bool> Function()? onDelete;
  final VoidCallback? onToggleRead;
  final bool selecting;
  final bool selected;

  /// 自己发出的、草稿：写发给谁。
  final bool outgoing;

  /// 上面没有按天分段的标题：昨天的写「昨天」，不写钟点。
  final bool dated;

  /// 有没有回音，代替正文的开头。
  final MailEcho? echo;

  @override
  State<MailTile> createState() => _MailTileState();
}

class _MailTileState extends State<MailTile> {
  /// 进出多选时外面那层（左右滑、应用加的按钮）会拆掉装上，行本身原样留着：头像才能就地翻成勾。
  final _row = GlobalKey();

  @override
  Widget build(BuildContext context) => SharedMail(
    mail: widget.thread.latest,
    builder: (props) => switch (props) {
      // 正在多选时，应用加的按钮会抢点按。
      final props? when !widget.selecting => PluginWrap.item(
        point: mailItem,
        data: props,
        onOpen: widget.onTap,
        rowInset: Gap.l + 40 + Gap.m,
        builder: (context, item) => _build(context, item),
      ),
      _ => _build(context, null),
    },
  );

  Widget _build(BuildContext context, PluginItem<MailProps>? item) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final mail = widget.thread.latest;
    final subject = mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject;
    final subjectStyle = t.body.copyWith(color: c.textPrimary, fontWeight: widget.thread.unread && !widget.outgoing ? t.button.fontWeight : null);
    final title = Text(
      item?.text('title', subject) ?? subject,
      style: item?.title(subjectStyle) ?? subjectStyle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final unread = widget.thread.unread && !widget.outgoing;
    final other = widget.outgoing ? mail.to.firstOrNull : mail.from;
    final strong = t.button.fontWeight;
    final name = !widget.outgoing
        ? mail.from.label
        : other == null
            ? l10n.mailNoOne
            : l10n.mailSentTo(mail.to.map((p) => p.label).join(l10n.listSeparator));
    final detail = switch (widget.echo) {
      MailAnswered() => l10n.mailAnswered,
      MailWaiting(:final days) => l10n.mailWaiting(days),
      null => mail.preview,
    };
    final row = InkWell(
      key: _row,
      onTap: widget.onTap,
      onLongPress: widget.selecting ? null : widget.onSelect,
      child: AnimatedContainer(
        duration: Motion.press,
        curve: Motion.pressCurve,
        color: widget.selected ? c.surfaceMuted : c.surface.withValues(alpha: 0),
        child: Stack(
          children: [
            Positioned(left: 5, top: 0, bottom: 0, child: Center(child: RucUnreadDot(color: c.brand, shown: unread))),
            Padding(
              padding: const EdgeInsets.only(left: Gap.l),
              child: Row(
                children: [
                  Semantics(
                    button: true,
                    label: l10n.mailSelect,
                    excludeSemantics: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onSelect,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: Gap.l),
                        child: MailAvatar(
                          person: other ?? const MailPerson(''),
                          text: other == null ? '?' : null,
                          checked: widget.selected,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: Gap.m),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: Gap.m),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  name,
                                  style: unread ? t.rowTitle.copyWith(fontWeight: strong) : t.rowTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (widget.thread.mails.length > 1) ...[
                                const SizedBox(width: Gap.s),
                                _Count(widget.thread.mails.length),
                              ],
                              const SizedBox(width: Gap.s),
                              Text(
                                widget.dated ? formatMomentShort(l10n, mail.date, now: widget.now) : mailMoment(l10n, mail.date, widget.now),
                                style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                              ),
                            ],
                          ),
                          const SizedBox(height: 1),
                          item?.withAfterTitle(title) ?? title,
                          if (detail.isNotEmpty || widget.thread.hasFiles) ...[
                            const SizedBox(height: 1),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(detail, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                                ),
                                if (widget.thread.hasFiles) ...[
                                  const SizedBox(width: Gap.s),
                                  Icon(Icons.attach_file_rounded, size: 15, color: c.textTertiary, semanticLabel: l10n.mailFile),
                                ],
                              ],
                            ),
                          ],
                          ?item?.belowInfo(),
                        ],
                      ),
                    ),
                  ),
                  MailStar(on: widget.thread.flagged, onTap: widget.onStar),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (widget.selecting || (widget.onDelete == null && widget.onToggleRead == null)) return Semantics(selected: widget.selected, child: row);
    return _Swipe(
      onDelete: widget.onDelete,
      onToggleRead: widget.onToggleRead,
      readLabel: unread ? l10n.mailRead : l10n.mailUnreadShort,
      child: row,
    );
  }
}

/// 列表右端的时间：昨天的也写钟点，分段标题已经说了是昨天。
String mailMoment(L10n l10n, DateTime at, DateTime now) {
  final yesterday = DateTime(now.year, now.month, now.day - 1);
  final recent = !at.isBefore(yesterday);
  return recent ? l10n.momentShortToday(at) : formatMomentShort(l10n, at, now: now);
}

/// 连着的几行合成一块白底，头尾带圆角。与 [RucGroupedItem] 一样，只是头尾不留白：滑开、选中时底色
/// 要铺满到边。
class MailGroupItem extends StatelessWidget {
  const MailGroupItem({super.key, required this.first, required this.last, required this.child});

  final bool first;
  final bool last;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const r = Radius.circular(Radii.card);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Material(
        // 上一行收走后，这一行立刻接上圆角，不从直角慢慢变过去。
        animationDuration: Duration.zero,
        color: context.colors.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: first ? r : Radius.zero, bottom: last ? r : Radius.zero),
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

/// 往来有几封。
class _Count extends StatelessWidget {
  const _Count(this.count);

  final int count;

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
        padding: const EdgeInsets.symmetric(horizontal: 5),
        alignment: Alignment.center,
        decoration: ShapeDecoration(color: context.colors.surfaceMuted, shape: rucShape(Radii.mark)),
        child: Text(
          '$count',
          textScaler: TextScaler.noScaling,
          style: context.type.badge.copyWith(color: context.colors.textSecondary),
        ),
      );
}

/// 行尾的星标。
class MailStar extends StatelessWidget {
  const MailStar({super.key, required this.on, required this.onTap});

  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return RucPressScale(
      scale: 0.8,
      child: IconButton(
        tooltip: on ? l10n.mailUnstar : l10n.mailStar,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        icon: RucSwitcher(
          fast: true,
          scale: true,
          alignment: Alignment.center,
          child: Icon(
            on ? Icons.star_rounded : Icons.star_outline_rounded,
            key: ValueKey(on),
            size: 21,
            color: on ? const Color(0xFFD9962E) : c.textTertiary,
          ),
        ),
        onPressed: () {
          HapticFeedback.selectionClick();
          onTap();
        },
      ),
    );
  }
}

/// 一行左右滑：跟着手走，过了一半松手就做，没过就弹回去。
class _Swipe extends StatefulWidget {
  const _Swipe({required this.child, required this.readLabel, this.onDelete, this.onToggleRead});

  final Widget child;
  final String readLabel;
  final Future<bool> Function()? onDelete;
  final VoidCallback? onToggleRead;

  @override
  State<_Swipe> createState() => _SwipeState();
}

class _SwipeState extends State<_Swipe> with SingleTickerProviderStateMixin {
  /// 露出多少就算数。
  static const _threshold = 84.0;

  late final _x = AnimationController.unbounded(vsync: this, value: 0);
  bool _armed = false;

  /// 已经滑出去、等着从列表里收起，这时不再接手势。
  bool _gone = false;

  @override
  void dispose() {
    _x.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails d) {
    var next = _x.value + d.delta.dx;
    if (widget.onDelete == null && next < 0 || widget.onToggleRead == null && next > 0) next = 0;
    // 右滑只露出那一块，再往外越来越拖不动。
    if (next > _threshold) next = _x.value + d.delta.dx * 0.3;
    _x.value = next;
    final armed = next.abs() >= _threshold;
    if (armed != _armed) {
      setState(() => _armed = armed);
      if (armed) HapticFeedback.selectionClick();
    }
  }

  Future<void> _end(DragEndDetails d) async {
    final v = d.primaryVelocity ?? 0;
    final left = _x.value < 0;
    final go = _armed || (v.abs() > 900 && (v < 0) == left && _x.value.abs() > 24);
    if (go && left) {
      await _fling(math.min(v, 0));
      return;
    }
    if (go) widget.onToggleRead!();
    _back(v);
  }

  /// 滑出去，删掉。这一行收起高度由所在的列表做：滑空了的一条跟着收拢。
  Future<void> _fling(double velocity) async {
    setState(() => _gone = true);
    if (!Motion.reduced(context)) {
      // 接着手上的速度走，甩得快就出去得快。跑出边就算到了，不等弹簧完全停住。
      final width = context.size!.width;
      await _x.animateWith(_Until(SpringSimulation(Motion.spring, _x.value, -width * 1.1, velocity), -width));
      if (!mounted) return;
    }
    final gone = await widget.onDelete!();
    // 列表收起这一行要一会儿，收完就没有这个 State 了；还在的是没删成，不能留一道空。
    if (gone) await Future<void>.delayed(Motion.enter);
    if (!mounted) return;
    _gone = false;
    _back(0);
  }

  void _back(double velocity) {
    setState(() => _armed = false);
    if (_x.value == 0) return;
    if (Motion.reduced(context)) {
      _x.value = 0;
    } else {
      // 速度原样接过来，但到了原位就停：冲过头会露出另一边的底色。
      _x.animateWith(_Until(SpringSimulation(Motion.spring, _x.value, 0, velocity), 0));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.type.button;
    return Semantics(
          customSemanticsActions: {
            if (widget.onDelete case final delete?)
              CustomSemanticsAction(label: L10n.of(context).mailDelete): () => unawaited(delete()),
            CustomSemanticsAction(label: widget.readLabel): ?widget.onToggleRead,
          },
          child: IgnorePointer(
            ignoring: _gone,
            child: GestureDetector(
              // 回弹到一半又按住：从此刻的位置接着拖。
              onHorizontalDragStart: (_) => _x.stop(),
              onHorizontalDragUpdate: _update,
              onHorizontalDragEnd: _end,
              onHorizontalDragCancel: () => _back(0),
              child: AnimatedBuilder(
                animation: _x,
                builder: (context, child) {
                  final x = _x.value;
                  return Stack(
                    children: [
                      if (x != 0)
                        Positioned.fill(
                          child: ColoredBox(
                            color: x < 0 ? const Color(0xFF8C1D24) : c.surfaceMuted,
                            child: Align(
                              alignment: x < 0 ? Alignment.centerRight : Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: Gap.xl),
                                child: AnimatedScale(
                                  scale: _armed ? 1.12 : 1,
                                  duration: Motion.of(context, Motion.press),
                                  curve: Motion.pressCurve,
                                  child: Text(
                                    x < 0 ? L10n.of(context).mailDelete : widget.readLabel,
                                    style: style.copyWith(color: x < 0 ? Colors.white : c.textPrimary),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      Transform.translate(
                        offset: Offset(x, 0),
                        child: ColoredBox(color: c.surface, child: child),
                      ),
                    ],
                  );
                },
                child: widget.child,
              ),
            ),
          ),
        );
  }
}

/// 照 [inner] 跑，碰到 [end] 就停在那里。
class _Until extends Simulation {
  _Until(this.inner, this.end) : _above = inner.x(0) > end;

  final Simulation inner;
  final double end;
  final bool _above;

  bool _past(double x) => _above ? x <= end : x >= end;

  @override
  double x(double time) => isDone(time) ? end : inner.x(time);

  @override
  double dx(double time) => inner.dx(time);

  @override
  bool isDone(double time) => _past(inner.x(time)) || inner.isDone(time);
}
