import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agent/campus/images.dart';
import '../../agent/llm_client.dart';
import '../../agent/model_usage.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../intake/intake.dart';
import '../../intake/recognize.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import '../../state/assistant_config.dart';
import '../../state/portal.dart';
import '../agenda/todo_row.dart' show TodoTick;
import '../assistant/remi.dart';
import '../failure.dart';
import 'intake_kind.dart';
import 'kinds.dart';

/// 原文：一段文字，或几张图（原始的图片文件）。
class IntakeSource {
  const IntakeSource.text(String this.text, {this.origin = const IntakeOrigin(kind: 'text')}) : images = const [];
  const IntakeSource.images(this.images, {this.origin = const IntakeOrigin(kind: 'image')}) : text = null;

  final String? text;
  final List<Uint8List> images;
  final IntakeOrigin origin;
}

/// 这次添加了什么。
class IntakeResult {
  final List<({IntakeKind kind, IntakeUndo undo})> _saved = [];
  Future<void> _saving = Future.value();

  int get count => _saved.length;

  /// 点「查看」去哪。[count] 为 0 时没有。
  IntakeKind get kind => _saved.first.kind;

  /// 全部撤销，后添加的先撤。哪一项撤不了，其余的照撤，最后抛出那个错误。
  Future<void> undo() async {
    Object? failed;
    for (final s in _saved.reversed) {
      try {
        await s.undo();
      } on Object catch (error) {
        failed ??= error;
      }
    }
    if (failed != null) throw failed;
  }
}

/// 让 Remi 从 [source] 里认出有哪几件事，逐项勾选、改好再添加。
///
/// 用户按「添加」之前什么都不存；关上面板，还没回来的请求也停掉。
class IntakeSheet extends ConsumerStatefulWidget {
  const IntakeSheet._({required this.source, required this.course, required this.onSettings, required this.result});

  final IntakeSource source;

  /// 从一门课的页面打开时是那门课：读不出是哪门课的都归到它。
  final AgendaLink? course;

  /// 模型没设置、看不了图时去设置。
  final VoidCallback onSettings;
  final IntakeResult result;

  static Future<IntakeResult> open(
    BuildContext context,
    IntakeSource source, {
    AgendaLink? course,
    required VoidCallback onSettings,
  }) async {
    final result = IntakeResult();
    await showRucSheet<void>(
      context: context,
      builder: (_) => IntakeSheet._(source: source, course: course, onSettings: onSettings, result: result),
    );
    // 存到一半关上的，等手上那一件存完再说添加了几项。
    await result._saving;
    return result;
  }

  @override
  ConsumerState<IntakeSheet> createState() => _IntakeSheetState();
}

/// 清单里的一项。
class _Entry extends ChangeNotifier {
  _Entry({required this.item, required this.kind, required this.values, required IntakeDraft draft})
      : _drafts = {kind.spec.id: draft} {
    on = draft.ready;
  }

  IntakeItem item;
  IntakeKind kind;

  /// 模型给过的字段，换类别时在它上面补。
  IntakeValues values;

  /// 每一类改成什么样了，换回来还在。
  final Map<String, IntakeDraft> _drafts;
  late bool on;

  /// 正在按新的类别重读。
  bool reading = false;
  Object? readError;

  bool saved = false;
  Object? saveError;

  IntakeDraft get draft => _drafts[kind.spec.id]!;
  bool get chosen => on && !saved && draft.ready;

  void setDraft(IntakeDraft next) {
    // 补上了缺的那一项，就是要添加它。
    if (!draft.ready && next.ready) on = true;
    _drafts[kind.spec.id] = next;
    notifyListeners();
  }

  void change(VoidCallback edit) {
    edit();
    notifyListeners();
  }

  /// 换了类别回 true 表示这一类还没读过。
  bool turn(IntakeKind to, IntakeContext context) {
    kind = to;
    readError = null;
    final fresh = !_drafts.containsKey(to.spec.id);
    if (fresh) _drafts[to.spec.id] = to.read(item, values, context);
    notifyListeners();
    return fresh;
  }
}

/// 为什么整理不了，下一步是去设置，不是重试。
enum _Blocked { model, vision }

class _IntakeSheetState extends ConsumerState<IntakeSheet> {
  final _closed = Completer<void>();
  List<_Entry>? _entries;
  Object? _error;
  _Blocked? _blocked;
  bool _saving = false;

  ChatModel? _model;
  List<String> _courses = const [];
  List<AgendaEvent> _ahead = const [];

  IntakeContext get _context => IntakeContext(now: DateTime.now(), ahead: _ahead);

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  @override
  void dispose() {
    _closed.complete();
    for (final e in _entries ?? const <_Entry>[]) {
      e.dispose();
    }
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  Future<void> _read() async {
    if (_error != null) setState(() => _error = null);
    try {
      final config = await ref.read(assistantConfigProvider.future);
      final blocked = !config.llm.complete
          ? _Blocked.model
          : widget.source.images.isNotEmpty &&
                  ref.read(imageInputStoreProvider).of(config.llm) == ImageInput.unsupported
              ? _Blocked.vision
              : null;
      if (blocked != null) {
        if (mounted) setState(() => _blocked = blocked);
        return;
      }
      _model = ref.read(singleModelProvider)(config.llm.forUse(ModelUseKind.add));
      final entries = await _ask(_model!);
      if (!mounted) return;
      for (final e in entries) {
        e.addListener(_redraw);
      }
      setState(() => _entries = entries);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<List<_Entry>> _ask(ChatModel model) async {
    // 读不出课表时照样整理，只是对不上是哪门课。
    _courses = await ref.read(scheduleCoursesProvider.future).then(
        (all) => {for (final c in all.values) c.course}.toList(),
        onError: (Object _) => const <String>[]);
    final pieces = <Uint8List>[];
    for (final image in widget.source.images) {
      final shrunk = await shrinkImage(image);
      if (shrunk == null) throw const _UnreadableImage();
      pieces.addAll(shrunk.pieces);
    }
    final found = await recognize(
      model,
      kinds: [for (final k in intakeKinds) k.spec],
      text: widget.source.text,
      images: pieces,
      courses: _courses,
      now: DateTime.now(),
      cancelled: _closed.future,
    );
    if (found.any((f) => f.course != null) || (found.isNotEmpty && widget.course != null)) await _loadAhead();
    return [
      for (final f in found)
        () {
          final kind = intakeKinds.firstWhere((k) => k.spec.id == f.kind);
          final item = IntakeItem(
            title: f.title,
            course: (f.course == null ? null : findCourse(f.course!, _ahead)) ?? widget.course,
            quote: f.quote,
          );
          return _Entry(item: item, kind: kind, values: f.values, draft: kind.read(item, f.values, _context));
        }(),
    ];
  }

  Future<void> _loadAhead() async {
    if (_ahead.isNotEmpty || !mounted) return;
    _ahead = await ref.read(agendaAheadProvider.future).onError((_, _) => const []);
  }

  /// 换一类。原文还在时按新的一类再读一次，补上原来没问的字段。
  Future<void> _turn(_Entry entry, IntakeKind to) async {
    if (entry.turn(to, _context)) await _reread(entry);
  }

  Future<void> _reread(_Entry entry) async {
    final model = _model, quote = entry.item.quote, kind = entry.kind;
    if (model == null || quote == null) return;
    entry.change(() {
      entry.reading = true;
      entry.readError = null;
    });
    try {
      final found = await recognize(
        model,
        kinds: [kind.spec],
        text: quote,
        known: IntakeFound(
          kind: kind.spec.id,
          title: entry.item.title,
          course: entry.item.course?.title,
          values: entry.values,
        ),
        courses: _courses,
        now: DateTime.now(),
        cancelled: _closed.future,
      );
      if (!mounted) return;
      entry.reading = false;
      if (found.firstOrNull case final f?) {
        entry.values = IntakeValues({
          ...entry.values.json,
          for (final MapEntry(:key, :value) in f.values.json.entries) key: ?value,
        });
        entry._drafts[kind.spec.id] = kind.read(entry.item, entry.values, _context);
      }
      entry.change(() => entry.on = entry.draft.ready);
    } on Object catch (error) {
      if (!mounted) return;
      entry.change(() {
        entry.reading = false;
        entry.readError = error;
      });
    }
  }

  Future<void> _setCourse(_Entry entry, AgendaLink? course) async {
    entry.change(() {
      entry.item = IntakeItem(title: entry.item.title, course: course, quote: entry.item.quote);
      for (final MapEntry(:key, :value) in entry._drafts.entries.toList()) {
        entry._drafts[key] = value.onCourse(entry.item, _context);
      }
    });
  }

  /// 能选的课：往后还有课的，与眼下选着的。
  Future<List<AgendaLink>> _courseChoices(_Entry entry) async {
    await _loadAhead();
    final byTitle = <String, AgendaLink>{};
    for (final e in _ahead) {
      if (e.kind == EventKind.course && e.series != null) byTitle[e.title] ??= findCourse(e.title, _ahead)!;
    }
    final now = entry.item.course;
    return [
      if (now != null && !byTitle.values.any((l) => l.to == now.to)) now,
      ...byTitle.values,
    ];
  }

  /// 一件一件存：哪一件存不下去就留在面板里，别的照存。
  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final work = [for (final e in _entries!) if (e.chosen) e];
    var failed = false;
    Future<void> run() async {
      for (final e in work) {
        // 面板已经关上，剩下的不再存。
        if (_closed.isCompleted) return;
        try {
          final undo = await e.draft.save(container, e.item, widget.source.origin);
          widget.result._saved.add((kind: e.kind, undo: undo));
          e.saved = true;
          e.saveError = null;
        } on Object catch (error) {
          failed = true;
          e.saveError = error;
        }
      }
    }

    await (widget.result._saving = run());
    if (!mounted) return;
    if (!failed) return Navigator.of(context).pop();
    setState(() => _saving = false);
  }

  Future<void> _edit(_Entry entry) => _EntrySheet.open(
        context,
        entry,
        onTurn: (kind) => unawaited(_turn(entry, kind)),
        onReread: () => unawaited(_reread(entry)),
        onCourse: (course) => unawaited(_setCourse(entry, course)),
        courses: () => _courseChoices(entry),
      );

  void _settings() {
    Navigator.of(context).pop();
    widget.onSettings();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final entries = _entries;
    final error = _error;
    final busy = entries == null && error == null && _blocked == null;
    final chosen = entries?.where((e) => e.chosen).length ?? 0;
    final reading = entries?.any((e) => e.reading) ?? false;
    final title = switch (entries) {
      null when busy => null,
      null => l10n.assistantName,
      [] => l10n.intakeNone,
      _ => l10n.intakeFoundCount(entries.length),
    };
    return RucSheetFrame(
      header: Row(
        children: [
          Remi(
            size: 28,
            mood: busy
                ? RemiMood.working
                : entries != null
                    ? RemiMood.done
                    : RemiMood.idle,
          ),
          const SizedBox(width: Gap.m),
          Expanded(
            child: RucSwitcher(
              alignment: Alignment.centerLeft,
              child: title == null
                  ? RucShimmerText(l10n.intakeReading, style: t.heading, base: c.textTertiary, highlight: c.textPrimary)
                  : Text(title, key: ValueKey(title), style: t.heading),
            ),
          ),
        ],
      ),
      action: entries == null || entries.isEmpty
          ? null
          : RucButton(
              label: chosen == 0 ? l10n.intakeNoneSelected : l10n.intakeAddCount(chosen),
              primary: true,
              busy: _saving,
              onPressed: chosen == 0 || _saving || reading ? null : () => unawaited(_save()),
            ),
      children: [
        _SourceView(source: widget.source),
        RucSwitcher(
          child: busy
              ? const SizedBox(key: ValueKey(#busy), height: 120)
              : _blocked != null
                  ? RucMessage(
                      text: _blocked == _Blocked.model ? l10n.intakeNeedsModel : l10n.intakeNeedsVision,
                      actionLabel: l10n.locationOpenSettings,
                      onAction: _settings,
                    )
                  : error is _UnreadableImage
                      ? RucMessage(text: l10n.intakeImageUnreadable)
                      : error != null
                          ? RucFailure(error: error, onRetry: () => unawaited(_read()))
                          : entries!.isEmpty
                              ? const SizedBox(key: ValueKey(#none), height: Gap.xl)
                              : RucSheetGroup(children: [
                                  for (final e in entries)
                                    _Row(
                                      entry: e,
                                      onFlip: () =>
                                          e.draft.ready ? e.change(() => e.on = !e.on) : unawaited(_edit(e)),
                                      onEdit: () => unawaited(_edit(e)),
                                    ),
                                ]),
        ),
      ],
    );
  }
}

class _UnreadableImage implements Exception {
  const _UnreadableImage();
}

/// 原文的头两行，或那几张图。
class _SourceView extends StatelessWidget {
  const _SourceView({required this.source});

  final IntakeSource source;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (source.text case final text?) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
        child: Text(
          text.replaceAll(RegExp(r'\s*\n\s*'), ' '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: context.type.body.copyWith(color: c.textSecondary),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
      child: SizedBox(
        height: 132,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: source.images.length,
          separatorBuilder: (_, _) => const SizedBox(width: Gap.s),
          itemBuilder: (context, i) => ClipPath(
            clipper: ShapeBorderClipper(shape: rucShape(Radii.inner)),
            child: Image.memory(
              source.images[i],
              height: 132,
              // 长截图只露出头一段。
              width: 148,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              cacheWidth: 444,
              errorBuilder: (_, _, _) => ColoredBox(color: c.surfaceMuted, child: const SizedBox(width: 148, height: 132)),
            ),
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.entry, required this.onFlip, required this.onEdit});

  final _Entry entry;
  final VoidCallback onFlip;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final e = entry;
    final second = e.saved
        ? l10n.intakeAdded
        : e.saveError != null
            ? l10n.todoChangeFailed(errorReason(l10n, e.saveError!))
            : e.draft.summary(l10n, DateTime.now());
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TodoTick(on: e.saved || (e.on && e.draft.ready), label: l10n.intakeSelect, onTap: onFlip),
        Expanded(
          child: InkWell(
            onTap: onEdit,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: TodoTick.height),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, Gap.m, Gap.l, Gap.m),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(e.item.title, style: t.rowTitle),
                          // 改好了回来、存好了、没存下，这一句在原处换。
                          RucSwitcher(
                            resize: true,
                            alignment: Alignment.topLeft,
                            child: second == null
                                ? const SizedBox(width: double.infinity)
                                : Padding(
                                    key: ValueKey(second),
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(second,
                                        style: t.rowMeta
                                            .copyWith(color: !e.saved && e.saveError != null ? c.warning : null)),
                                  ),
                          ),
                        ],
                      ),
                    ),
                    // 待办最多，不标；别的标出来，认错了一眼看得到。
                    if (e.kind != intakeKinds.first) ...[
                      const SizedBox(width: Gap.m),
                      Text(e.kind.label(l10n), style: t.rowMeta),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
    return IgnorePointer(
      ignoring: e.saved,
      child: AnimatedOpacity(
        opacity: e.saved ? 0.5 : 1,
        duration: Motion.enter,
        curve: Motion.enterCurve,
        child: row,
      ),
    );
  }
}

/// 添加之前改一项：标题、这一类自己的几行、课程、类别，看它出自哪段话。
class _EntrySheet extends StatefulWidget {
  const _EntrySheet({
    required this.entry,
    required this.title,
    required this.onTurn,
    required this.onReread,
    required this.onCourse,
    required this.courses,
  });

  final _Entry entry;
  final TextEditingController title;
  final ValueChanged<IntakeKind> onTurn;
  final VoidCallback onReread;
  final ValueChanged<AgendaLink?> onCourse;
  final Future<List<AgendaLink>> Function() courses;

  static Future<void> open(
    BuildContext context,
    _Entry entry, {
    required ValueChanged<IntakeKind> onTurn,
    required VoidCallback onReread,
    required ValueChanged<AgendaLink?> onCourse,
    required Future<List<AgendaLink>> Function() courses,
  }) async {
    final title = TextEditingController(text: entry.item.title);
    await showRucSheet<void>(
      context: context,
      builder: (_) => _EntrySheet(
        entry: entry,
        title: title,
        onTurn: onTurn,
        onReread: onReread,
        onCourse: onCourse,
        courses: courses,
      ),
    );
    // 关上就算改好；清空了算没改。
    final text = title.text.trim();
    if (text.isEmpty || text == entry.item.title || !context.mounted) return;
    entry.change(() => entry.item = IntakeItem(title: text, course: entry.item.course, quote: entry.item.quote));
  }

  @override
  State<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<_EntrySheet> {
  Future<void> _pickKind() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = L10n.of(context);
    final picked = await _choose<IntakeKind>(
      title: l10n.intakeKind,
      options: [for (final k in intakeKinds) (k, k.label(l10n))],
      selected: (k) => k == widget.entry.kind,
    );
    if (picked != null && mounted && picked.$1 != widget.entry.kind) widget.onTurn(picked.$1);
  }

  Future<void> _pickCourse() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final l10n = L10n.of(context);
    final courses = await widget.courses();
    if (!mounted) return;
    final now = widget.entry.item.course;
    final picked = await _choose<AgendaLink?>(
      title: l10n.todoCourse,
      options: [(null, l10n.intakeCourseNone), for (final l in courses) (l, l.title)],
      selected: (l) => l?.to == now?.to,
    );
    if (picked != null && mounted) widget.onCourse(picked.$1);
  }

  Future<(T,)?> _choose<T>({
    required String title,
    required List<(T, String)> options,
    required bool Function(T) selected,
  }) =>
      showRucSheet<(T,)>(
        context: context,
        builder: (sheet) => RucSheetFrame(
          title: title,
          children: [
            RucSheetGroup(children: [
              for (final (value, label) in options)
                RucSheetOption(
                  label: label,
                  selected: selected(value),
                  onTap: () => Navigator.of(sheet).pop((value,)),
                ),
            ]),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    return ListenableBuilder(
      listenable: widget.entry,
      builder: (context, _) {
        final entry = widget.entry;
        return RucSheetFrame(
          header: RucTextField.inline(
            controller: widget.title,
            style: t.heading,
            minLines: 1,
            maxLines: 4,
            textInputAction: TextInputAction.done,
          ),
          action: RucButton(label: l10n.actionDone, primary: true, onPressed: () => Navigator.of(context).pop()),
          children: [
            RucSheetGroup(children: [
              // 换了类别是另外几行，重读的途中是一句「正在整理」：整块交替。
              RucSwitcher(
                child: entry.reading
                    ? Padding(
                        key: const ValueKey(#reading),
                        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.l - 2),
                        child: RucShimmerText(l10n.intakeReading,
                            style: t.rowTitle, base: c.textTertiary, highlight: c.textPrimary),
                      )
                    : Column(
                        // 输入框不能接着用上一类的。
                        key: ValueKey(entry.kind.spec.id),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, row) in entry.draft.rows(context, entry.item, entry.setDraft).indexed) ...[
                            if (i > 0) const Divider(),
                            row,
                          ],
                        ],
                      ),
              ),
              RucSheetOption(
                label: l10n.todoCourse,
                value: entry.item.course?.title ?? l10n.intakeCourseNone,
                chevron: true,
                onTap: () => unawaited(_pickCourse()),
              ),
              RucSheetOption(
                label: l10n.intakeKind,
                value: entry.kind.label(l10n),
                chevron: true,
                onTap: entry.reading ? null : () => unawaited(_pickKind()),
              ),
            ]),
            RucMaybe(
              child: switch (entry.readError) {
                null => null,
                final error => Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.s, 0, 0, Gap.m),
                    child: Row(
                      children: [
                        Expanded(child: Text(errorReason(l10n, error), style: t.rowMeta.copyWith(color: c.warning))),
                        RucTextButton(label: l10n.actionRetry, onPressed: widget.onReread),
                      ],
                    ),
                  ),
              },
            ),
            if (entry.item.quote case final quote?)
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
                child: Text(quote, style: t.body.copyWith(color: c.textSecondary)),
              ),
          ],
        );
      },
    );
  }
}
