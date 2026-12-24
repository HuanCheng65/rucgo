import 'package:flutter/material.dart';

import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../update/release_notes.dart';

/// 块的圆角与内边距：与面板里的选项块同一种（离面板边缘 [Gap.m]，圆角同心）。
final _blockRadius = Radii.concentric(Radii.sheet, Gap.m);
const _blockPadding = EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m);

/// 更新说明，放在面板里。有分组就一组一块：组名在块上面，块里每条先写短标题，下面
/// 一行灰字说明；没有分组时退回逐行的 [notes]，一行一个圆点。
class ReleaseNotesView extends StatelessWidget {
  const ReleaseNotesView({super.key, this.sections = const [], this.notes = const []});

  final List<ReleaseNoteSection> sections;
  final List<String> notes;

  @override
  Widget build(BuildContext context) {
    if (sections.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final section in sections)
            RucSheetGroup(
              label: section.title,
              children: [
                Padding(
                  padding: _blockPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, item) in section.items.indexed)
                        Padding(
                          padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.m),
                          child: ReleaseNoteItemView(item),
                        ),
                    ],
                  ),
                ),
              ],
            ),
        ],
      );
    }
    if (notes.isEmpty) return const SizedBox.shrink();
    final t = context.type;
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.m),
      child: DecoratedBox(
        decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(_blockRadius)),
        child: Padding(
          padding: _blockPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, note) in notes.indexed)
                Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.xs),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('·  ', style: t.body.copyWith(color: c.textPrimary)),
                      Expanded(
                        child: Text(note, style: t.body.copyWith(color: c.textPrimary)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一条说明：短标题，下面一行灰字。没有短标题的只有一句。
class ReleaseNoteItemView extends StatelessWidget {
  const ReleaseNoteItemView(this.item, {super.key});

  final ReleaseNoteItem item;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final title = item.title;
    if (title == null) {
      return Text(item.body, style: t.body.copyWith(color: c.textPrimary));
    }
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
          if (item.body.isNotEmpty) ...[
            const SizedBox(height: 1),
            Text(item.body, style: t.body.copyWith(fontSize: 14, height: 1.5)),
          ],
        ],
      ),
    );
  }
}
