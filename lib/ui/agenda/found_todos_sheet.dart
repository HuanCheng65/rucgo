import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agent/campus/images.dart';
import '../../agent/llm_client.dart';
import '../../agent/todo_reader.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import '../../state/assistant_config.dart';
import '../../state/portal.dart';
import '../assistant/remi.dart';
import '../failure.dart';
import 'agenda_format.dart';
import 'due_sheet.dart';
import 'todo_row.dart';

/// 从哪里来：粘贴的一段文字，或分享来的几张图（原始的图片文件）。
class FoundSource {
  const FoundSource.text(String this.text) : images = const [];
  const FoundSource.images(this.images) : text = null;

  final String? text;
  final List<Uint8List> images;
}

/// 让 Remi 从 [source] 里找出待办，逐项勾选、改好再添加。
///
/// 用户按「添加」之前什么都不存；关上面板，还没回来的请求也停掉。
class FoundTodosSheet extends ConsumerStatefulWidget {
  const FoundTodosSheet._({required this.source, this.course, required this.onAdd, required this.onSettings});

  final FoundSource source;

  /// 从一门课的页面打开时是那门课：读不出是哪门课的都归到它。
  final AgendaLink? course;

  /// 存下来，存不下去就抛。
  final Future<void> Function(List<AddTodo> changes) onAdd;

  /// 模型没设置、看不了图时去设置。
  final VoidCallback onSettings;

  /// 返回添加了几项；关掉没添加是 0。
  static Future<int> open(
    BuildContext context,
    FoundSource source, {
    AgendaLink? course,
    required Future<void> Function(List<AddTodo> changes) onAdd,
    required VoidCallback onSettings,
  }) async =>
      await showRucSheet<int>(
        context: context,
        builder: (_) => FoundTodosSheet._(source: source, course: course, onAdd: onAdd, onSettings: onSettings),
      ) ??
      0;

  @override
  ConsumerState<FoundTodosSheet> createState() => _FoundTodosSheetState();
}

/// 清单里的一项，改过的截止与标题记在这里。
class _Found {
  _Found({required this.title, required this.due, required this.course, required this.quote});

  String title;
  TodoDue? due;
  final AgendaLink? course;
  final String? quote;
  bool on = true;
}

/// 为什么整理不了，下一步是去设置，不是重试。
enum _Blocked { model, vision }

class _FoundTodosSheetState extends ConsumerState<FoundTodosSheet> {
  final _closed = Completer<void>();
  List<_Found>? _found;
  Object? _error;
  _Blocked? _blocked;
  bool _saving = false;
  Object? _saveError;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  @override
  void dispose() {
    _closed.complete();
    super.dispose();
  }

  Future<void> _read() async {
    if (_error != null) setState(() => _error = null);
    try {
      final config = await ref.read(assistantConfigProvider.future);
      final images = widget.source.images;
      final blocked = !config.llm.complete
          ? _Blocked.model
          : images.isNotEmpty && ref.read(imageInputStoreProvider).of(config.llm) == ImageInput.unsupported
              ? _Blocked.vision
              : null;
      if (blocked != null) {
        if (mounted) setState(() => _blocked = blocked);
        return;
      }
      final found = await _ask(ref.read(chatModelFactoryProvider)(config.llm));
      if (mounted) setState(() => _found = found);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<List<_Found>> _ask(ChatModel model) async {
    // 读不出课表时照样整理，只是对不上是哪门课。
    final courses = await ref.read(scheduleCoursesProvider.future).then(
        (all) => {for (final c in all.values) c.course}.toList(),
        onError: (Object _) => const <String>[]);
    final pieces = <Uint8List>[];
    for (final image in widget.source.images) {
      final shrunk = await shrinkImage(image);
      if (shrunk == null) throw const _UnreadableImage();
      pieces.addAll(shrunk.pieces);
    }
    if (!mounted) return const [];
    final read = await readTodos(
      model,
      text: widget.source.text,
      images: pieces,
      courses: courses,
      now: DateTime.now(),
      cancelled: _closed.future,
    );
    final named = read.any((t) => t.course != null || (t.nextClass && widget.course != null));
    final ahead = !named || !mounted
        ? const <AgendaEvent>[]
        : await ref.read(agendaAheadProvider.future).onError((_, _) => const []);
    return [
      for (final t in read)
        () {
          final course = (t.course == null ? null : findCourse(t.course!, ahead)) ?? widget.course;
          return _Found(
            title: t.title,
            due: t.nextClass && course != null
                ? TodoDue.anchored(DueAnchor(to: course.to, after: DateTime.now()), ahead)
                : t.due,
            course: course,
            quote: t.quote,
          );
        }(),
    ];
  }

  Future<void> _add() async {
    if (_saving) return;
    final kind = widget.source.text == null ? 'image' : 'text';
    final changes = [
      for (final f in _found!)
        if (f.on)
          AddTodo(
            f.title,
            due: f.due,
            about: [?f.course],
            origin: TodoOrigin(kind: kind, quote: f.quote),
            by: 'remi',
          ),
    ];
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.onAdd(changes);
      if (mounted) Navigator.of(context).pop(changes.length);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = error;
      });
    }
  }

  Future<void> _edit(_Found item) async {
    await _FoundEditSheet.open(context, item);
    if (mounted) setState(() {});
  }

  void _settings() {
    Navigator.of(context).pop();
    widget.onSettings();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final found = _found;
    final error = _error;
    final busy = found == null && error == null && _blocked == null;
    final chosen = found?.where((f) => f.on).length ?? 0;
    final title = switch (found) {
      null when busy => null,
      null => l10n.todosTitle,
      [] => l10n.todoFoundNone,
      _ => l10n.todoFoundCount(found.length),
    };
    return AnimatedSize(
      duration: Motion.reduced(context) ? Duration.zero : Motion.enter,
      curve: Motion.enterCurve,
      alignment: Alignment.topCenter,
      child: RucSheetFrame(
        header: Row(
          children: [
            Remi(
              size: 28,
              mood: busy
                  ? RemiMood.working
                  : found != null
                      ? RemiMood.done
                      : RemiMood.idle,
            ),
            const SizedBox(width: Gap.m),
            Expanded(
              child: title == null
                  ? RucShimmerText(l10n.todoReading, style: t.heading, base: c.textTertiary, highlight: c.textPrimary)
                  : Text(title, style: t.heading),
            ),
          ],
        ),
        action: found == null || found.isEmpty
            ? null
            : RucButton(
                label: chosen == 0 ? l10n.todoNoneSelected : l10n.todoAddCount(chosen),
                primary: true,
                onPressed: chosen == 0 || _saving ? null : _add,
              ),
        children: [
          _Source(source: widget.source),
          if (busy)
            const SizedBox(height: 120)
          else if (_blocked case final blocked?)
            RucMessage(
              text: blocked == _Blocked.model ? l10n.todoNeedsModel : l10n.todoNeedsVision,
              actionLabel: l10n.locationOpenSettings,
              onAction: _settings,
            )
          else if (error is _UnreadableImage)
            RucMessage(text: l10n.todoImageUnreadable)
          else if (error != null)
            RucFailure(error: error, onRetry: () => unawaited(_read()))
          else if (found!.isEmpty)
            const SizedBox(height: Gap.xl)
          else
            RucSheetGroup(children: [
              for (final f in found)
                _FoundRow(item: f, onFlip: () => setState(() => f.on = !f.on), onEdit: () => unawaited(_edit(f))),
            ]),
          if (_saveError case final error?)
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
              child: Text(l10n.todoChangeFailed(errorReason(l10n, error)), style: t.rowMeta.copyWith(color: c.warning)),
            ),
        ],
      ),
    );
  }
}

class _UnreadableImage implements Exception {
  const _UnreadableImage();
}

/// 原文的头两行，或分享来的图。
class _Source extends StatelessWidget {
  const _Source({required this.source});

  final FoundSource source;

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

class _FoundRow extends StatelessWidget {
  const _FoundRow({required this.item, required this.onFlip, required this.onEdit});

  final _Found item;
  final VoidCallback onFlip;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final due = dueText(l10n, item.due, DateTime.now());
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TodoTick(on: item.on, label: l10n.todoSelect, onTap: onFlip),
        Expanded(
          child: InkWell(
            onTap: onEdit,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: TodoTick.height),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, Gap.m, Gap.l, Gap.m),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(item.title, style: t.rowTitle),
                    if (due != null) ...[
                      const SizedBox(height: 2),
                      Text(due, style: t.rowMeta),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 添加之前改一项：内容、截止，看它出自哪句话。
class _FoundEditSheet extends StatefulWidget {
  const _FoundEditSheet({required this.item, required this.title});

  final _Found item;
  final TextEditingController title;

  static Future<void> open(BuildContext context, _Found item) async {
    final title = TextEditingController(text: item.title);
    await showRucSheet<void>(context: context, builder: (_) => _FoundEditSheet(item: item, title: title));
    // 关上就算改好；清空了算没改。
    if (title.text.trim() case final text when text.isNotEmpty) item.title = text;
  }

  @override
  State<_FoundEditSheet> createState() => _FoundEditSheetState();
}

class _FoundEditSheetState extends State<_FoundEditSheet> {
  Future<void> _due() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await showDueSheet(context, due: widget.item.due, course: widget.item.course);
    if (picked != null && mounted) setState(() => widget.item.due = picked.due);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final item = widget.item;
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
          RucSheetOption(
            label: l10n.todoDue,
            value: dueText(l10n, item.due, DateTime.now()) ?? l10n.todoDueNone,
            chevron: true,
            onTap: _due,
          ),
          if (item.course case final course?) RucSheetOption(label: l10n.todoCourse, value: course.title),
        ]),
        if (item.quote case final quote?)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: Text(quote, style: t.body.copyWith(color: context.colors.textSecondary)),
          ),
      ],
    );
  }
}
