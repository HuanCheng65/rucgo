import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'card_format.dart';

// 校园卡上各张办事面板（缴费、充值、挂失、改密码、改限额）共用的骨架与零件，
// 好让它们长成一个样子。骨架就是 [RucSheetFrame]：
//
//   标题行，右侧至多一个文字动作
//   一行说明（房间、账号、从哪张卡转入）
//   主角 —— 金额或状态，最大的字
//   选择与要填的
//   出问题时的一行提示，整宽主按钮
//
// 办完之后整块换成结局（RucSwitcher 淡入淡出，面板高度跟着过渡）。

Future<void> openCardSheet(BuildContext context, Widget sheet) =>
    showRucSheet<void>(
      context: context,
      // 不能拖下去关：拖动关面板不经过 PopScope，交费中途被拖走，结局（包括「未收到
      // 结果」）就没人看见了。不在交费时，点面板外或返回照样能关。
      enableDrag: false,
      builder: (_) => sheet,
    );

/// 面板里与标题左缘对齐的文字，比成块的选项、输入框多缩进这一段。
const sheetTextInset = EdgeInsets.symmetric(horizontal: Gap.s);

/// 校园卡办事面板：在 [RucSheetFrame] 之外，多管三件事——交费途中不让关
/// （[busy]），办完后整块换成结局（[outcome]），以及标题下的一行说明与按钮下的
/// 一句脚注。六张面板都要这三样，所以收在这里，不各写一遍。
class CardSheetFrame extends StatelessWidget {
  const CardSheetFrame({
    super.key,
    required this.busy,
    required this.title,
    required this.subtitle,
    required this.outcome,
    required this.children,
    this.action,
    this.trailing,
    this.footnote,
  });

  /// 正在交费。这时不让关面板：结局要留在这里给人看。
  final bool busy;

  final String title;
  final String? subtitle;

  /// 标题行右侧的文字动作，如「更换银行卡」。
  final ({String label, VoidCallback? onTap})? trailing;

  /// 整宽主按钮，连同它上面那行余额或问题（[SheetFooter]）。数据没取到时为 null。
  final Widget? action;

  /// 主按钮下面的一句话，有结局时不显示。
  final String? footnote;

  /// 有结局时整块换成它。
  final Widget? outcome;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final subtitle = this.subtitle;
    final outcome = this.outcome;
    final footnote = this.footnote;
    final action = this.action;
    return PopScope(
      canPop: !busy,
      child: RucSwitcher(
        resize: true,
        child: outcome != null
            ? RucSheetFrame(
                key: const ValueKey('outcome'),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Gap.xl),
                    child: outcome,
                  ),
                ],
              )
            : RucSheetFrame(
                key: const ValueKey('form'),
                title: title,
                trailing: trailing,
                action: action == null && footnote == null
                    ? null
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 数据取到才有按钮，与下面的脚注之间那段空白跟着它。
                          RucMaybe(
                            child: action == null
                                ? null
                                : Padding(
                                    padding: EdgeInsets.only(bottom: footnote == null ? 0 : Gap.m),
                                    child: action,
                                  ),
                          ),
                          if (footnote != null)
                            Text(
                              footnote,
                              textAlign: TextAlign.center,
                              style: t.rowMeta.copyWith(color: c.textTertiary),
                            ),
                        ],
                      ),
                children: [
                  RucMaybe(
                    child: subtitle == null
                        ? null
                        : Container(
                            alignment: Alignment.topLeft,
                            padding: sheetTextInset.copyWith(bottom: Gap.l),
                            child: RucSwitcher(
                              alignment: Alignment.topLeft,
                              child: Text(
                                subtitle,
                                key: ValueKey(subtitle),
                                style: t.body.copyWith(color: c.textSecondary),
                              ),
                            ),
                          ),
                  ),
                  ...children,
                  const SizedBox(height: Gap.m),
                ],
              ),
      ),
    );
  }
}

/// 主角下面一行小字，交代金额怎么来的。话换了，新旧交替。
class SheetMeta extends StatelessWidget {
  const SheetMeta(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: sheetTextInset,
    child: RucSwitcher(
      fast: true,
      alignment: Alignment.topLeft,
      child: Text(
        text,
        key: ValueKey(text),
        style: context.type.rowMeta.copyWith(color: context.colors.textSecondary),
      ),
    ),
  );
}

/// 一组选项上面的名字。
class SheetLabel extends StatelessWidget {
  const SheetLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    // 与 [RucSheetGroup] 上面的组名同一个位置。
    padding: const EdgeInsets.all(Gap.s),
    child: Text(text, style: context.type.label),
  );
}

/// 余额、出了什么问题，和主按钮；整块放进面板的主按钮位置。有问题时余额那一行
/// 换成问题。
class SheetFooter extends StatelessWidget {
  const SheetFooter({
    super.key,
    required this.problem,
    required this.button,
    this.balance,
    this.missing,
  });

  final String? problem;

  /// 还差什么才能按下去。没填完不算出错，接在余额后面用平常的颜色写。
  final String? missing;
  final Widget button;

  /// 校园卡余额，单位分；取到之前、或这一屏不用余额时为 null。
  final int? balance;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final problem = this.problem;
    final balance = this.balance;
    final line =
        problem ??
        (balance == null && missing == null
            ? null
            : [
                if (balance != null) l10n.feeBalance(yuanSign(balance)),
                ?missing,
              ].join(' · '));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucMaybe(
          child: line == null
              ? null
              // 主按钮离面板边 Gap.l，这行字再缩进一点，与标题左缘对齐。
              : Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
                  child: RucSwitcher(
                    fast: true,
                    child: Row(
                      key: ValueKey(line),
                      children: [
                        if (problem != null) ...[
                          Icon(Icons.info_outline_rounded, size: 16, color: c.warning),
                          const SizedBox(width: Gap.xs),
                        ],
                        Expanded(
                          child: Text(
                            line,
                            style: t.rowMeta.copyWith(
                              color: problem == null ? c.textSecondary : c.warning,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
        button,
      ],
    );
  }
}

/// 一组等宽的格子。
class SheetOptionGrid extends StatelessWidget {
  const SheetOptionGrid({
    super.key,
    required this.columns,
    required this.children,
  });

  final int columns;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = Gap.s;
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children)
            SizedBox(width: width, height: 48, child: child),
        ],
      );
    },
  );
}

/// 一个金额格子（电量档位、预设金额）：浅底，选中变成黑底白字，按下有按压态，颜色
/// 变化走即时反馈那一档。不是金额的选择（哪张银行卡、哪一套限额）用成块的
/// [RucSheetOption]。
class SheetOption extends StatelessWidget {
  const SheetOption({
    super.key,
    required this.label,
    required this.selected,
    this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final color = selected ? c.surface : c.textPrimary;
    return Semantics(
      button: true,
      selected: selected,
      child: RucPressScale(
        enabled: onTap != null,
        scale: 0.96,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap == null
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    onTap!();
                  },
            customBorder: rucShape(Radii.control),
            child: AnimatedContainer(
              duration: Motion.press,
              curve: Motion.pressCurve,
              decoration: ShapeDecoration(
                color: selected ? c.textPrimary : c.surfaceMuted,
                shape: rucShape(Radii.control),
              ),
              alignment: Alignment.center,
              child: AnimatedDefaultTextStyle(
                duration: Motion.press,
                curve: Motion.pressCurve,
                style: t.figureS.copyWith(color: color),
                child: Text(label, maxLines: 1),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一个待填的输入框：浅底、圆角，提示写在框里。只收数字（[decimal] 时可带小数点）。
class SheetField extends StatelessWidget {
  const SheetField({
    super.key,
    required this.controller,
    required this.hint,
    required this.enabled,
    required this.onChanged,
    this.obscure = false,
    this.maxLength,
    this.decimal = false,
  });

  final TextEditingController controller;

  /// 收金额：允许一个小数点。
  final bool decimal;
  final String hint;
  final bool enabled;
  final bool obscure;
  final int? maxLength;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return RucTextField(
      controller: controller,
      enabled: enabled,
      obscureText: obscure,
      onChanged: (_) => onChanged(),
      keyboardType: TextInputType.numberWithOptions(decimal: decimal),
      inputFormatters: [
        decimal
            ? FilteringTextInputFormatter.allow(RegExp(r'[\d.]'))
            : FilteringTextInputFormatter.digitsOnly,
        if (maxLength != null) LengthLimitingTextInputFormatter(maxLength),
      ],
      style: t.figureS.copyWith(color: c.textPrimary),
      hintStyle: t.body.copyWith(color: c.textTertiary),
      hint: hint,
      minHeight: 52,
    );
  }
}
