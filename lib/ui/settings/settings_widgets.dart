import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/tokens.dart';

/// 设置页的分组：可选的组名、几行、可选的组下说明。
///
/// 说明写在组下面而不是挤进行里：行只说「这是什么、现在是什么」，「改了会怎样」
/// 放在下面一句话里。iOS 与 Android 的设置都是这么排的。
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.label,
    this.footer,
    required this.children,
  });

  final String? label;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label case final label?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(label, style: t.label),
          )
        else
          const SizedBox(height: Gap.l),
        for (final (i, row) in children.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == children.length - 1,
            child: row,
          ),
        if (footer case final footer?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
            child: Text(footer,
                style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
      ],
    );
  }
}

/// 设置首页的一类：图标、名称、当前取值、›。
///
/// 只有首页这一层带图标，帮人一眼找到类别；进了二级页全是设置项，不再带图标。
class SettingsCategoryRow extends StatelessWidget {
  const SettingsCategoryRow({
    super.key,
    required this.icon,
    required this.title,
    this.value,
    this.dot = false,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? value;

  /// 取值前挂一个红点：这一类里有新东西（关于里有新版本）。
  final bool dot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return _Row(
      onTap: onTap,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
        child: Icon(icon, size: 20, color: c.textPrimary),
      ),
      title: title,
      trailing: _ValueChevron(value: value, dot: dot),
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
  });

  final String title;
  final String? subtitle;

  /// 右侧的当前取值，后面跟 ›。
  final String? value;

  /// 给了就替换掉「取值 ›」。
  final Widget? trailing;
  final VoidCallback? onTap;

  /// false 时整行变灰、点不了，取值照样显示：它取决于上面的开关，开关关着时没有作用。
  final bool enabled;

  @override
  Widget build(BuildContext context) => _Row(
        onTap: enabled ? onTap : null,
        title: title,
        subtitle: subtitle,
        enabled: enabled,
        trailing: trailing ??
            (onTap == null ? null : _ValueChevron(value: value)),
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
  });

  final String title;
  final String? subtitle;
  final bool selected;

  /// null 表示不可用，整行变灰。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        child: _Row(
          onTap: onTap,
          title: title,
          subtitle: subtitle,
          enabled: onTap != null,
          trailing: AnimatedOpacity(
            opacity: selected ? 1 : 0,
            duration: selected ? Motion.press : Motion.exit,
            curve: selected ? Motion.pressCurve : Motion.exitCurve,
            child: Icon(Icons.check_rounded,
                size: 22, color: context.colors.textPrimary),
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
      onChanged: onChanged,
      activeTrackColor: c.textPrimary,
      activeThumbColor: c.surface,
      inactiveTrackColor: c.border,
      inactiveThumbColor: c.surface,
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      thumbIcon: const WidgetStatePropertyAll(null),
    );
  }
}

class _ValueChevron extends StatelessWidget {
  const _ValueChevron({this.value, this.dot = false});

  final String? value;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dot) ...[
          RucUnreadDot(color: c.brand, shown: true),
          const SizedBox(width: Gap.s - 2),
        ],
        if (value case final value?)
          Text(value,
              style: context.type.rowMeta.copyWith(color: c.textSecondary)),
        const SizedBox(width: 2),
        Icon(Icons.chevron_right_rounded, size: 22, color: c.textTertiary),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: Gap.l, vertical: Gap.s + 2),
            child: Row(
              children: [
                if (leading case final leading?) ...[
                  leading,
                  const SizedBox(width: Gap.m + 2),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: t.rowTitle),
                      if (subtitle case final subtitle?)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(subtitle,
                              style:
                                  t.rowMeta.copyWith(color: c.textTertiary)),
                        ),
                    ],
                  ),
                ),
                if (trailing case final trailing?) ...[
                  const SizedBox(width: Gap.s),
                  trailing,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
