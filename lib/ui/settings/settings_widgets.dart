import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';

/// 设置页的分组：可选的组名、几行、可选的组下说明。
///
/// 说明写在组下面而不是挤进行里：行只说「这是什么、现在是什么」，「改了会怎样」
/// 放在下面一句话里。iOS 与 Android 的设置都是这么排的。
///
/// 会增会减的几行（常用地点、对话记录）给每一行各不相同的 key，增减时逐行展开、收起。
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.label,
    this.footer,
    this.first = false,
    required this.children,
  });

  final String? label;
  final String? footer;

  /// 页面顶部的第一组：紧跟在大标题下方，不再额外叠加顶部大间距。
  final bool first;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final rows = [
      for (final (i, row) in children.indexed)
        RucGroupedItem(
          key: _keyed ? row.key : null,
          first: i == 0,
          last: i == children.length - 1,
          child: row,
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label case final label?)
          Padding(
            padding: EdgeInsets.fromLTRB(
                pageInset + Gap.xs, first ? 0 : Gap.xl, pageInset, Gap.s),
            child: Text(label, style: t.label),
          )
        else if (!first)
          const SizedBox(height: Gap.l),
        if (_keyed) RucColumnChanges(children: rows) else ...rows,
        RucMaybe(
          child: switch (footer) {
            null => null,
            final footer => Container(
                alignment: Alignment.topLeft,
                padding: const EdgeInsets.fromLTRB(
                    pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
                child: RucSwitcher(
                  alignment: Alignment.topLeft,
                  child: Text(footer,
                      key: ValueKey(footer),
                      style: t.rowMeta.copyWith(color: c.textTertiary)),
                ),
              ),
          },
        ),
      ],
    );
  }

  /// 每一行都有自己的 key，且互不相同。
  bool get _keyed =>
      children.isNotEmpty &&
      children.every((row) => row.key is ValueKey) &&
      {for (final row in children) row.key}.length == children.length;
}

/// 设置二级页顶部的权限／状态提示卡（通知未开、日历无权限、设备未设锁屏等）。
///
/// 统一布局：图标与正文对齐，底部动作按钮与正文左边缘对齐，不再错位。
class SettingsBanner extends StatelessWidget {
  const SettingsBanner({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.actionLabel,
    required this.onAction,
  });

  final IconData icon;
  final String title;
  final String body;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Container(
      margin: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.l),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
            child: Icon(icon, size: 20, color: c.textPrimary),
          ),
          const SizedBox(width: Gap.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.rowTitle),
                const SizedBox(height: Gap.xs),
                Text(body, style: t.rowMeta.copyWith(color: c.textSecondary)),
                const SizedBox(height: Gap.xs),
                Transform.translate(
                  offset: const Offset(-Gap.m, 0),
                  child: RucTextButton(label: actionLabel, onPressed: onAction),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 设置首页的一类：彩色圆角方底上的白色实心图标、名称、当前取值、›。
///
/// 只有首页这一层带图标，帮人一眼找到类别；进了二级页全是设置项，不再带图标。方
/// 底的颜色按类别取 [SettingsHues]，一类一色。
class SettingsCategoryRow extends StatelessWidget {
  const SettingsCategoryRow({
    super.key,
    required this.icon,
    required this.title,
    this.value,
    this.valueColor,
    this.dot = false,
    required this.onTap,
  });

  /// 方底与里面的东西，通常是 [SettingsCategoryIcon]。
  final Widget icon;
  final String title;
  final String? value;

  /// 取值的颜色，默认次级灰。
  final Color? valueColor;

  /// 取值前挂一个红点：这一类里有新东西（关于里有新版本）。
  final bool dot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _Row(
        onTap: onTap,
        leading: icon,
        title: title,
        // 类别名都很短：名称按自己的宽度排，取值占满其余的地方，长了再省略。
        compactTitle: true,
        trailing: _ValueChevron(value: value, valueColor: valueColor, dot: dot, fill: true),
      );
}

/// 设置首页一类的图标：32 见方的圆角方底，压一个白色实心图标；或者直接放一个
/// 别的形象（Remi）在 [child] 里。
class SettingsCategoryIcon extends StatelessWidget {
  const SettingsCategoryIcon({super.key, required this.color, this.icon, this.child})
      : assert((icon == null) != (child == null), '图标与形象二选一');

  final Color color;
  final IconData? icon;
  final Widget? child;

  static const size = 32.0;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: ShapeDecoration(color: color, shape: rucShape(Radii.inner)),
        child: child ?? Icon(icon, size: 20, color: SettingsHues.glyph, fill: 1),
      );
}

/// 从设置首页的搜索进来时要指给人看的那一项：它的标题（或 [SettingsTile.searchKey]）。
/// 同一页里标题对得上的那一行滚到中间，底色亮一下再褪掉。
class SettingsFocus extends InheritedWidget {
  const SettingsFocus({super.key, required this.target, required super.child});

  final String target;

  static String? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsFocus>()?.target;

  @override
  bool updateShouldNotify(SettingsFocus old) => target != old.target;
}

/// 一行若是 [SettingsFocus] 要找的那一项，就把它指出来；否则原样。设置项各组件
/// 自己套了这一层，自己画的行（输入框、按钮）在外面套。
class SettingsHighlight extends StatelessWidget {
  const SettingsHighlight({super.key, required this.searchKey, required this.child});

  final String searchKey;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      SettingsFocus.of(context) == searchKey ? SettingsSpotlight(child: child) : child;
}

/// 进页面时滚到中间、底色亮起再慢慢褪掉的一行，指出从别处要找的那一项。
class SettingsSpotlight extends StatefulWidget {
  const SettingsSpotlight({super.key, this.scroll = true, this.bleed = 0, required this.child});

  /// 先把它滚到中间；已经滚到位的不用。
  final bool scroll;

  /// 底色上下各比它多出多少。
  final double bleed;

  final Widget child;

  @override
  State<SettingsSpotlight> createState() => _SpotlightState();
}

class _SpotlightState extends State<SettingsSpotlight> with SingleTickerProviderStateMixin {
  // 前一段亮着不动（页面推进来、用户看到它），后一段褪掉。
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: Motion.page + const Duration(milliseconds: 2000),
  )..forward();

  @override
  void initState() {
    super.initState();
    if (!widget.scroll) return;
    // 在一屏以外的（关于页最下面的调试）先滚过来，再让它亮。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(context,
          alignment: 0.5, duration: Motion.reduced(context) ? Duration.zero : Motion.page, curve: Motion.pageCurve);
    });
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 用正文色的一层淡底：这是「在这里」，不是提醒或警告，不用人大红。
    final tint = context.colors.textPrimary.withValues(alpha: 0.10);
    return AnimatedBuilder(
      animation: _fade,
      builder: (context, child) => Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: -widget.bleed,
            bottom: -widget.bleed,
            child: ColoredBox(
              color: Color.lerp(tint, tint.withValues(alpha: 0), const Interval(0.45, 1, curve: Curves.easeOut).transform(_fade.value))!,
            ),
          ),
          child!,
        ],
      ),
      child: widget.child,
    );
  }
}

/// 二级页里的一项：名称、可选的附注、右侧的东西（默认是 ›）。
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.value,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.destructive = false,
    this.external = false,
    this.popup = false,
    this.searchKey,
    this.leading,
    this.valueColor,
  });

  final String title;
  final String? subtitle;

  /// 设置搜索找这一行用的名字，默认是 [title]。标题里带着变化的数字时（「记住的
  /// 内容 · 6 条」）给出不变的那部分。
  final String? searchKey;

  /// 右侧的当前取值，后面跟 ›。
  final String? value;

  /// 取值的颜色，默认次级灰。要用户处理的状态（授权码已失效）用警示色。
  final Color? valueColor;

  /// 行首的图标方块。二级页默认不带，只给用户自己加的、靠图标分得更快的清单（邮箱）。
  final Widget? leading;

  /// 给了就替换掉「取值 ›」。
  final Widget? trailing;
  final VoidCallback? onTap;

  /// false 时整行变灰、点不了，取值照样显示：它取决于上面的开关，开关关着时没有作用。
  final bool enabled;

  /// 破坏性或清除类操作：标题用人大红，不画箭头，一眼看得出是可点动作。
  final bool destructive;

  /// 点开外部网页／系统应用：行尾画 ↗ 而非 ›。
  final bool external;

  /// 点开当前页的弹出菜单（如档位选择）：行尾画 ↕ 而非 ›。
  final bool popup;

  @override
  Widget build(BuildContext context) => _Row(
        onTap: enabled ? onTap : null,
        title: title,
        titleColor: destructive ? context.colors.brand : null,
        searchKey: searchKey,
        leading: leading,
        // 只有名称与取值的一行：名称都短，取值长了（模型名）也让它尽量写全。
        compactTitle: value != null && subtitle == null && trailing == null,
        subtitle: subtitle,
        enabled: enabled,
        trailing: trailing ??
            (onTap == null || destructive
                ? null
                : _ValueChevron(
                    value: value,
                    valueColor: valueColor,
                    fill: value != null && subtitle == null,
                    icon: external
                        ? Icons.north_east_rounded
                        : popup
                            ? Icons.unfold_more_rounded
                            : Icons.chevron_right_rounded,
                  )),
      );
}

/// 开关项。整行都能点，不只是开关本身。
class SettingsSwitchTile extends StatelessWidget {
  const SettingsSwitchTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;

  /// null 表示不可用，整行变灰。
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => _Row(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        title: title,
        subtitle: subtitle,
        enabled: onChanged != null,
        trailing: RucSwitch(value: value, onChanged: onChanged),
      );
}

/// 单选项：选中的那一行右侧打勾。
class SettingsChoiceTile extends StatelessWidget {
  const SettingsChoiceTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.selected,
    required this.onTap,
    this.busy = false,
  });

  final String title;
  final String? subtitle;
  final bool selected;

  /// 选它要等一会儿（切换身份）：勾的位置换成转圈。
  final bool busy;

  /// null 表示不可用，整行变灰。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        child: _Row(
          onTap: onTap == null
              ? null
              : () {
                  if (!selected) HapticFeedback.selectionClick();
                  onTap!();
                },
          title: title,
          subtitle: subtitle,
          enabled: onTap != null,
          trailing: RucSwitcher(
            fast: true,
            alignment: Alignment.center,
            child: busy
                ? const SizedBox.square(
                    dimension: 22,
                    child: Center(child: RucSpinner(size: 16)),
                  )
                : RucCheck(shown: selected),
          ),
        ),
      );
}

/// 本应用的开关：深色实心，与选中的筛选标签同一种「选中」。不用人大红——红色留
/// 给钱。
class RucSwitch extends StatelessWidget {
  const RucSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Switch(
      value: value,
      onChanged: onChanged == null
          ? null
          : (next) {
              HapticFeedback.selectionClick();
              onChanged!(next);
            },
      activeTrackColor: c.textPrimary,
      activeThumbColor: c.surface,
      inactiveTrackColor: c.border,
      inactiveThumbColor: c.surface,
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      // 固定滑块直径：避免 Material 3 默认在关闭态把滑块缩成小圆点，与全应用规整几何一致。
      thumbIcon: const WidgetStatePropertyAll(
        Icon(Icons.circle, size: 0, color: Colors.transparent),
      ),
    );
  }
}

class _ValueChevron extends StatelessWidget {
  const _ValueChevron({
    this.value,
    this.valueColor,
    this.dot = false,
    this.fill = false,
    this.icon = Icons.chevron_right_rounded,
  });

  final String? value;
  final Color? valueColor;
  final bool dot;

  /// 放在占满其余宽度的地方（类别行）：取值能用多少用多少，不另设上限。
  final bool fill;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 挨着取值，没有时不留空。
        RucSwitcher(
          child: dot
              ? Padding(
                  padding: const EdgeInsets.only(right: Gap.s - 2),
                  child: RucUnreadDot(color: c.brand, shown: true),
                )
              : const SizedBox.shrink(),
        ),
        // 取值可能很长（自己填的模型名）：多的省略，不挤掉名称。二级页的行里名称
        // 可能很长，取值至多占半行。改完回来，新旧取值交替。
        Flexible(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: fill ? double.infinity : MediaQuery.sizeOf(context).width * 0.45),
            child: RucSwitcher(
              fast: true,
              alignment: Alignment.centerRight,
              child: switch (value) {
                null => const SizedBox.shrink(),
                final value => Text(value,
                    key: ValueKey(value),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.type.rowMeta.copyWith(color: valueColor ?? c.textSecondary)),
              },
            ),
          ),
        ),
        const SizedBox(width: Gap.xs),
        Icon(icon, size: icon == Icons.chevron_right_rounded ? 20 : 18, color: c.textTertiary),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    this.titleColor,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.searchKey,
    this.compactTitle = false,
  });

  final String title;
  final Color? titleColor;
  final String? subtitle;
  final String? searchKey;

  /// 名称按自己的宽度排（至多半屏），[trailing] 占满其余的宽度、靠右。名称短、
  /// 取值可能长（模型名）的行用。
  final bool compactTitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final titleStyle = titleColor == null ? t.rowTitle : t.rowTitle.copyWith(color: titleColor);
    return SettingsHighlight(
      searchKey: searchKey ?? title,
      child: AnimatedOpacity(
        opacity: enabled ? 1 : 0.4,
        duration: Motion.press,
        curve: Motion.pressCurve,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: Gap.l, vertical: Gap.s),
              child: Row(
                children: [
                  if (leading case final leading?) ...[
                    leading,
                    const SizedBox(width: Gap.m),
                  ],
                  if (compactTitle)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.5),
                      child: Text(title, style: titleStyle),
                    )
                  else
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(title, style: titleStyle),
                          RucMaybe(
                            child: switch (subtitle) {
                              null => null,
                              final subtitle => Container(
                                  alignment: Alignment.topLeft,
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(subtitle,
                                      style:
                                          t.rowMeta.copyWith(color: c.textTertiary)),
                                ),
                            },
                          ),
                        ],
                      ),
                    ),
                  if (trailing case final trailing?) ...[
                    const SizedBox(width: Gap.s),
                    if (compactTitle)
                      Expanded(child: Align(alignment: Alignment.centerRight, child: trailing))
                    else
                      trailing,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
