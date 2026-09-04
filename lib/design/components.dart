import 'package:flutter/material.dart';

import 'tokens.dart';

/// 自建的组件层。
///
/// 组件不多也不该多：每加一个就多一处要维护的观感。新组件的加入门槛是「同一种
/// 形状在三处以上出现，或者它是某类交互在本应用里的唯一形态」，不是「看起来可以
/// 抽一下」。

/// 卡片外壳：标题行加内容。「今天」页的每一块信息都是一张卡片。
class RucCard extends StatelessWidget {
  const RucCard({
    super.key,
    required this.title,
    required this.child,
    this.action,
  });

  final String title;

  /// 标题右侧的动作，通常是「更多」。
  final Widget? action;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(Radii.card),
        border: Border.all(color: c.border, width: 0.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.s, Gap.s),
            child: Row(
              children: [
                Expanded(child: Text(title, style: context.type.cardTitle)),
                ?action,
              ],
            ),
          ),
          child,
          const SizedBox(height: Gap.s),
        ],
      ),
    );
  }
}

/// 文字按钮。用在卡片标题行与状态提示里。
class RucTextButton extends StatelessWidget {
  const RucTextButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: Gap.m),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.pill),
        ),
      ),
      child: Text(label, style: context.type.action),
    );
  }
}

/// 小角标，如「置顶」。
class RucBadge extends StatelessWidget {
  const RucBadge({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: c.brandMuted,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(label,
          style: context.type.badge.copyWith(color: c.brandOnMuted)),
    );
  }
}

/// 列表行：一行标题加一行附注，可选前导标记与角标。
class RucListRow extends StatelessWidget {
  const RucListRow({
    super.key,
    required this.title,
    this.meta,
    this.badge,
    this.marked = false,
    this.onTap,
  });

  final String title;

  /// 标题下的附注。没有可说的就不给——空着一行只是白占位置。
  final String? meta;

  /// 标题前的角标。
  final String? badge;

  /// 左侧的圆点标记，用于未读一类的状态。
  final bool marked;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: Gap.l, vertical: Gap.s + 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 圆点与标题首行的视觉中线对齐；跟着字号走，不写死。
            Padding(
              padding: EdgeInsets.only(
                  top: (t.rowTitle.fontSize! * t.rowTitle.height!) / 2 - 3),
              child: SizedBox(
                width: 6,
                height: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: marked ? c.brand : Colors.transparent,
                  ),
                ),
              ),
            ),
            const SizedBox(width: Gap.s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(children: [
                      if (badge != null) ...[
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: RucBadge(label: badge!),
                        ),
                        const TextSpan(text: ' '),
                      ],
                      TextSpan(text: title),
                    ]),
                    style: t.rowTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (meta case final String meta when meta.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(meta, style: t.rowMeta),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 表单行：左边是字段名，右边是当前取值，点开去改。
///
/// 与 [RucListRow] 的区别不只是排版。那个是「一条内容」——标题在上、附注在下，
/// 读的是内容本身；这个是「一个待填的字段」——名称与取值左右分列，读的是「这一
/// 项现在是什么」。把表单字段套用列表行的样子，它就会被当成一段静态文字，没人
/// 想到可以点。
class RucFieldRow extends StatelessWidget {
  const RucFieldRow({
    super.key,
    required this.label,
    required this.value,
    this.placeholder,
    this.onTap,
  });

  final String label;

  /// 当前取值。为空时显示 [placeholder]，用弱一级的颜色。
  final String value;
  final String? placeholder;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final empty = value.isEmpty;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            Text(label, style: t.rowTitle),
            const SizedBox(width: Gap.l),
            Expanded(
              child: Text(
                empty ? (placeholder ?? '') : value,
                style: t.body.copyWith(
                  color: empty ? c.textTertiary : c.textSecondary,
                ),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (onTap != null) ...[
              const SizedBox(width: Gap.xs),
              Icon(Icons.chevron_right, size: 18, color: c.textTertiary),
            ],
          ],
        ),
      ),
    );
  }
}

/// 一行放得下的列表行：标记、角标、标题、右侧时间。
///
/// 「今天」页上的卡片是概览，不是列表页。用 [RucListRow] 那样每条占两行，五条
/// 就把整屏吃掉了，其余卡片全被挤到折叠线以下——概览也就不成其为概览。标题在这
/// 里截断到一行，完整内容在「更多」的列表页里。
class RucCompactRow extends StatelessWidget {
  const RucCompactRow({
    super.key,
    required this.title,
    required this.trailing,
    this.badge,
    this.marked = false,
    this.onTap,
  });

  final String title;

  /// 右侧的短附注，通常是时间。
  final String trailing;

  final String? badge;

  /// 左侧的圆点标记，用于未读一类的状态。
  final bool marked;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
        child: Row(
          children: [
            SizedBox(
              width: 6,
              height: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: marked ? c.brand : Colors.transparent,
                ),
              ),
            ),
            const SizedBox(width: Gap.s),
            if (badge != null) ...[
              RucBadge(label: badge!),
              const SizedBox(width: Gap.xs + 2),
            ],
            Expanded(
              child: Text(title,
                  style: t.rowTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: Gap.s),
            // 时间用等宽数字，右边缘才对得齐。
            Text(trailing,
                style: t.rowMeta.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ],
        ),
      ),
    );
  }
}

/// 可选中的胶囊，用于筛选条。
class RucChip extends StatelessWidget {
  const RucChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.brandMuted : c.surfaceMuted,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.pill),
        side: BorderSide(color: selected ? c.brandOnMuted : c.border, width: 0.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: 6),
          child: Text(
            label,
            style: context.type.rowMeta.copyWith(
              fontSize: 13,
              color: selected ? c.brandOnMuted : c.textSecondary,
              fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}

/// 搜索框。
///
/// 这是「不重写编辑引擎，但装饰层整个换掉」那条界限的落地。编辑仍由 Material 的
/// [TextField] 负责——输入法组合、选区手柄、放大镜、自动填充、无障碍语义都在
/// [EditableText] 里，自己实现必然出问题。而 `InputDecoration.collapsed` 把
/// Material 那层装饰全部去掉，剩下一个裸编辑区，外面的底色、圆角、图标、清除按钮
/// 都是这里自己画的。光标与选区的颜色由编辑内核绘制，走主题里的
/// [TextSelectionThemeData]，换掉装饰不影响它们。
///
/// 搜索在提交时触发，不在每次按键时触发：这个接口不快，逐字发请求既拖慢输入也
/// 白白打服务端。
class RucSearchField extends StatelessWidget {
  const RucSearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: Gap.m),
      decoration: BoxDecoration(
        color: c.surfaceMuted,
        borderRadius: BorderRadius.circular(Radii.pill),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Row(
        children: [
          Icon(Icons.search, size: 17, color: c.textTertiary),
          const SizedBox(width: Gap.s),
          Expanded(
            child: TextField(
              controller: controller,
              style: t.rowTitle,
              textInputAction: TextInputAction.search,
              onSubmitted: onSubmitted,
              decoration: InputDecoration.collapsed(
                hintText: hint,
                hintStyle: t.rowTitle.copyWith(color: c.textTertiary),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: controller,
            builder: (context, _) => controller.text.isEmpty
                ? const SizedBox.shrink()
                : GestureDetector(
                    onTap: () {
                      controller.clear();
                      onSubmitted('');
                    },
                    child: Icon(Icons.close, size: 17, color: c.textTertiary),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 状态提示：加载中、出错、需要登录、没有内容，都用它。
///
/// 出错时把原始错误显示出来而不是收成一句「加载失败」。这个应用面对的是学校那
/// 一堆各行其是的系统，出错时能看到服务端到底说了什么，比看到一句体面的空话有
/// 用得多。
class RucMessage extends StatelessWidget {
  const RucMessage({
    super.key,
    required this.text,
    this.detail,
    this.actionLabel,
    this.onAction,
    this.secondaryAction,
  });

  final String text;

  /// 正文下面的一行附注。**这里放的是给用户看的话**，不是错误对象——原始报错走
  /// [RucFailure] 的「复制错误信息」。
  final String? detail;

  final String? actionLabel;
  final VoidCallback? onAction;

  /// 主动作右边的次动作，如「复制错误信息」。
  final Widget? secondaryAction;

  /// 加载中的占位，与 [RucMessage] 高度一致，避免内容到达时卡片跳一下。
  static Widget loading() => const SizedBox(
        height: 96,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: t.body),
          if (detail != null) ...[
            const SizedBox(height: Gap.xs),
            Text(detail!,
                style: t.rowMeta, maxLines: 4, overflow: TextOverflow.ellipsis),
          ],
          if ((actionLabel != null && onAction != null) ||
              secondaryAction != null) ...[
            const SizedBox(height: Gap.xs),
            Row(
              children: [
                if (actionLabel != null && onAction != null) ...[
                  RucTextButton(label: actionLabel!, onPressed: onAction!),
                  const SizedBox(width: Gap.l),
                ],
                ?secondaryAction,
              ],
            ),
          ],
        ],
      ),
    );
  }
}
