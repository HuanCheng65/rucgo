import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/hall.dart';
import '../../systems/hall/form.dart';
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../failure.dart';
import '../web_page.dart';
import 'guide_view.dart';
import 'hall_matter_page.dart';

/// 一条申请提交了的内容：每张表从上到下一栏一行，标题在上、填写值在下。
///
/// 有表认不全（用了还不支持的控件或规则）时，那张表不画，说明之后给网页查看的
/// 入口；认得全的照常画。
class HallFormPage extends ConsumerWidget {
  const HallFormPage({super.key, required this.application});

  final HallApplication application;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final provider = hallApplicationFormsProvider(application);
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            HallTitle(text: application.name),
            RucAsync(
              value: ref.watch(provider),
              onRetry: () => ref.invalidate(provider),
              data: (forms) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final filled in forms)
                    switch (filled.form) {
                      HallForm form => _FilledForm(form: form, values: filled.values),
                      HallFormUnsupported() => RucMessage(
                          text: l10n.hallFormUnsupported,
                          actionLabel: l10n.hallOpenInWeb,
                          onAction: () => openInApp(context, application.viewPage, application.name),
                        ),
                    },
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilledForm extends StatelessWidget {
  const _FilledForm({required this.form, required this.values});

  final HallForm form;
  final Map<String, dynamic> values;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;

    // 值的形状不对时只这一栏报错，别的栏照常显示。
    Widget value(HallFormField field, Object? raw) {
      String? text;
      try {
        text = formValueText(field, raw, images: L10n.of(context).hallImagesCount);
      } on FormatException catch (error) {
        return RucFailure(error: error);
      }
      return Text(text ?? l10n.hallNotFilled,
          style: t.body.copyWith(color: text == null ? c.textTertiary : c.textPrimary));
    }

    Widget row(HallFormField field, Object? raw) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (field.label case final String label) ...[
                Text(label, style: t.rowMeta),
                const SizedBox(height: 3),
              ],
              value(field, raw),
            ],
          ),
        );

    // 连着的栏合成一块白底；说明文字与重复表各自断开。
    final children = <Widget>[];
    var run = <Widget>[];
    void flush() {
      for (final (i, w) in run.indexed) {
        children.add(RucGroupedItem(first: i == 0, last: i == run.length - 1, child: w));
      }
      if (run.isNotEmpty) children.add(const SizedBox(height: Gap.m));
      run = [];
    }

    for (final block in form.blocks) {
      switch (block) {
        case HallFormField():
          run.add(row(block, values[block.key]));
        case FormNote(blocks: final note):
          flush();
          children.add(Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.m),
            child: GuideView(blocks: note, card: false, style: t.rowMeta),
          ));
        case FormRepeat(:final label, :final columns, :final key):
          flush();
          final rows = values[key];
          if (label != null) {
            children.add(Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
              child: Text(label, style: t.label),
            ));
          }
          if (rows is! List || rows.isEmpty) {
            run.add(Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
              child: Text(l10n.hallNotFilled, style: t.body.copyWith(color: c.textTertiary)),
            ));
          } else {
            for (final (i, r) in rows.indexed) {
              if (r is! Map) {
                run.add(RucFailure(error: FormatException('重复表 $key 的第 ${i + 1} 行是 ${r.runtimeType}')));
                continue;
              }
              run.add(Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
                child: Text(l10n.hallRepeatRow(i + 1), style: t.label),
              ));
              for (final col in columns) {
                run.add(row(col, r[col.key]));
              }
            }
          }
          flush();
      }
    }
    flush();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
          child: Text(form.name, style: t.label),
        ),
        ...children,
      ],
    );
  }
}
