import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/hall/guide.dart';
import '../../systems/hall/hall.dart';
import '../failure.dart';
import '../web_page.dart';

/// 一个事项：主管部门、办事指南、办理入口。
///
/// 办理目前打开网页的发起页；表单原生化之后换成原生表单，这一页的结构不变。
class HallMatterPage extends StatelessWidget {
  const HallMatterPage({super.key, required this.matter});

  final HallMatter matter;

  static final _base = Uri.parse('https://service.ruc.edu.cn/');

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final matter = this.matter;
    final entry = matter.entry;
    final pcOnly = matter is HallFormMatter && matter.pcOnly;
    final campusOnly = matter is HallLinkMatter && matter.campusOnly;

    // 解析失败只影响指南这一块：入口照样能用，指南处说清楚出了什么错。
    Widget guide;
    if (matter.guide.trim().isEmpty) {
      guide = RucMessage(text: l10n.hallNoGuide);
    } else {
      try {
        guide = _Guide(blocks: parseGuide(matter.guide, base: _base));
      } on FormatException catch (error) {
        guide = RucFailure(error: error, onRetry: null);
      }
    }

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: Gap.xl),
                children: [
                  HallTitle(text: matter.name),
                  if (matter.departments.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.l),
                      child: Text(matter.departments.join('、'), style: t.rowMeta),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset, Gap.s),
                    child: Text(l10n.hallGuide, style: t.label),
                  ),
                  guide,
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
              child: switch ((entry, pcOnly)) {
                (_, true) => Text(l10n.hallPcOnly,
                    style: t.rowMeta.copyWith(color: c.textSecondary), textAlign: TextAlign.center),
                (null, _) => Text(l10n.hallNoEntry,
                    style: t.rowMeta.copyWith(color: c.textSecondary), textAlign: TextAlign.center),
                (final Uri url, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (campusOnly)
                        Padding(
                          padding: const EdgeInsets.only(bottom: Gap.s),
                          child: Text(l10n.hallCampusOnly,
                              style: t.rowMeta.copyWith(color: c.textSecondary), textAlign: TextAlign.center),
                        ),
                      RucButton(
                        label: l10n.hallApply,
                        icon: Icons.north_east_rounded,
                        primary: true,
                        onPressed: () => openInApp(context, url, matter.name),
                      ),
                    ],
                  ),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 事项与申请页的页头：返回按钮，下面是名字。
///
/// 不用 [RucPageHeader] 的页面大标题：事项与申请的名字动辄二三十个字（「“一站式”
/// 学生社区空间预约申请表-大型研讨室（中关村校区）（审批制）」），用页面标题的
/// 字号要占三四行。
class HallTitle extends StatelessWidget {
  const HallTitle({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, 0, 0),
            child: BackButton(color: context.colors.textPrimary),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xs, pageInset, Gap.l),
            child: Text(text, style: context.type.heading),
          ),
        ],
      );
}

/// 指南正文：一块白底里逐段排，加粗照留，链接可点（在应用内打开）。
class _Guide extends StatefulWidget {
  const _Guide({required this.blocks});

  final List<GuideBlock> blocks;

  @override
  State<_Guide> createState() => _GuideState();
}

class _GuideState extends State<_Guide> {
  /// 链接的点按识别器要跟着页面释放。
  final _taps = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final tap in _taps) {
      tap.dispose();
    }
    super.dispose();
  }

  TextSpan _span(GuideRun run, TextStyle base, Color link) {
    final url = run.link;
    final style = base.copyWith(
      fontWeight: run.bold ? FontWeight.w700 : null,
      color: url == null ? null : link,
      decoration: url == null ? null : TextDecoration.underline,
    );
    if (url == null) return TextSpan(text: run.text, style: style);
    final tap = TapGestureRecognizer()..onTap = () => openInApp(context, url, run.text);
    _taps.add(tap);
    return TextSpan(text: run.text, style: style, recognizer: tap);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    for (final tap in _taps) {
      tap.dispose();
    }
    _taps.clear();
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, block) in widget.blocks.indexed)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : Gap.m),
              child: switch (block) {
                GuideParagraph(:final runs) => Text.rich(
                    TextSpan(children: [for (final run in runs) _span(run, t.body, c.brand)]),
                    style: t.body,
                  ),
                // 图取不到（离线、图床失效）时留一个缺图的记号，让人知道这里本该有图。
                // 按图本身的大小排，不拉到满宽：指南里有附件图标这种小图。
                GuideImage(:final url) => Align(
                    alignment: Alignment.centerLeft,
                    child: Image.network(url.toString(),
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: c.textTertiary)),
                  ),
              },
            ),
        ],
      ),
    );
  }
}
