import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'motion.dart';
import 'motion_kit.dart';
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
    return Material(
      // 不描边、不投影：底色比卡片深一档，卡片靠这个色差浮起来；用 Material 绘制
      // 表面，里面的 InkWell 按压高亮才能落在卡片之上而不被遮挡。
      color: c.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.l, Gap.s, Gap.xs),
            child: Row(
              children: [
                Expanded(child: Text(title, style: context.type.label)),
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
  const RucTextButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.color,
  });

  final String label;
  final VoidCallback onPressed;

  /// 文字颜色。默认为 [RucTypography.action] 的人大红；放在反色或次级区域时可覆写。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final style = color == null
        ? context.type.action
        : context.type.action.copyWith(color: color);
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: Gap.m),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: style.color,
        overlayColor: style.color?.withValues(alpha: 0.10),
        shape: rucShape(Radii.inner),
      ),
      child: RucSwitcher(
        fast: true,
        resize: true,
        alignment: Alignment.center,
        child: Text(label, key: ValueKey(label), style: style),
      ),
    );
  }
}

/// 行内加载转圈：统一线宽与颜色，不吃到 Material 种子色。
class RucSpinner extends StatelessWidget {
  const RucSpinner({super.key, this.size = 18, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: color ??
              Theme.of(context).extension<RucColors>()?.textSecondary,
        ),
      );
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
      decoration: ShapeDecoration(
        color: c.brandMuted,
        shape: rucShape(Radii.mark),
      ),
      child: Text(label,
          style: context.type.badge.copyWith(color: c.brandOnMuted)),
    );
  }
}

/// 列表行尾的状态标签（处理中、已办结、待确认、草稿等）。
///
/// 全应用统一形态：小圆角色块（[Radii.mark]，与 [RucBadge] 同形），[tone] 非空时
/// 用该语义色叠一层淡底，为空时用浅灰底配次级文字；不改字重，不套胶囊。
class RucStatusTag extends StatelessWidget {
  const RucStatusTag({super.key, required this.label, this.tone});

  final String label;

  /// 语义色（如 `c.warning`、`c.positive`、`c.brand`）；为空表示中性浅灰。
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tone = this.tone;
    // 状态变了（处理中变成已办结）：底色渐变过去，字交替，宽度跟着字走。
    return AnimatedContainer(
      duration: Motion.enter,
      curve: Motion.enterCurve,
      padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 3),
      decoration: ShapeDecoration(
        color: tone == null
            ? c.surfaceMuted
            : Color.alphaBlend(tone.withValues(alpha: 0.14), c.surface),
        shape: rucShape(Radii.mark),
      ),
      child: RucSwitcher(
        resize: true,
        alignment: Alignment.center,
        child: Text(
          label,
          key: ValueKey((label, tone)),
          style: context.type.badge.copyWith(color: tone ?? c.textSecondary),
        ),
      ),
    );
  }
}

/// 页面分区／分组名，可选右侧文字动作（如「全部」「全选」）。
///
/// 左边比内容卡多缩进 [Gap.xs]，与页面大标题视觉对齐。[first] 为真时省去顶部
/// [Gap.xl]，贴着大标题下方自然衔接。
class RucSectionLabel extends StatelessWidget {
  const RucSectionLabel({
    super.key,
    required this.text,
    this.trailing,
    this.first = false,
  });

  final String text;
  final Widget? trailing;
  final bool first;

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(
          pageInset + Gap.xs,
          first ? 0 : Gap.xl,
          trailing == null ? pageInset : pageInset - Gap.s,
          trailing == null ? Gap.s : 0,
        ),
        child: Row(
          children: [
            Expanded(child: Text(text, style: context.type.label)),
            ?trailing,
          ],
        ),
      );
}

/// 列表行：一行标题加一行附注，可选前导标记与角标。
class RucListRow extends StatelessWidget {
  const RucListRow({
    super.key,
    required this.title,
    this.meta,
    this.badge,
    this.marked = false,
    this.trailing,
    this.titleEnd,
    this.below,
    this.titleStyle,
    this.onTap,
  });

  final String title;

  /// 跟在标题后面的；标题照旧换行。
  final Widget? titleEnd;

  /// 接在附注下面的，没有东西时自己不占高度。
  final Widget? below;

  /// 不给就是平常的标题样子。
  final TextStyle? titleStyle;

  /// 标题下的附注。没有可说的就不给——空着一行只是白占位置。
  final String? meta;

  /// 标题前的角标。
  final String? badge;

  /// 未读一类的圆点标记，挂在左边距里。
  final bool marked;

  /// 行尾的东西：推文的封面、订阅按钮。与文字顶端对齐，文字让出它的宽度。
  final Widget? trailing;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final name = Text.rich(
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
                        style: titleStyle ?? t.rowTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      );
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: Gap.l, vertical: Gap.s + 2),
        // 圆点挂在左边距里，不占文字的位置：有没有圆点，标题都与别的列表行左对齐。
        // 竖直方向与标题首行的视觉中线对齐；跟着字号走，不写死。
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // 一直在树里，读过以后淡掉：从详情页退回来时，正好看着它消失，知道
            // 这条算读过了。
            Positioned(
              left: -(Gap.l + _dot) / 2,
              top: (t.rowTitle.fontSize! * t.rowTitle.height!) / 2 - _dot / 2,
              child: RucUnreadDot(color: c.brand, shown: marked),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (titleEnd case final Widget end)
                        Row(mainAxisSize: MainAxisSize.min, children: [Flexible(child: name), end])
                      else
                        name,
                      if (meta case final String meta when meta.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(meta, style: t.rowMeta),
                      ],
                      ?below,
                    ],
                  ),
                ),
                if (trailing case final Widget trailing) ...[
                  const SizedBox(width: Gap.m),
                  trailing,
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 未读圆点的直径。
const _dot = RucUnreadDot.size;

/// 有新东西时挂在名字旁的圆点。
///
/// 不论有没有都占着位置，只改透明度：圆点出现时不挤动同一行的其余内容。
class RucUnreadDot extends StatelessWidget {
  const RucUnreadDot({super.key, required this.color, required this.shown});

  static const size = 6.0;

  final Color color;
  final bool shown;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: shown ? Motion.enter : Motion.exit,
        curve: shown ? Motion.enterCurve : Motion.exitCurve,
        child: SizedBox.square(
          dimension: _dot,
          child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
        ),
      );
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
    this.wrap = false,
  });

  final String label;

  /// 取值长了换行显示全，不截断。用在提交前要逐字核对的地方（助手代填的申请）。
  final bool wrap;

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
          crossAxisAlignment: wrap ? CrossAxisAlignment.start : CrossAxisAlignment.center,
          children: [
            // 换行时栏目名也可能很长（办事大厅的栏目动辄十几个字），让它也能折行。
            if (wrap)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.4),
                child: Text(label, style: t.rowTitle),
              )
            else
              Text(label, style: t.rowTitle),
            const SizedBox(width: Gap.l),
            // 选好回来，新的取值换掉旧的：交替淡入淡出，看得出是这一项变了。
            Expanded(
              child: RucSwitcher(
                alignment: Alignment.topRight,
                resize: wrap,
                child: SizedBox(
                  key: ValueKey(empty ? null : value),
                  width: double.infinity,
                  child: Text(
                    empty ? (placeholder ?? '') : value,
                    style: t.body.copyWith(
                      color: empty ? c.textTertiary : c.textSecondary,
                    ),
                    textAlign: TextAlign.right,
                    maxLines: wrap ? null : 1,
                    overflow: wrap ? TextOverflow.visible : TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            if (onTap != null) ...[
              const SizedBox(width: Gap.xs),
              Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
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

  /// 未读一类的圆点标记，挂在左边距里。
  final bool marked;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        // 左边与卡片标题同一条线（[RucCard] 的标题缩进 Gap.xl）；圆点挂在这段
        // 左边距的正中，不把标题往右推。
        padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.l, Gap.s),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            Positioned(
              left: -(Gap.xl + _dot) / 2,
              child: RucUnreadDot(color: c.brand, shown: marked),
            ),
            Row(
              children: [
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
          ],
        ),
      ),
    );
  }
}

/// 可选中的胶囊，用于筛选条。
///
/// 选中的实心深色，其余白底——放在页面底色上。与校园卡流水的类别筛选、课表的
/// 星期条是同一种写法。字重随状态走按钮与行标题两个角色，调用处不改。
///
/// 选中与否换底色、字色，按即时反馈那一档过渡：[Material] 的 color 不做补间，直接
/// 给它新颜色是硬切。字重不过渡，直接换：粗细一补间，字宽跟着一路变，胶囊会抖。
/// 点下去配一下轻触感，规范要求选择类操作的触感与视觉反馈一起出现。
///
/// 放在白色表面上（表单的一栏里）时给 [muted]：未选中的用浅灰底，白底叠白底看不出
/// 是能点的东西。
class RucChip extends StatelessWidget {
  const RucChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.muted = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return TweenAnimationBuilder<double>(
      // 0 是未选中，1 是选中；底色与字色都按它插值。
      tween: Tween(end: selected ? 1 : 0),
      duration: Motion.press,
      curve: Motion.pressCurve,
      builder: (context, on, _) => Material(
        color: Color.lerp(muted ? c.surfaceMuted : c.surface, c.textPrimary, on),
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          highlightColor: (selected ? c.surface : c.textPrimary)
              .withValues(alpha: selected ? 0.16 : 0.08),
          onTap: () {
            HapticFeedback.selectionClick();
            onPressed();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: 10),
            // 胶囊上的字可能换（课程查询的学期胶囊显示所选学期）：新旧交替，不硬切。
            child: RucSwitcher(
              fast: true,
              resize: true,
              alignment: Alignment.center,
              child: Text(
                label,
                key: ValueKey(label),
                // 两种字的行高不同：撑成一样高，选中时胶囊不缩、同一排的不错开。
                strutStyle: StrutStyle.fromTextStyle(t.rowTitle, forceStrutHeight: true),
                style: (selected ? t.button : t.rowTitle)
                    .copyWith(color: Color.lerp(c.textPrimary, c.surface, on)),
              ),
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
    this.onSubmitted,
    this.onChanged,
    this.onPage = false,
    this.autofocus = false,
    this.busy = false,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onSubmitted;

  /// 本地即时筛选（如磁贴库）在输入变化时触发；网络搜索留在 [onSubmitted]。
  final ValueChanged<String>? onChanged;

  /// 边输边搜、结果还没回来：清除键的位置换成转圈，已有的结果留在下面。
  final bool busy;

  /// 一进页面就该输入的（专门的搜索页）弹出键盘。
  final bool autofocus;

  /// 直接压在页面底色上（服务页、通知页）时用白底；放在白色面板里时用浅灰底，
  /// 否则白底叠白底，看不出这里能输入。
  final bool onPage;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    // 44 高：这是能点的东西，按触控目标的下限来，不按「看着精致」来。
    return Container(
      height: 44,
      padding: const EdgeInsets.only(left: Gap.l, right: Gap.xs),
      decoration: ShapeDecoration(
        color: onPage ? c.surface : c.surfaceMuted,
        shape: rucShape(Radii.control),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 20, color: c.textSecondary),
          const SizedBox(width: Gap.s),
          Expanded(
            child: TextField(
              controller: controller,
              autofocus: autofocus,
              style: t.rowTitle,
              textInputAction: TextInputAction.search,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              decoration: InputDecoration.collapsed(
                hintText: hint,
                hintStyle: t.rowTitle.copyWith(color: c.textTertiary),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: controller,
            // 有字时清除键长出来，清空时缩回去；热区保底 44×44。
            builder: (context, _) => RucSwitcher(
              fast: true,
              scale: true,
              alignment: Alignment.center,
              child: busy
                  ? const SizedBox.square(
                      key: ValueKey('busy'),
                      dimension: 44,
                      child: Center(child: RucSpinner(size: 16)),
                    )
                  : controller.text.isEmpty
                  ? const SizedBox(key: ValueKey('empty'), width: Gap.m)
                  : RucPressScale(
                      key: const ValueKey('clear'),
                      scale: 0.88,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          controller.clear();
                          onChanged?.call('');
                          onSubmitted?.call('');
                        },
                        child: SizedBox.square(
                          dimension: 44,
                          child: Center(
                            child: Icon(Icons.close_rounded, size: 18, color: c.textTertiary),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 表单输入框：编辑内核交由 Material 的 [TextField]，装饰层走本应用的 G2 圆角与色彩令牌。
///
/// 默认带填充底（放在白底面板／卡片里用 `surfaceMuted`，压在页面底色上时传 `onPage: true`）；
/// 嵌在白色分组行里的无边框输入用 [RucTextField.inline]。
class RucTextField extends StatelessWidget {
  const RucTextField({
    super.key,
    required this.controller,
    this.focusNode,
    this.hint,
    this.style,
    this.hintStyle,
    this.textAlign = TextAlign.start,
    this.autofocus = false,
    this.enabled = true,
    this.readOnly = false,
    this.obscureText = false,
    this.minLines = 1,
    this.maxLines = 1,
    this.maxLength,
    this.keyboardType,
    this.textInputAction,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
    this.onPage = false,
    this.radius,
    this.padding,
    this.minHeight,
  }) : _inline = false;

  /// 无底色、无外框的行内输入，用于白底卡片／表单行内。
  const RucTextField.inline({
    super.key,
    required this.controller,
    this.focusNode,
    this.hint,
    this.style,
    this.hintStyle,
    this.textAlign = TextAlign.start,
    this.autofocus = false,
    this.enabled = true,
    this.readOnly = false,
    this.obscureText = false,
    this.minLines = 1,
    this.maxLines = 1,
    this.maxLength,
    this.keyboardType,
    this.textInputAction,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
    this.padding,
  })  : _inline = true,
        onPage = false,
        radius = null,
        minHeight = null;

  final TextEditingController controller;

  /// 外面要知道它有没有焦点时给（输入时不拿外面的值盖掉）。
  final FocusNode? focusNode;
  final String? hint;
  final TextStyle? style;
  final TextStyle? hintStyle;
  final TextAlign textAlign;
  final bool autofocus;
  final bool enabled;
  final bool readOnly;
  final bool obscureText;
  final int? minLines;
  final int? maxLines;
  final int? maxLength;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool onPage;
  final double? radius;
  final EdgeInsetsGeometry? padding;
  final double? minHeight;
  final bool _inline;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final textStyle = style ?? t.body.copyWith(color: c.textPrimary);
    final field = TextField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      enabled: enabled,
      readOnly: readOnly,
      obscureText: obscureText,
      textAlign: textAlign,
      minLines: minLines,
      maxLines: maxLines,
      maxLength: maxLength,
      maxLengthEnforcement:
          maxLength == null ? null : MaxLengthEnforcement.enforced,
      buildCounter: maxLength == null
          ? null
          : (_, {required currentLength, required isFocused, maxLength}) => null,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      inputFormatters: inputFormatters,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      style: textStyle,
      decoration: InputDecoration.collapsed(
        hintText: hint,
        hintStyle: hintStyle ?? textStyle.copyWith(color: c.textTertiary),
      ),
    );
    if (_inline) {
      return padding == null ? field : Padding(padding: padding!, child: field);
    }
    final multiline = (minLines ?? 1) > 1 || maxLines == null || (maxLines ?? 1) > 1;
    return Container(
      constraints: BoxConstraints(minHeight: minHeight ?? 48),
      alignment: multiline ? Alignment.topLeft : Alignment.centerLeft,
      padding: padding ??
          const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      decoration: ShapeDecoration(
        color: onPage ? c.surface : c.surfaceMuted,
        shape: rucShape(radius ?? Radii.control),
      ),
      child: field,
    );
  }
}

/// 主按钮：56 高的厚按钮，图标在字前。
///
/// [primary] 为真时是黑底白字，一屏只给一个；其余是白底黑字，压在页面底色上。
/// 不用人大红填色——红色留给钱。
class RucButton extends StatelessWidget {
  const RucButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.detail,
    this.primary = false,
    this.muted = false,
    this.busy = false,
    this.hug = false,
    this.danger = false,
    this.pill = false,
    this.incomplete = false,
  });

  final String label;

  /// 要填的还没填完：与按不了的一样淡下去，但仍能按，按了由 [onPressed] 说明还差什么。
  final bool incomplete;

  /// 清空、删除这类，字用人大红。
  final bool danger;
  final IconData? icon;

  /// 跟在字后面、淡一档的一个数（安装包的大小）。
  final String? detail;
  final VoidCallback? onPressed;
  final bool primary;

  /// 按字的宽放（与别的东西排在一行里），左右留白由按钮自己带；不给就照父级的宽撑满。
  final bool hug;

  /// 两头圆，给整页只有这一个动作的介绍页用。
  final bool pill;

  /// 放在白底面板上的次要按钮用浅灰底：白底按钮在白底上看不出是按钮。
  final bool muted;

  /// 点下去之后、结果回来之前。按钮保持原样大小，只把字换成转圈，免得版面跳。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onPressed != null && !busy;

    return AnimatedOpacity(
      opacity: onPressed == null || (incomplete && !busy) ? 0.4 : 1,
      duration: Motion.press,
      curve: Motion.pressCurve,
      child: RucPressScale(
        scale: 0.97,
        enabled: enabled,
        child: TweenAnimationBuilder<double>(
          // 0 是次要，1 是主要：办完了从「提交」变成「已提交」这类，底色与字色一起过渡。
          tween: Tween(end: primary ? 1 : 0),
          duration: Motion.press,
          curve: Motion.pressCurve,
          builder: (context, on, _) => _face(
            context,
            bg: Color.lerp(muted ? c.surfaceMuted : c.surface, c.textPrimary, on)!,
            fg: Color.lerp(danger ? c.brand : c.textPrimary, c.surface, on)!,
            enabled: enabled,
          ),
        ),
      ),
    );
  }

  Widget _face(BuildContext context, {required Color bg, required Color fg, required bool enabled}) => Material(
      color: bg,
      shape: pill ? const StadiumBorder() : rucShape(Radii.control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        highlightColor: fg.withValues(alpha: primary ? 0.16 : 0.08),
        onTap: enabled ? onPressed : null,
        child: SizedBox(
          height: actionHeight,
          child: Center(
            widthFactor: hug ? 1 : null,
            // 字与转圈在原地交替淡入淡出，按钮的大小不变。
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: hug ? Gap.l : 0),
              child: RucSwitcher(
                fast: true,
                alignment: Alignment.center,
                child: busy
                  ? RucSpinner(
                      key: const ValueKey('busy'),
                      size: 20,
                      color: fg,
                    )
                  : Row(
                      // 按钮改口（「预约」变成「取消预约」）与换成转圈同样交替。
                      key: ValueKey((label, icon)),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[
                          Icon(icon, size: 20, color: fg),
                          const SizedBox(width: Gap.s + 2),
                        ],
                        // 窄屏又放大字号时排不下：省略，不溢出。
                        Flexible(
                          child: Text(label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.type.button.copyWith(color: fg)),
                        ),
                        if (detail case final detail?) ...[
                          const SizedBox(width: Gap.s),
                          Flexible(
                            child: Text(detail,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.type.figureS.copyWith(color: fg.withValues(alpha: 0.72))),
                          ),
                        ],
                      ],
                    ),
              ),
            ),
          ),
        ),
      ),
    );
}

/// 分页取的列表：已取到的一条条，末尾一个「加载更多」。
///
/// 追加一页时三件事在一处交代：新取到的那一批淡入，而不是在按钮的位置一下子冒出来、
/// 把按钮顶下去；取的途中按钮转圈；没有下一页了，按钮收起，而不是突然消失。
///
/// 建出来时已有的那些不再淡入：它们随整块内容一起由外面（[RucAsync]）淡入过了。
/// 条数变少是从第一页重新取了（下拉刷新），原地更新，不算追加。整个换了一份列表
/// （换了排法、学期、关键字）也不算追加：调用处要给它换一个 key，否则多出来的几条
/// 会被当成新取到的一批。
class RucLoadMore extends StatefulWidget {
  const RucLoadMore({
    super.key,
    required this.children,
    required this.hasMore,
    required this.busy,
    required this.label,
    required this.onLoadMore,
    this.buttonPadding = const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
  });

  final List<Widget> children;

  /// 还有下一页。为假时按钮收起。
  final bool hasMore;

  /// 正在取下一页。
  final bool busy;
  final String label;
  final VoidCallback onLoadMore;
  final EdgeInsetsGeometry buttonPadding;

  @override
  State<RucLoadMore> createState() => _RucLoadMoreState();
}

class _RucLoadMoreState extends State<RucLoadMore> {
  /// 上一次画出来的条数。
  late int _count;

  /// 建出来以后追加的每一批从第几条起。
  final _batches = <int>[];

  @override
  void initState() {
    super.initState();
    // 不能写成 late 的初始值：那要到第一次读它时才求值，那时 widget 已经是新的了。
    _count = widget.children.length;
  }

  @override
  void didUpdateWidget(RucLoadMore old) {
    super.didUpdateWidget(old);
    final count = widget.children.length;
    if (count > _count) {
      _batches.add(_count);
    } else if (count < _count) {
      _batches.clear();
    }
    _count = count;
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.children;
    final starts = [0, ..._batches, items.length];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...items.sublist(0, starts[1]),
        for (var i = 1; i < starts.length - 1; i++)
          _FadeIn(
            key: ValueKey(starts[i]),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: items.sublist(starts[i], starts[i + 1]),
            ),
          ),
        RucExpand(
          open: widget.hasMore,
          builder: (_) => Padding(
            padding: widget.buttonPadding,
            child: RucButton(
              label: widget.label,
              busy: widget.busy,
              onPressed: widget.busy ? null : widget.onLoadMore,
            ),
          ),
        ),
      ],
    );
  }
}

/// 第一次建出来时淡入，之后不再动。
class _FadeIn extends StatefulWidget {
  const _FadeIn({super.key, required this.child});

  final Widget child;

  @override
  State<_FadeIn> createState() => _FadeInState();
}

class _FadeInState extends State<_FadeIn> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter)..forward();
  late final _opacity = CurvedAnimation(parent: _controller, curve: Motion.enterCurve);

  @override
  void dispose() {
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _opacity, child: widget.child);
}

/// 次一级的按钮：描边，不填色。
///
/// 状态块里的动作用它，与表单底部那个填色的提交按钮分开。「重试」「登录」是**从
/// 一个死胡同里走出去**，不是提交什么东西；用同样的实心大按钮，一张出错的卡片会
/// 比它旁边正常的卡片还抢眼。
class RucOutlineButton extends StatelessWidget {
  const RucOutlineButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return RucPressScale(
      scale: 0.97,
      child: Material(
        color: Colors.transparent,
        // 36 高，与 [RucTextButton] 同取小块那一档。
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Radii.inner),
          side: BorderSide(color: c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.xl, vertical: Gap.s),
              child: Center(
                widthFactor: 1,
                child: Text(label, style: context.type.action),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 状态提示：加载中、出错、需要登录、没有内容，都用它。
///
/// **居中成一块，不是左对齐的一段话。**这几种状态的共同点是「这里本该有内容，
/// 但没有」——它要占住那块空位、给出下一步，而不是像正文一样从左边起排。
///
/// [icon] 只给「不对劲」的状态用：出错、没网、要登录。空空态不给——没有内容是常
/// 态，配个图标反而像出了事。
///
/// 动作分两级：[actionLabel] 是走出去的那一步，描边按钮；[secondaryLabel] 是给
/// 排查用的旁路（「复制错误信息」），弱到不与主动作争。两个一样红的链接并排，等于
/// 没有主次。
class RucMessage extends StatelessWidget {
  const RucMessage({
    super.key,
    required this.text,
    this.detail,
    this.icon,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
  });

  final String text;

  /// 正文下面的一行附注。**这里放的是给用户看的话**，不是错误对象——原始报错走
  /// [RucFailure] 的「复制错误信息」。
  final String? detail;

  final IconData? icon;

  final String? actionLabel;
  final VoidCallback? onAction;

  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  /// 加载中的占位。高度与有图标的状态块接近，内容到达时不会跳一大下。
  static Widget loading() => const SizedBox(
        height: 120,
        child: Center(child: RucDelayedSpinner()),
      );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final hasAction = actionLabel != null && onAction != null;
    final hasSecondary = secondaryLabel != null && onSecondary != null;

    final calm = icon == null && !hasAction;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: Gap.xl,
        vertical: calm ? Gap.xxl : Gap.xl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (icon != null) ...[
            Container(
              width: 44,
              height: 44,
              decoration:
                  BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
              child: Icon(icon, size: 21, color: c.textTertiary),
            ),
            const SizedBox(height: Gap.m),
          ],
          Text(
            text,
            style: calm ? t.body.copyWith(color: c.textSecondary) : t.rowTitle,
            textAlign: TextAlign.center,
          ),
          if (detail != null) ...[
            const SizedBox(height: Gap.xs),
            Text(detail!,
                style: t.rowMeta,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis),
          ],
          if (hasAction) ...[
            const SizedBox(height: Gap.l),
            RucOutlineButton(label: actionLabel!, onPressed: onAction!),
          ],
          if (hasSecondary) ...[
            SizedBox(height: hasAction ? Gap.s : Gap.m),
            // 旁路做得比附注还轻：需要的人找得到，不需要的人看不见它在那儿。
            InkWell(
              onTap: onSecondary,
              customBorder: rucShape(Radii.inner),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: Gap.m, vertical: Gap.xs),
                child: Text(secondaryLabel!,
                    style: t.rowMeta.copyWith(color: c.textTertiary)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 白色分组里的一行。连着的几行合成一块圆角白底：只有第一行与最后一行带圆角，
/// 行与行之间不画线，靠留白分开。
///
/// 长清单（「全部服务」三百多项）用它逐项包一层，仍然能交给 `ListView.builder`
/// 按需建行；整块包在一个容器里就得一次建完。
class RucGroupedItem extends StatelessWidget {
  const RucGroupedItem({
    super.key,
    required this.first,
    required this.last,
    required this.child,
  });

  final bool first;
  final bool last;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const r = Radius.circular(Radii.card);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Material(
        color: context.colors.surface,
        // 前后加了、删了一行，这一行成了头一行或末一行：圆角与留白一起过渡。
        animationDuration: Motion.of(context, Motion.enter),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(
            top: first ? r : Radius.zero,
            bottom: last ? r : Radius.zero,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: AnimatedPadding(
          duration: Motion.of(context, Motion.enter),
          curve: Motion.enterCurve,
          padding: EdgeInsets.only(top: first ? Gap.s : 0, bottom: last ? Gap.s : 0),
          child: child,
        ),
      ),
    );
  }
}

/// 多选的勾选框：没选是一圈描边，选中填成深色、白勾从小长出来。待办、批量选择、清单都用它。
///
/// 只画样子；点击、触感与读屏由外面整行给。[square] 是小圆角方块，给「以后都允许」这类附带
/// 的选项。
class RucTick extends StatelessWidget {
  const RucTick({super.key, required this.on, this.size = 22, this.square = false});

  final bool on;
  final double size;
  final bool square;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final reduced = Motion.reduced(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: on ? 1 : 0),
      duration: Motion.press,
      curve: Motion.pressCurve,
      builder: (context, t, check) {
        final side = BorderSide(color: Color.lerp(c.textTertiary, c.textPrimary, t)!, width: 1.6);
        return Container(
          width: size,
          height: size,
          decoration: ShapeDecoration(
            color: c.textPrimary.withValues(alpha: t),
            shape: square ? rucShape(Radii.mark).copyWith(side: side) : CircleBorder(side: side),
          ),
          child: t == 0
              ? null
              : Opacity(
                  opacity: t,
                  child: Transform.scale(scale: reduced ? 1 : 0.6 + 0.4 * t, child: check),
                ),
        );
      },
      child: Icon(Icons.check_rounded, size: size * 0.68, color: c.surface),
    );
  }
}

/// 分段控件：同一样东西的几种看法之间切换（制作页顶栏的「对话 / 预览」、迷你应用的
/// Segmented）。胶囊里几段，选中的一段 `textPrimary` 底、背景色字，换一段时深色块滑过去。[dots] 给了就在对应那段
/// 字的右上角挂一个红点（那一边有没看到的新东西）；[onSurface] 放在白色卡片里时用浅灰底。
/// [expanded] 占满整行、几段等宽，用卡片的圆角：日期条、整页的两种看法。
class RucSegmented extends StatelessWidget {
  const RucSegmented({
    super.key,
    required this.labels,
    required this.selected,
    required this.onChanged,
    this.dots,
    this.onSurface = false,
    this.expanded = false,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChanged;
  final List<bool>? dots;
  final bool onSurface;
  final bool expanded;

  /// 一段左右的留白。
  static const _inset = Gap.l;

  /// 深色块离外框多远。
  double get _gap => expanded ? Gap.xs : 3;

  @override
  Widget build(BuildContext context) => expanded
      ? LayoutBuilder(
          builder: (context, box) =>
              _bar(context, List.filled(labels.length, (box.maxWidth - 2 * _gap) / labels.length)),
        )
      : _bar(context, _natural(context));

  /// 每段按自己的字宽。深色块要知道从哪滑到哪，所以先量。
  List<double> _natural(BuildContext context) {
    final t = context.type;
    final scaler = MediaQuery.textScalerOf(context);
    final base = DefaultTextStyle.of(context).style;
    return [
      for (final label in labels)
        () {
          final p = TextPainter(
            text: TextSpan(text: label, style: base.merge(t.button)),
            textDirection: Directionality.of(context),
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final w = p.width.ceilToDouble() + 2 * _inset;
          p.dispose();
          return w;
        }(),
    ];
  }

  Widget _bar(BuildContext context, List<double> widths) {
    final c = context.colors;
    final t = context.type;
    final track = onSurface ? c.surfaceMuted : c.surface;
    final starts = [0.0];
    for (final w in widths) {
      starts.add(starts.last + w);
    }

    Widget segment(int i, double on) {
      final dot = dots != null && i < dots!.length && dots![i];
      return Semantics(
        selected: selected == i,
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (selected != i) HapticFeedback.selectionClick();
            onChanged(i);
          },
          child: Container(
            width: widths[i],
            constraints: BoxConstraints(minHeight: expanded ? 44 : 36),
            padding: EdgeInsets.symmetric(horizontal: expanded ? Gap.xs : 0),
            child: Center(
              // 不给就会撑满父级的高（顶栏里那一行）。
              heightFactor: 1,
              // 红点挂在字的右上角、不占位置，字才居中。
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Text(labels[i],
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: t.button.copyWith(color: Color.lerp(c.textPrimary, c.surface, on))),
                  Positioned(
                    top: 0,
                    right: -(6 + Gap.xs),
                    child: AnimatedOpacity(
                      opacity: dot ? 1 : 0,
                      duration: Motion.press,
                      curve: Motion.pressCurve,
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: EdgeInsets.all(_gap),
      decoration: ShapeDecoration(
        color: track,
        shape: expanded ? rucShape(Radii.card) : const StadiumBorder(),
      ),
      // 深色块从原来那段滑到新的一段，经过的字跟着变色。滑到一半又点了别的，从半路接着走。
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: selected.toDouble()),
        duration: Motion.of(context, Motion.enter),
        curve: Motion.enterCurve,
        builder: (context, at, _) {
          final from = at.floor().clamp(0, labels.length - 1);
          final to = at.ceil().clamp(0, labels.length - 1);
          final f = at - at.floor();
          return Stack(
            children: [
              PositionedDirectional(
                start: starts[from] + (starts[to] - starts[from]) * f,
                top: 0,
                bottom: 0,
                width: widths[from] + (widths[to] - widths[from]) * f,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: c.textPrimary,
                    shape: expanded ? rucShape(Radii.concentric(Radii.card, _gap)) : const StadiumBorder(),
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < labels.length; i++) segment(i, (1 - (at - i).abs()).clamp(0.0, 1.0)),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
