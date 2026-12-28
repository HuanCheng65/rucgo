import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../agent/actions.dart' show CardActionKind;
import '../../agent/authorization.dart' show AuthNote;
import '../../agent/campus/session.dart';
import '../../agent/citations.dart';
import '../../agent/results.dart';
import '../../agent/views.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../python/python.dart';
import '../../state/assistant.dart';
import 'assistant_labels.dart';
import 'citation_views.dart';
import 'step_lines.dart';
import 'trace_groups.dart';

/// 时间线左边一列图标的宽，与右边内容的间隔。
const traceLead = 20.0;
const traceGap = Gap.m;

/// 一条的第一行高：图标在这一行里居中。
const _line = 22.0;

/// 过程的时间线：左边一列图标，之间连着细竖线，右边是每一条的内容。
///
/// 一条是一件事：标题写查了什么、办了什么，下面一行一个结果，点开看是哪几个。同样的
/// 查询并成一条，见 [traceEntries]。思考与加载工具是浅色的一行，思考点开看原文；代码
/// 调的工具照它办的事写，代码收在最后一行「代码」里。没查到的用提醒色写原因，办成的
/// 用绿色的勾。界面上不出现函数名与 JSON。
class StepTimeline extends StatelessWidget {
  const StepTimeline({super.key, required this.trace, this.running = false, this.citations, this.onRetry});

  final List<TraceItem> trace;
  final bool running;

  /// 回答引用到的来源，读过的网页据此标号。
  final Citations? citations;

  /// 重取没查到的一步。为空时不给重试。
  final void Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) {
    final entries = traceEntries(trace);
    return Container(
      // 撑满整行：展开区外面是一层放宽了约束的对齐，不撑满就缩到中间去了。
      width: double.infinity,
      padding: const EdgeInsets.only(top: Gap.xs, bottom: Gap.xs),
      // 跑起来以后一条条接在后面：新的一条展开、淡入。打开时已有的直接在。
      child: RucColumnChanges(
        children: [
          for (final (i, entry) in entries.indexed)
            _Row(key: ValueKey(i), last: i == entries.length - 1, icon: _iconOf(context, entry), child: _body(context, entry)),
        ],
      ),
    );
  }

  Widget _body(BuildContext context, TraceEntry entry) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final quiet = _text(context, c.textTertiary, height: _line);
    switch (entry) {
      case PlainEntry(item: ThoughtItem(:final text, :final elapsed)):
        final shown = hideComponentTags(text).trim();
        if (elapsed == null && running) return ThoughtTail(shown, style: quiet);
        return _Fold(
          label: elapsed == null ? l10n.assistantThoughtLabel : l10n.assistantThoughtFor(traceSeconds(elapsed)),
          child: shown.isEmpty
              ? null
              : Text(shown, style: context.type.rowMeta.copyWith(height: 19 / 13, color: c.textTertiary)),
        );
      case PlainEntry(item: NoteItem(:final text)):
        return _Folded(text: hideComponentTags(text).trim(), style: _text(context, c.textSecondary, height: _line));
      case PlainEntry(item: ActionItem(:final kind)):
        return Text(actionDone(l10n, kind), style: _title(context));
      case PlainEntry(item: StepView()):
        return const SizedBox.shrink();
      case LoadEntry():
        final label = loadedTitle(l10n, entry);
        return running && entry.steps.any((s) => s.run == null)
            ? RucShimmerText(label, style: quiet, base: c.textTertiary, highlight: c.textPrimary)
            : Text(label, style: quiet);
      case WorkEntry():
        return _Work(entry: entry, running: running, citations: citations, onRetry: running ? null : onRetry);
    }
  }

  static (IconData, Color) _iconOf(BuildContext context, TraceEntry entry) {
    final c = context.colors;
    return switch (entry) {
      PlainEntry(item: ThoughtItem()) => (Icons.lightbulb_outline_rounded, c.textTertiary),
      PlainEntry(item: NoteItem()) => (Icons.chat_bubble_outline_rounded, c.textTertiary),
      PlainEntry(item: ActionItem(kind: CardActionKind.declined)) => (Icons.block_rounded, c.textSecondary),
      PlainEntry() => (Icons.check_circle_outline_rounded, c.positive),
      LoadEntry() => (Icons.build_outlined, c.textTertiary),
      WorkEntry(:final steps) when steps.any((s) => s.run?.done ?? false) => (Icons.check_circle_outline_rounded, c.positive),
      // 全没查到的才换成提醒：查到一部分的，没查到的那一行自己写着。
      WorkEntry(:final groups) when groups.isNotEmpty && groups.every((g) => g.steps.every((s) => s.failed)) =>
        (Icons.error_outline_rounded, c.warning),
      WorkEntry(groups: [final group]) => (_icon(group.steps.first), c.textSecondary),
      WorkEntry() => (Icons.code_rounded, c.textSecondary),
    };
  }
}

/// 过程里写几秒。不足一秒也写 1 秒：写 0 秒像是什么都没做。
int traceSeconds(Duration d) => d.inMilliseconds < 1000 ? 1 : (d.inMilliseconds / 1000).round();

TextStyle _title(BuildContext context) =>
    context.type.rowTitle.copyWith(fontWeight: FontWeight.w600, height: _line / 15);

TextStyle _text(BuildContext context, Color color, {double height = 20}) =>
    context.type.label.copyWith(fontWeight: FontWeight.w400, height: height / 14, color: color);

/// 一条的骨架：图标、往下一条去的竖线、内容。竖线不碰图标，最后一条没有；后面接上一条时
/// 竖线淡入、间距同时让开。
///
/// 办着的办成了、没查到，图标原地换；内容变高变矮时下面的几条滑着让位。
class _Row extends StatelessWidget {
  const _Row({super.key, required this.icon, required this.last, required this.child});

  final (IconData, Color) icon;
  final bool last;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
        children: [
          PositionedDirectional(
            start: (traceLead - 1.5) / 2,
            top: _line + 3,
            bottom: 3,
            width: 1.5,
            child: AnimatedOpacity(
              opacity: last ? 0 : 1,
              duration: Motion.enter,
              curve: Motion.enterCurve,
              child: DecoratedBox(
                decoration: BoxDecoration(color: context.colors.border, borderRadius: BorderRadius.circular(1)),
              ),
            ),
          ),
          AnimatedPadding(
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            padding: EdgeInsets.only(bottom: last ? 0 : 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: traceLead,
                  height: _line,
                  child: RucSwitcher(
                    fast: true,
                    scale: true,
                    alignment: Alignment.center,
                    child: Center(key: ValueKey(icon.$1), child: Icon(icon.$1, size: 18, color: icon.$2)),
                  ),
                ),
                const SizedBox(width: traceGap),
                Expanded(child: RucSwitcher(resize: true, alignment: Alignment.topLeft, child: child)),
              ],
            ),
          ),
        ],
      );
}

/// 办的一件事：标题、说明、一行一个的结果，代码收在最后。
class _Work extends StatelessWidget {
  const _Work({required this.entry, required this.running, required this.citations, required this.onRetry});

  final WorkEntry entry;
  final bool running;
  final Citations? citations;
  final void Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final groups = entry.groups;
    final code = entry.code;
    final live = running && entry.steps.any((s) => s.run == null);
    final title = groups.length == 1 ? groupTitle(l10n, groups.single) : stepDone(l10n, code!.topic);
    final failed = [for (final s in entry.steps) if (s.failed && s.retryable) s];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucSwitcher(
          alignment: Alignment.topLeft,
          child: live
              ? RucShimmerText(title, style: _title(context), base: c.textTertiary, highlight: c.textPrimary)
              : Text(title, style: _title(context)),
        ),
        if (groups.length == 1)
          _Results(group: groups.single, running: running, citations: citations)
        else
          for (final g in groups)
            Padding(
              padding: const EdgeInsets.only(top: Gap.s),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(groupTitle(l10n, g), style: _text(context, c.textPrimary)),
                  _Results(group: g, running: running, citations: citations),
                ],
              ),
            ),
        if (code?.run case final run? when groups.isEmpty && run.failure != null)
          Text(l10n.assistantStepFailed, style: _text(context, c.textSecondary)),
        RucMaybe(
          child: switch (onRetry) {
            final retry? when failed.isNotEmpty => Align(
                alignment: AlignmentDirectional.centerStart,
                // 按钮淡出的途中再点不算：已经在重取了。
                child: IgnorePointer(
                  ignoring: failed.any((s) => s.retrying),
                  child: RucSwitcher(
                    fast: true,
                    resize: true,
                    alignment: Alignment.centerLeft,
                    child: failed.any((s) => s.retrying)
                        ? const Padding(padding: EdgeInsets.symmetric(vertical: Gap.m), child: RucDelayedSpinner(size: 14))
                        : RucTextButton(
                            label: l10n.actionRetry,
                            onPressed: () {
                              for (final s in failed) {
                                retry(s.id);
                              }
                            },
                          ),
                  ),
                ),
              ),
            _ => null,
          },
        ),
        if (entry.source case final source?)
          Padding(
            padding: const EdgeInsets.only(top: Gap.s),
            child: _Fold(label: l10n.assistantStepSource, child: _Source(source)),
          ),
      ],
    );
  }
}

/// 一组查询的结果。
class _Results extends StatelessWidget {
  const _Results({required this.group, required this.running, required this.citations});

  final StepGroup group;
  final bool running;
  final Citations? citations;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final steps = group.steps;
    final rows = _rows(context, l10n);
    final notes = {
      for (final s in steps)
        if (s.run?.auth case final AuthNote note) authNote(l10n, note),
      // 有结果行时没查到的写在它那一行；一行都没有时在这里写原因。
      if (rows.isEmpty)
        for (final s in steps)
          if (s.failed) stepFailure(l10n, s),
    };
    final summary = _summary(l10n, rows.isNotEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Python 第一次用到时要下载，等得久，写出到哪了。
        if (running && group.topic is FileTopic && steps.any((s) => s.run == null))
          ValueListenableBuilder(
            valueListenable: Python.shared.downloading,
            builder: (_, at, _) => at == null
                ? const SizedBox.shrink()
                : Text(l10n.assistantPythonDownloading((at * 100).floor()), style: _text(context, c.textSecondary)),
          ),
        if (summary != null) Text(summary, style: _text(context, c.textSecondary)),
        for (final note in notes) Text(note, style: _text(context, c.warning)),
        if (rows.isNotEmpty) ...[const SizedBox(height: 2), ...rows],
      ],
    );
  }

  String? _summary(L10n l10n, bool listed) {
    final last = steps.lastWhere((s) => s.run != null && !s.failed, orElse: () => steps.last);
    if (last.run == null || last.failed) return null;
    if (listed) return locationNote(l10n, last.run?.output?.location);
    for (final card in last.run?.output?.cards ?? const <AssistantCard>[]) {
      if (card case SpaceBookedCard(booking: final booking)) {
        final slot = booking.slot;
        final day = DateFormat.MMMEd(l10n.localeName).format(slot.date);
        return [
          '$day ${_clock(slot.from)}–${_clock(slot.to)}',
          if (slot.people case final n?) l10n.assistantStepPeople(n),
        ].join('，');
      }
    }
    return stepSummary(l10n, last);
  }

  List<StepView> get steps => group.steps;

  static String _clock(Duration d) => DateFormat.Hm().format(DateTime(2000).add(d));

  List<Widget> _rows(BuildContext context, L10n l10n) {
    if (group.topic is CampusReadTopic) return _pages(context, l10n);
    if (steps.every((s) => s.run?.output?.found.isEmpty ?? true)) return const [];
    return [
      for (final s in steps)
        if (s.run case final run?)
          if (run.output case final output?)
            for (final f in output.found) _FindingRow(key: ValueKey('${s.id} ${f.label}'), finding: f)
          else
            _ResultRow(
              label: switch (s.topic) {
                ClassroomsTopic(period: final int n) => roomPeriodName(l10n, n),
                final topic => stepDone(l10n, topic),
              },
              value: l10n.assistantStepNotFound,
              missing: true,
            ),
    ];
  }

  /// 读过的网页一行一个，同一页只列一次，点了打开。
  List<Widget> _pages(BuildContext context, L10n l10n) {
    final seen = <String>{};
    return [
      for (final s in steps)
        if (s.run case final run? when seen.add(readId(s) ?? s.id))
          () {
            final id = readId(s);
            final item = run.output?.items[id];
            final title = switch (s.topic) {
              CampusReadTopic(title: final String t) => t,
              _ => item is PageItem ? item.page.title : l10n.assistantStepCampusRead,
            };
            return _ResultRow(
              key: ValueKey(s.id),
              label: title,
              mark: id == null ? null : citations?.number(id),
              value: run.output == null ? l10n.assistantStepNotRead : null,
              missing: run.output == null,
              onTap: item != null && canOpenSource(item) ? () => openSource(context, item) : null,
            );
          }(),
    ];
  }
}

/// 一行结果：左边是查的哪一项，右边是几个。[onTap] 不为空时行尾有 ›，展开时朝下。
class _ResultRow extends StatelessWidget {
  const _ResultRow({
    super.key,
    required this.label,
    this.note,
    this.mark,
    this.value,
    this.missing = false,
    this.open,
    this.onTap,
  });

  final String label;
  final String? note;

  /// 来源号。
  final int? mark;
  final String? value;
  final bool missing;

  /// 展开着；点了去别处的为空。
  final bool? open;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const tabular = [FontFeature.tabularFigures()];
    return Semantics(
      button: onTap != null,
      expanded: open,
      child: InkWell(
        onTap: onTap,
        customBorder: rucShape(Radii.inner),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 30),
          child: Row(
            children: [
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: label),
                    if (note != null) ...[const WidgetSpan(child: SizedBox(width: Gap.l)), TextSpan(text: note)],
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _text(context, c.textSecondary).copyWith(fontFeatures: tabular),
                ),
              ),
              if (mark case final n?) ...[const SizedBox(width: Gap.s), CiteMark(number: n)],
              if (value case final v?) ...[
                const SizedBox(width: Gap.s),
                Text(v, style: _text(context, missing ? c.warning : c.textPrimary).copyWith(fontFeatures: tabular)),
              ],
              const SizedBox(width: Gap.s),
              SizedBox(
                width: 16,
                child: onTap == null ? null : _Chevron(open: open ?? false, size: 16),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 点开列出名字的一行。
class _FindingRow extends StatefulWidget {
  const _FindingRow({super.key, required this.finding});

  final Finding finding;

  @override
  State<_FindingRow> createState() => _FindingRowState();
}

class _FindingRowState extends State<_FindingRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final finding = widget.finding;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ResultRow(
          label: finding.label,
          note: finding.note,
          value: findingValue(L10n.of(context), finding),
          open: finding.details.isEmpty ? null : _open,
          onTap: finding.details.isEmpty ? null : () => setState(() => _open = !_open),
        ),
        RucExpand(
          open: _open,
          builder: (context) => Padding(
            padding: const EdgeInsets.only(top: Gap.xs, bottom: 10),
            child: _Names(finding.details),
          ),
        ),
      ],
    );
  }
}

/// 几个名字排成小格：门牌号一行四个，长的一行两个、一个。
class _Names extends StatelessWidget {
  const _Names(this.names);

  final List<String> names;

  static const _gap = 6.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final longest = names.fold(0, (n, s) => s.length > n ? s.length : n);
    final columns = longest <= 5 ? 4 : (longest <= 9 ? 2 : 1);
    return LayoutBuilder(
      builder: (context, box) {
        final width = ((box.maxWidth - _gap * (columns - 1)) / columns).floorToDouble();
        return Wrap(
          spacing: _gap,
          runSpacing: _gap,
          children: [
            for (final name in names)
              Container(
                width: width,
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: Gap.xs),
                decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(10)),
                child: Text(
                  name,
                  textAlign: TextAlign.center,
                  style: _text(context, c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 浅色的一行，点开看下面的内容：思考的原文、代码。没有内容的只是一行字。
class _Fold extends StatefulWidget {
  const _Fold({required this.label, required this.child});

  final String label;
  final Widget? child;

  @override
  State<_Fold> createState() => _FoldState();
}

class _FoldState extends State<_Fold> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final label = Text(widget.label, style: _text(context, context.colors.textTertiary, height: _line));
    final child = widget.child;
    if (child == null) return label;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _open = !_open),
            child: Row(children: [label, const SizedBox(width: Gap.xs), _Chevron(open: _open, size: 14)]),
          ),
        ),
        RucExpand(
          open: _open,
          builder: (context) => Align(
            alignment: AlignmentDirectional.topStart,
            child: Padding(padding: const EdgeInsets.only(top: 2), child: child),
          ),
        ),
      ],
    );
  }
}

class _Chevron extends StatelessWidget {
  const _Chevron({required this.open, required this.size});

  final bool open;
  final double size;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
        turns: open ? 0.25 : 0,
        duration: Motion.of(context, Motion.enter),
        curve: Motion.enterCurve,
        child: Icon(Icons.chevron_right_rounded, size: size, color: context.colors.textTertiary),
      );
}

/// 代码原文，长行左右滑。
class _Source extends StatelessWidget {
  const _Source(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: Gap.xs),
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.inner)),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: 10),
        child: Text(
          text,
          softWrap: false,
          style: TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.5, color: c.textSecondary),
        ),
      ),
    );
  }
}

/// 默认最多三行的一段字，点一下看全文：调工具前说的那句话用它。
class _Folded extends StatefulWidget {
  const _Folded({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_Folded> createState() => _FoldedState();
}

class _FoldedState extends State<_Folded> {
  bool _full = false;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        expanded: _full,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _full = !_full),
          child: RucResize(
            child: Text(
              widget.text,
              style: widget.style,
              maxLines: _full ? null : 3,
              overflow: _full ? TextOverflow.visible : TextOverflow.ellipsis,
            ),
          ),
        ),
      );
}

/// 正在想的那段的最后两行：文字贴着下沿排，新想到的从下面冒出来，旧的从上沿裁掉。
class ThoughtTail extends StatelessWidget {
  const ThoughtTail(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  /// 只排最后这么多字：再往前的反正裁掉了，不必每来一个字都重排整段。
  static const _tail = 240;

  @override
  Widget build(BuildContext context) {
    // 换行压成空格：预览是连着读的两行，空行会把它们隔开。
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final shown = flat.length > _tail ? flat.substring(flat.length - _tail) : flat;
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: shown, style: style),
          textDirection: Directionality.of(context),
          textScaler: scaler,
        )..layout(maxWidth: constraints.maxWidth);
        final lines = painter.computeLineMetrics();
        painter.dispose();
        final height = lines.take(2).fold(0.0, (sum, l) => sum + l.height);
        return SizedBox(
          width: double.infinity,
          height: height,
          child: ClipRect(
            child: OverflowBox(
              alignment: AlignmentDirectional.bottomStart,
              maxHeight: double.infinity,
              child: Text(shown, style: style),
            ),
          ),
        );
      },
    );
  }
}

IconData _icon(StepView step) => switch (step.topic) {
      CampusSearchTopic() || WebSearchTopic() => Icons.search_rounded,
      CampusImageTopic() => Icons.image_outlined,
      CampusReadTopic(download: true) => Icons.description_outlined,
      CampusReadTopic() => switch (step.run?.output?.items[readId(step)]) {
          PageItem(page: CampusPage(attachment: true)) => Icons.description_outlined,
          _ => Icons.article_outlined,
        },
      DayTopic() => Icons.calendar_today_outlined,
      TodosTopic() || AgendaChangeTopic() => Icons.check_circle_outline_rounded,
      GradesTopic() => Icons.school_outlined,
      ExamsTopic() => Icons.edit_calendar_outlined,
      CardTopic() => Icons.credit_card_rounded,
      CreditProgressTopic() => Icons.donut_large_rounded,
      CourseWorkTopic() => Icons.assignment_outlined,
      CourseSearchTopic() => Icons.manage_search_rounded,
      FinanceTopic() => Icons.payments_outlined,
      CrowdTopic() => Icons.groups_outlined,
      PlaceSearchTopic() => Icons.place_outlined,
      RouteTopic() => Icons.directions_outlined,
      WeatherTopic() => Icons.wb_cloudy_outlined,
      PlaceSaveTopic() => Icons.bookmark_add_outlined,
      BuildAppTopic() => Icons.grid_view_rounded,
      SpawnTopic() => Icons.play_circle_outline_rounded,
      StopTopic() => Icons.stop_circle_outlined,
      PassOnTopic() || TellMainTopic() => Icons.reply_rounded,
      FileTopic(action: FileAction.bash) => Icons.terminal_rounded,
      FileTopic() => Icons.description_outlined,
      ExternalTopic() => Icons.extension_outlined,
      AppTopic() => Icons.widgets_outlined,
      CodeTopic() => Icons.code_rounded,
      FindToolsTopic() => Icons.travel_explore_rounded,
      ActivitySearchTopic() || ActivityDetailTopic() || ActivityJoinTopic() => Icons.local_activity_outlined,
      VisitorBookTopic() => Icons.badge_outlined,
      CardLossTopic() => Icons.credit_card_off_outlined,
      EvaluationFillTopic() || EvaluationSubmitTopic() => Icons.rate_review_outlined,
      TaskCreateTopic() || TaskUpdateTopic() || TaskNextTopic() || TaskCancelTopic() || TaskNoteTopic() || TaskDoneTopic() => Icons.schedule_rounded,
      SpacesTopic() || ClassroomsTopic() => Icons.meeting_room_outlined,
      HallSearchTopic() || HallStatusTopic() || HallFillTopic() || HallSubmitTopic() => Icons.assignment_outlined,
      SpaceBookTopic() => Icons.event_available_outlined,
      BookingCancelTopic() => Icons.event_busy_outlined,
      AskTopic() => Icons.help_outline_rounded,
      MemorySaveTopic() || MemorySearchTopic() || MemoryDeleteTopic() => Icons.bookmark_border_rounded,
      ConversationSearchTopic() => Icons.history_rounded,
      MailSearchTopic() => Icons.search_rounded,
      MailReadTopic() => Icons.mail_outline_rounded,
      MailDraftTopic() => Icons.edit_note_rounded,
      StepsTopic() => Icons.checklist_rounded,
      ArchivedTopic() || SpeechTopic() || UnknownTopic() => Icons.more_horiz_rounded,
    };
