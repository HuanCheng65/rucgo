/// 制作页（原型 v6）：上半是应用的实时预览（可切到源码），下半是和写应用的模型的对话。
/// 交付后顶栏右边是「添加」（新应用）或「更新」（改已有的）。
///
/// 制作本身在 [BuildJob] 里，离开这一页也接着做；再进来看到的是同一份。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../state/assistant.dart';
import '../app_view.dart';
import '../apps.dart';
import 'app_look.dart';
import 'build_job.dart';
import 'tools.dart';

class BuildScreen extends ConsumerStatefulWidget {
  const BuildScreen({super.key, required this.job, this.request});

  final BuildJob job;

  /// 进来就发的第一句话（从入口直接带着要求进来时）。
  final String? request;

  /// 新做一个应用。
  static Future<void> create(BuildContext context, WidgetRef ref, {String? request}) async {
    final job = await ref.read(buildJobsProvider).create();
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BuildScreen(job: job, request: request),
      ),
    );
  }

  /// 打开一个项目：改已有应用，或从 Remi 的卡回到制作中的那一个。
  /// [request] 给了就进来直接发（如应用出错后点「修复」）。
  static Future<void> open(BuildContext context, WidgetRef ref, String project, {String? request}) async {
    final job = await ref.read(buildJobsProvider).open(project);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BuildScreen(job: job, request: request),
      ),
    );
  }

  @override
  ConsumerState<BuildScreen> createState() => _BuildScreenState();
}

class _BuildScreenState extends ConsumerState<BuildScreen> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  bool _code = false;
  bool _todosOpen = false;
  bool _installing = false;
  String? _runtime;

  /// 输入条上附的图（data URL），发出去就清空。
  final _pictures = <String>[];
  static const _maxPictures = 4;

  BuildJob get job => widget.job;

  @override
  void initState() {
    super.initState();
    job.addListener(_changed);
    unawaited(
      rootBundle.loadString('assets/miniapp/runtime.js').then((r) {
        if (mounted) setState(() => _runtime = r);
      }),
    );
    if (widget.request case final r?) unawaited(job.send(r));
  }

  @override
  void dispose() {
    job.removeListener(_changed);
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    _toEnd();
  }

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) {
      unawaited(
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: Motion.of(context, Motion.enter),
          curve: Motion.enterCurve,
        ),
      );
    }
  });

  void _send([String? text]) {
    final t = (text ?? _input.text).trim();
    final pictures = text == null ? [..._pictures] : const <String>[];
    if ((t.isEmpty && pictures.isEmpty) || job.running) return;
    _input.clear();
    setState(_pictures.clear);
    unawaited(job.send(t, pictures: pictures));
  }

  /// 从相册选图附上。长边缩到 1568（各家看图都按这个上限算），模型记为看不了图时不让附。
  Future<void> _pickPictures() async {
    final messenger = ScaffoldMessenger.of(context);
    final config = await ref.read(assistantConfigProvider.future);
    if (ref.read(imageInputStoreProvider).of(config.llm) == ImageInput.unsupported) {
      messenger.showRucSnackBar('当前模型看不了图片，可以在「设置 › Remi › 模型」里更换');
      return;
    }
    final room = _maxPictures - _pictures.length;
    if (room <= 0) return;
    final List<XFile> picked;
    try {
      picked = await ImagePicker().pickMultiImage(maxWidth: 1568, maxHeight: 1568, imageQuality: 85, limit: room);
    } on PlatformException catch (e) {
      messenger.showRucSnackBar(e.message ?? '没能打开相册');
      return;
    }
    final urls = <String>[];
    for (final file in picked.take(room)) {
      final bytes = await file.readAsBytes();
      final mime = file.mimeType ?? (file.name.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg');
      urls.add('data:$mime;base64,${base64Encode(bytes)}');
    }
    if (mounted && urls.isNotEmpty) setState(() => _pictures.addAll(urls));
  }

  Future<void> _add() async {
    setState(() => _installing = true);
    try {
      final plan = await job.plan();
      if (!mounted) return;
      final updating = job.installed != null;
      if (!updating) {
        setState(() => _installing = false);
        if (await _confirmInstall(plan) != true || !mounted) return;
        setState(() => _installing = true);
      }
      final app = await job.install(plan);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showRucSnackBar(updating ? '已更新到第 ${plan.version} 版' : '已添加到「我的应用」');
      if (!updating) {
        // 新应用添加后直接打开它，制作页退下。
        final nav = Navigator.of(context);
        nav.pop();
        unawaited(openMiniApp(nav.context, app));
      }
    } on Object catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showRucSnackBar('$e');
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<bool?> _confirmInstall(InstallPlan plan) => showRucSheet<bool>(
    context: context,
    builder: (sheet) => _InstallSheet(plan: plan, name: job.name),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final phase = job.phase;
    final canAdd = phase == BuildPhase.ready && !job.running;
    final updating = job.installed != null;
    return Scaffold(
      backgroundColor: c.background,
      body: RucSystemBars(
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l - 2, Gap.s, Gap.l - 2, Gap.s),
                child: Row(
                  children: [
                    RucBarAction(
                      icon: Icons.arrow_back,
                      tooltip: '返回',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    Expanded(
                      child: Text(
                        job.name,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.barTitle,
                      ),
                    ),
                    SizedBox(
                      width: 76,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: RucSwitcher(
                          fast: true,
                          scale: true,
                          child: canAdd || _installing
                              ? MiniPillButton(
                                  key: const ValueKey('add'),
                                  label: updating ? '更新' : '添加',
                                  busy: _installing,
                                  onTap: _installing ? null : _add,
                                )
                              : const SizedBox(key: ValueKey('none'), height: 40),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              _PreviewPane(job: job, runtime: _runtime, code: _code, onCode: (v) => setState(() => _code = v)),
              Expanded(child: _conversation(context)),
              if (job.todos.isNotEmpty && job.todos.any((x) => !x.done))
                _TodoStrip(todos: job.todos, open: _todosOpen, onTap: () => setState(() => _todosOpen = !_todosOpen)),
              _Composer(
                controller: _input,
                focus: _focus,
                hint: job.items.isEmpty ? '描述想要的应用' : '描述要修改的地方',
                running: job.running,
                onSend: _send,
                onStop: job.stop,
                pictures: _pictures,
                onPick: _pictures.length < _maxPictures ? () => unawaited(_pickPictures()) : null,
                onRemove: (i) => setState(() => _pictures.removeAt(i)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _conversation(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final asked = job.asked;
    final last = job.items.lastOrNull;
    final thinking = job.running && (last is! BuildReply || last.text.isEmpty);
    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(pageInset - 2, Gap.l, pageInset - 2, Gap.m),
      children: [
        for (final item in job.items)
          if (_shown(item))
            Padding(
              padding: const EdgeInsets.only(bottom: Gap.m),
              child: switch (item) {
                BuildSaid(:final text, :final pictures) => _Bubble(text, pictures: pictures),
                BuildReply(:final text) => Text(text.toString().trim(), style: t.body.copyWith(height: 1.6)),
                BuildNote(:final text, :final error) => Text(
                  text,
                  style: t.rowMeta.copyWith(color: error ? c.warning : c.textSecondary),
                ),
                final BuildStep s => _StepLine(step: s),
              },
            ),
        if (thinking)
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.m),
            child: RucShimmerText('制作中', style: t.rowMeta, base: c.textTertiary, highlight: c.textPrimary),
          ),
        if (job.error case final e?)
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.m),
            child: Text(e, style: t.rowMeta.copyWith(color: c.warning)),
          ),
        if (asked != null && !job.running) ...[
          Text(asked.question, style: t.body.copyWith(height: 1.6)),
          const SizedBox(height: Gap.s),
          Wrap(
            spacing: Gap.s,
            runSpacing: Gap.s,
            children: [
              for (final o in asked.options) _OptionChip(label: o, onTap: () => _send(o)),
              _OptionChip(label: '其他', outlined: true, onTap: _focus.requestFocus),
            ],
          ),
        ],
      ],
    );
  }
}

/// 对话里列不列：待办有输入条上方那一条，交付成功由 summary 那段话说，都不再占一行。
bool _shown(BuildItem item) => switch (item) {
  BuildStep(tool: BuildTools.todoName) => false,
  BuildStep(tool: BuildTools.finishName, :final result?) when result.ok => false,
  _ => true,
};

// ---- 预览 ----

class _PreviewPane extends StatelessWidget {
  const _PreviewPane({required this.job, required this.runtime, required this.code, required this.onCode});

  final BuildJob job;
  final String? runtime;
  final bool code;
  final ValueChanged<bool> onCode;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final bundle = job.previewBundle;
    final runtime = this.runtime;
    final height = (MediaQuery.sizeOf(context).height * 0.42).clamp(260.0, 420.0);
    final Widget body;
    if (bundle != null && runtime != null && !code) {
      body = _Preview(key: ValueKey(job.previewSerial), job: job, runtime: runtime, bundle: bundle);
    } else if (bundle != null && code) {
      body = _Source(files: job.files);
    } else {
      body = Center(
        key: ValueKey(job.phase),
        child: switch (job.phase) {
          BuildPhase.asking => Text('等待回答', style: t.rowMeta),
          BuildPhase.working => Column(
            mainAxisSize: MainAxisSize.min,
            spacing: Gap.m,
            children: [
              SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: c.textPrimary)),
              Text('正在制作', style: t.rowMeta),
            ],
          ),
          _ => Text('暂无预览', style: t.rowMeta),
        },
      );
    }
    final draft = job.installed != null && job.phase == BuildPhase.ready;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l),
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(Radii.card),
              side: BorderSide(color: c.border),
            ),
          ),
          child: ClipPath(
            clipper: ShapeBorderClipper(shape: rucShape(Radii.card)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: code ? c.surface : c.background),
                RucSwitcher(child: body),
                if (bundle != null)
                  Positioned(
                    right: Gap.s + 2,
                    top: Gap.s + 2,
                    child: _Segment(code: code, onCode: onCode),
                  ),
                if (draft)
                  Positioned(
                    left: Gap.m,
                    top: Gap.m + 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 2),
                      decoration: ShapeDecoration(color: c.brandMuted, shape: rucShape(Radii.inner)),
                      child: Text('草稿', style: t.badge.copyWith(color: c.brandOnMuted)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 预览里的应用：自己一套导航（应用里压的页留在框里），不让出状态栏。
class _Preview extends StatelessWidget {
  const _Preview({super.key, required this.job, required this.runtime, required this.bundle});

  final BuildJob job;
  final String runtime;
  final String bundle;

  @override
  Widget build(BuildContext context) => MediaQuery.removePadding(
    context: context,
    removeTop: true,
    removeBottom: true,
    child: HeroControllerScope.none(
      child: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => MiniAppView(
            title: job.name,
            runtime: runtime,
            bundle: bundle,
            capabilities: job.sandbox.call,
            onFix: (error) => unawaited(job.fix(error)),
          ),
        ),
      ),
    ),
  );
}

class _Source extends StatelessWidget {
  const _Source({required this.files});

  final Map<String, String> files;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final names = files.keys.toList()..sort((a, b) => a == 'App.tsx' ? -1 : (b == 'App.tsx' ? 1 : a.compareTo(b)));
    const mono = TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.6);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(Gap.l, 52, Gap.l, Gap.l),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SelectableText.rich(
          TextSpan(
            children: [
              for (final (i, n) in names.indexed) ...[
                if (names.length > 1)
                  TextSpan(
                    text: '${i == 0 ? '' : '\n'}// $n\n',
                    style: mono.copyWith(color: c.textTertiary),
                  ),
                TextSpan(
                  text: files[n]!.trimRight(),
                  style: mono.copyWith(color: c.textPrimary),
                ),
                const TextSpan(text: '\n'),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 预览与源码切换：一对小图标钮。
class _Segment extends StatelessWidget {
  const _Segment({required this.code, required this.onCode});

  final bool code;
  final ValueChanged<bool> onCode;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget button(bool isCode, IconData icon, String label) {
      final on = code == isCode;
      return Tooltip(
        message: label,
        child: InkWell(
          onTap: () => onCode(isCode),
          customBorder: const StadiumBorder(),
          child: AnimatedContainer(
            duration: Motion.of(context, Motion.press),
            width: 36,
            height: 28,
            decoration: ShapeDecoration(color: on ? c.surfaceMuted : Colors.transparent, shape: const StadiumBorder()),
            child: Icon(icon, size: 16, color: c.textPrimary),
          ),
        ),
      );
    }

    return Material(
      color: c.surface,
      shape: const StadiumBorder(),
      elevation: 1,
      shadowColor: Colors.black26,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [button(false, Icons.grid_view_rounded, '预览'), button(true, Icons.code, '源码')],
        ),
      ),
    );
  }
}

// ---- 对话 ----

class _Bubble extends StatelessWidget {
  const _Bubble(this.text, {this.pictures = const []});

  final String text;
  final List<String> pictures;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: LayoutBuilder(
        builder: (context, constraints) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.82),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (pictures.isNotEmpty) ...[
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: Gap.xs,
                  runSpacing: Gap.xs,
                  children: [for (final url in pictures) _Thumb(url, size: 96)],
                ),
                const SizedBox(height: Gap.xs),
              ],
              Container(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l - 2, vertical: Gap.s + 2),
                decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.control)),
                child: SelectableText(text, style: context.type.rowTitle),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 附图的缩略图。
class _Thumb extends StatelessWidget {
  const _Thumb(this.url, {required this.size});

  final String url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bytes = UriData.parse(url).contentAsBytes();
    return ClipRRect(
      borderRadius: BorderRadius.circular(Radii.control / 2),
      child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true),
    );
  }
}

/// 一次工具调用：小图标与一句话，点开看输出。
class _StepLine extends StatefulWidget {
  const _StepLine({required this.step});

  final BuildStep step;

  @override
  State<_StepLine> createState() => _StepLineState();
}

class _StepLineState extends State<_StepLine> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final s = widget.step;
    final r = s.result;
    final failed = r != null && !r.ok;
    final (icon, title) = switch (s.tool) {
      _ when s.isCheck && r == null => (Icons.fact_check_outlined, '检查中'),
      _ when s.isCheck => (failed ? Icons.error_outline : Icons.check, failed ? '检查发现问题' : '检查通过'),
      BuildTools.readName => (Icons.description_outlined, s.title),
      BuildTools.writeName => (Icons.code, s.title.replaceFirst('写入', '编写')),
      BuildTools.editName => (Icons.edit_outlined, s.title),
      BuildTools.todoName => (Icons.checklist, '列出步骤'),
      BuildTools.finishName => (failed ? Icons.error_outline : Icons.check, failed ? '还不能交付' : '交付'),
      _ => (Icons.terminal, s.title),
    };
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: r == null ? null : () => setState(() => _open = !_open),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            spacing: Gap.s,
            children: [
              Icon(icon, size: 15, color: failed ? c.warning : c.textSecondary),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.rowMeta.copyWith(color: failed ? c.warning : c.textSecondary),
                ),
              ),
            ],
          ),
          RucExpand(
            open: _open && r != null,
            builder: (_) => Container(
              margin: const EdgeInsets.only(top: Gap.s),
              padding: const EdgeInsets.all(Gap.m),
              width: double.infinity,
              decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.inner + 4)),
              child: SelectableText(
                r?.text.trimRight() ?? '',
                style: TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.5, color: c.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OptionChip extends StatelessWidget {
  const _OptionChip({required this.label, required this.onTap, this.outlined = false});

  final String label;
  final VoidCallback onTap;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return RucPressScale(
      child: Material(
        color: outlined ? Colors.transparent : c.surface,
        shape: StadiumBorder(side: outlined ? BorderSide(color: c.border) : BorderSide.none),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: context.type.rowTitle.copyWith(color: outlined ? c.textSecondary : c.textPrimary),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 输入条上方的待办：一行写正在做的那步与进度，点开看全部。
class _TodoStrip extends StatelessWidget {
  const _TodoStrip({required this.todos, required this.open, required this.onTap});

  final List<BuildTodo> todos;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final done = todos.where((x) => x.done).length;
    final current = todos.where((x) => x.active).firstOrNull ?? todos.firstWhere((x) => !x.done);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.control),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  spacing: Gap.s,
                  children: [
                    Expanded(
                      child: Text(current.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                    ),
                    Text(
                      '$done/${todos.length}',
                      style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: Motion.of(context, Motion.enter),
                      child: Icon(Icons.expand_less, size: 20, color: c.textTertiary),
                    ),
                  ],
                ),
                RucExpand(
                  open: open,
                  builder: (_) => Padding(
                    padding: const EdgeInsets.only(top: Gap.m),
                    child: Column(
                      spacing: Gap.s,
                      children: [
                        for (final todo in todos)
                          Row(
                            spacing: Gap.s,
                            children: [
                              Icon(
                                todo.done
                                    ? Icons.check_circle
                                    : todo.active
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                                size: 18,
                                color: todo.done || todo.active ? c.textPrimary : c.textTertiary,
                              ),
                              Expanded(
                                child: Text(
                                  todo.text,
                                  style: t.rowTitle.copyWith(color: todo.done ? c.textTertiary : c.textPrimary),
                                ),
                              ),
                            ],
                          ),
                      ],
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
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focus,
    required this.hint,
    required this.running,
    required this.onSend,
    required this.onStop,
    this.pictures = const [],
    this.onPick,
    this.onRemove,
  });

  final List<String> pictures;
  final VoidCallback? onPick;
  final void Function(int index)? onRemove;
  final TextEditingController controller;
  final FocusNode focus;
  final String hint;
  final bool running;
  final VoidCallback onSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(Gap.m + 2, Gap.xs, Gap.m + 2, (keyboard > 0 ? 0 : bottom) + Gap.m),
      child: Material(
        color: c.surface,
        shape: rucShape(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (pictures.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, Gap.m, 0),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (i, url) in pictures.indexed)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: Gap.xs),
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                _Thumb(url, size: 64),
                                PositionedDirectional(
                                  top: 2,
                                  end: 2,
                                  child: Material(
                                    color: c.textPrimary.withValues(alpha: 0.6),
                                    shape: const CircleBorder(),
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: () => onRemove?.call(i),
                                      child: Tooltip(
                                        message: '移除',
                                        child: Icon(Icons.close, size: 16, color: c.surface),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 6, 0, 6),
                    child: IconButton(
                      onPressed: running ? null : onPick,
                      tooltip: '添加图片',
                      icon: Icon(Icons.add_photo_alternate_outlined, color: c.textSecondary),
                      style: IconButton.styleFrom(fixedSize: const Size.square(44)),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.xs, 16, 0, 16),
                      child: TextField(
                        controller: controller,
                        focusNode: focus,
                        style: t.rowTitle,
                        minLines: 1,
                        maxLines: 5,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => onSend(),
                        decoration: InputDecoration.collapsed(
                          hintText: hint,
                          hintStyle: t.rowTitle.copyWith(color: c.textTertiary),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(6),
                    child: ListenableBuilder(
                      listenable: controller,
                      builder: (context, _) {
                        final empty = controller.text.trim().isEmpty && pictures.isEmpty;
                        final shown = running || !empty;
                        return AnimatedOpacity(
                          opacity: shown ? 1 : 0,
                          duration: Motion.of(context, Motion.press),
                          child: IgnorePointer(
                            ignoring: !shown,
                            child: Material(
                              color: c.textPrimary,
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: running ? onStop : onSend,
                                child: SizedBox.square(
                                  dimension: 44,
                                  child: Tooltip(
                                    message: running ? '停止' : '发送',
                                    child: Icon(
                                      running ? Icons.stop_rounded : Icons.arrow_upward,
                                      size: 22,
                                      color: c.surface,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---- 添加 ----

class _InstallSheet extends StatelessWidget {
  const _InstallSheet({required this.plan, required this.name});

  final InstallPlan plan;
  final String name;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final lines = [
      for (final s in plan.scopes.toList()..sort()) ?scopeLine(s),
      if (plan.runsInBackground) (Icons.schedule, '后台定时运行'),
    ];
    return RucSheetFrame(
      header: Row(
        spacing: Gap.m,
        children: [
          MiniAppIcon(id: plan.appJson['id'] as String? ?? name, icon: plan.appJson['icon'] as String?, size: 52),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(name, style: t.heading),
                if (plan.appJson['description'] case final String d) Text(d, style: t.rowMeta),
              ],
            ),
          ),
        ],
      ),
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Gap.s,
        children: [
          RucButton(label: '添加', primary: true, onPressed: () => Navigator.of(context).pop(true)),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(44),
              foregroundColor: context.colors.textPrimary,
            ),
            child: Text('取消', style: t.button.copyWith(color: context.colors.textPrimary)),
          ),
        ],
      ),
      children: [
        if (lines.isNotEmpty)
          RucSheetGroup(
            children: [for (final (icon, label) in lines) RucSheetOption(icon: icon, label: label)],
          ),
      ],
    );
  }
}
