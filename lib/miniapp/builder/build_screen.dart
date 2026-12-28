/// 制作页（原型 v7「C+」）：顶栏中间切「对话」「预览」，两边都铺满；输入条、正在做的步骤
/// 两边都在，模型提问时在预览上也能直接回答。对话里每交付一版有一张版本卡，点了在预览里看
/// 那一版。不做左右滑动切换：应用里有左滑的行，系统返回也是横滑。
/// 交付后顶栏右边是「添加」（新应用）或「更新」（改已有的）。
///
/// 制作本身在 [BuildJob] 里，离开这一页也接着做；再进来看到的是同一份。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../agent/tools/todo.dart' show WorkStep;
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/assistant_config.dart';
import '../../ui/assistant/answer_markdown.dart' show plainAnswer;
import '../../ui/assistant/assistant_model_page.dart' show ModelSettingsPage;
import '../../ui/assistant/streaming_text.dart';
import '../app_view.dart';
import '../apps.dart';
import '../browser/web_host.dart' show webPanelViewType;
import '../browser/web_devtool.dart';
import '../permissions.dart';
import '../studio/devtool.dart' show MiniPreview;
import 'app_look.dart';
import 'build_job.dart';
import 'session.dart' show BuildAsked;
import 'tools.dart';

class BuildScreen extends ConsumerStatefulWidget {
  const BuildScreen({super.key, required this.job, this.request, this.action});

  final BuildJob job;

  /// 进来就发的第一句话（从入口直接带着要求进来时）。
  final String? request;

  /// 从通知的按钮进来：preview 先看预览，add 进来就添加（与按顶栏「添加」一样）。
  final String? action;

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
  static Future<void> open(BuildContext context, WidgetRef ref, String project, {String? request, String? action}) async {
    final job = await ref.read(buildJobsProvider).open(project);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BuildScreen(job: job, request: request, action: action),
      ),
    );
  }

  @override
  ConsumerState<BuildScreen> createState() => _BuildScreenState();
}

class _BuildScreenState extends ConsumerState<BuildScreen> {
  late final _input = TextEditingController(text: job.draft);
  final _focus = FocusNode();
  final _scroll = ScrollController();
  bool _code = false;
  bool _todosOpen = false;

  /// 在看预览（否则在看对话）。改已有应用、进来不带要求时先看预览。
  late bool _previewTab = widget.action == 'preview' || (widget.request == null && job.previewBundle != null);

  /// 切到对话以后预览又换过：「预览」上挂一个点。
  int _seenPreview = 0;
  bool _installing = false;

  /// 输入条上附的图，发出去就清空。
  List<String> get _pictures => job.pictures;
  static const _maxPictures = 4;

  BuildJob get job => widget.job;

  @override
  void initState() {
    super.initState();
    job.addListener(_changed);
    job.watchers++;
    if (widget.request case final r?) unawaited(job.send(r));
    if (widget.action == 'add') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && job.phase == BuildPhase.ready && !job.running) unawaited(_add());
      });
    }
  }

  @override
  void dispose() {
    job.watchers--;
    job.removeListener(_changed);
    job.draft = _input.text;
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 还没填模型服务、也还没说过话：先请用户去设置，写了要求再说就白写了。
  bool get _needsModel =>
      job.items.isEmpty && !(ref.watch(assistantConfigProvider).value?.llm.complete ?? true);

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (_previewTab) _seenPreview = job.previewSerial;
    });
    _toEnd();
  }

  void _tab(bool preview) {
    if (preview == _previewTab) return;
    setState(() {
      _previewTab = preview;
      if (preview) _seenPreview = job.previewSerial;
    });
    if (!preview) _toEnd();
  }

  Future<void> _showVersion(int? n) async {
    _tab(true);
    try {
      await job.showVersion(n);
      if (mounted) setState(() => _seenPreview = job.previewSerial);
    } on Object catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showRucSnackBar(buildErrorText(e));
    }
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
      if (!mounted) return;
      messenger.showRucSnackBar(
        '当前模型不支持图片',
        action: SnackBarAction(label: '更换模型', onPressed: () => mounted ? unawaited(ModelSettingsPage.open(context)) : null),
      );
      return;
    }
    if (!mounted) return;
    final room = _maxPictures - _pictures.length;
    if (room <= 0) {
      messenger.showRucSnackBar(L10n.of(context).attachLimit(_maxPictures), replace: true);
      return;
    }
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
        if (await confirmInstall(context, plan, name: job.name) != true || !mounted) return;
        setState(() => _installing = true);
      }
      final app = await job.install(plan);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showRucSnackBar(updating ? '已更新到第 ${plan.version} 版' : '已添加到「服务 › 我的」');
      if (!updating) {
        // 新应用添加后直接打开它，制作页退下。
        final nav = Navigator.of(context);
        nav.pop();
        unawaited(openMiniApp(nav.context, app));
      }
    } on Object catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showRucSnackBar(buildErrorText(e));
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final phase = job.phase;
    final canAdd = phase == BuildPhase.ready && !job.running;
    final updating = job.installed != null;
    final asked = job.running ? null : job.asked;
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
                    SizedBox(
                      width: 76,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: RucBarAction(
                          icon: Icons.arrow_back,
                          tooltip: '返回',
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Center(
                        // 预览上看不到的事：模型在问、预览换了新的。
                        child: RucSegmented(
                          labels: const ['对话', '预览'],
                          selected: _previewTab ? 1 : 0,
                          onChanged: (i) => _tab(i == 1),
                          dots: [
                            _previewTab && asked != null,
                            !_previewTab && job.previewSerial > _seenPreview && job.previewBundle != null,
                          ],
                        ),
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
                              : job.web.isOpen
                              ? RucBarAction(
                                  key: const ValueKey('web'),
                                  icon: Icons.language,
                                  tooltip: '浏览器',
                                  onPressed: () => openWebPanel(context, job.web),
                                )
                              : const SizedBox(key: ValueKey('none'), height: 40),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: _previewTab ? 1 : 0,
                  sizing: StackFit.expand,
                  children: [
                    _conversation(context),
                    _PreviewTab(
                      job: job,
                      code: _code,
                      onCode: (v) => setState(() => _code = v),
                      onVersion: (n) => unawaited(_showVersion(n)),
                    ),
                  ],
                ),
              ),
              if (job.confirming case final c?)
                _WebConfirmCard(confirm: c, onWeb: job.web.isOpen ? () => openWebPanel(context, job.web) : null)
              else if (_previewTab && asked != null)
                _AskCard(
                  asked: asked,
                  onPick: _send,
                  onOther: _focus.requestFocus,
                  onWeb: job.web.isOpen ? () => openWebPanel(context, job.web) : null,
                ),
              if (job.todos.isNotEmpty && job.todos.any((x) => !x.done))
                _TodoStrip(todos: job.todos, open: _todosOpen, onTap: () => setState(() => _todosOpen = !_todosOpen))
              else if (_previewTab && job.running)
                _WorkingLine(job: job),
              if (!_needsModel)
                _Composer(
                  controller: _input,
                  focus: _focus,
                  hint: job.items.isEmpty ? '描述想要的应用' : '描述要修改的地方',
                  running: job.running,
                  onSend: _send,
                  onStop: job.stop,
                  pictures: _pictures,
                  onPick: () => unawaited(_pickPictures()),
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
    if (_needsModel) {
      final l10n = L10n.of(context);
      return Center(
        child: RucMessage(
          text: l10n.assistantNotConfigured,
          actionLabel: l10n.assistantConfigure,
          onAction: () => ModelSettingsPage.open(context),
        ),
      );
    }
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
                BuildReply(:final text) => StreamingText(
                  key: ObjectKey(item),
                  text: text.toString().trim(),
                  style: t.body.copyWith(height: 1.6),
                  streaming: job.running && identical(item, last),
                ),
                BuildVersion(:final number, :final note) => _VersionCard(
                  job: job,
                  number: number,
                  note: note,
                  onTap: () => unawaited(_showVersion(number)),
                ),
                BuildNote(:final text, :final error) => Text(
                  text,
                  style: t.rowMeta.copyWith(color: error ? c.warning : c.textSecondary),
                ),
                final BuildStep s => _StepLine(step: s),
              },
            ),
        // 浏览器开着：列表末尾一张卡片放实时画面，点开面板。
        if (job.web.isOpen)
          Padding(
            padding: const EdgeInsets.only(bottom: Gap.m),
            child: _BrowserCard(web: job.web),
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
        if (job.halted)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _OptionChip(label: '继续', onTap: () => unawaited(job.send('继续'))),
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
              if (job.web.isOpen) _OptionChip(label: '打开网页', outlined: true, onTap: () => openWebPanel(context, job.web)),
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

/// 「预览」一页：应用铺满，左上切版本，右上切源码。
class _PreviewTab extends StatelessWidget {
  const _PreviewTab({
    required this.job,
    required this.code,
    required this.onCode,
    required this.onVersion,
  });

  final BuildJob job;
  final bool code;
  final ValueChanged<bool> onCode;
  final ValueChanged<int?> onVersion;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final bundle = job.previewBundle;
    final Widget body;
    if (bundle != null && !code) {
      body = _Preview(job: job);
    } else if (bundle != null && code) {
      body = _Source(key: ValueKey(('code', job.previewSerial)), files: job.files);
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (bundle != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.xs),
            child: Row(
              children: [
                _VersionMenu(job: job, onVersion: onVersion),
                const Spacer(),
                _SmallToggle(
                  icon: Icons.code,
                  tooltip: code ? '看预览' : '看源码',
                  on: code,
                  onTap: () => onCode(!code),
                ),
              ],
            ),
          ),
        Expanded(
          child: ColoredBox(
            color: code ? c.surface : c.background,
            child: RucSwitcher(child: body),
          ),
        ),
      ],
    );
  }
}

/// 预览左上：现在看的是哪一版，点开换。
class _VersionMenu extends StatelessWidget {
  const _VersionMenu({required this.job, required this.onVersion});

  final BuildJob job;
  final ValueChanged<int?> onVersion;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final n = job.previewing;
    final label = n != null ? '第 $n 版' : (job.versions.isEmpty ? '草稿' : '最新');
    return RucMenu(
      semanticLabel: '切换版本',
      groups: [
        [
          RucMenuItem(label: job.versions.isEmpty ? '草稿' : '最新', selected: n == null, onTap: () => onVersion(null)),
          for (final v in job.versions.reversed)
            RucMenuItem(
              label: v.note.isEmpty ? '第 ${v.number} 版' : '第 ${v.number} 版 · ${plainAnswer(v.note)}',
              selected: n == v.number,
              onTap: () => onVersion(v.number),
            ),
        ],
      ],
      triggerBuilder: (context, toggle) => Material(
        color: c.surface,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: job.versions.isEmpty ? null : toggle,
          child: SizedBox(
            height: 32,
            child: Padding(
              padding: const EdgeInsets.only(left: Gap.m, right: Gap.s),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 2,
                children: [
                  Text(label, style: t.rowMeta.copyWith(color: c.textSecondary)),
                  if (job.versions.isNotEmpty) Icon(Icons.expand_more, size: 18, color: c.textSecondary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 白底小圆钮，开着时反色。
class _SmallToggle extends StatelessWidget {
  const _SmallToggle({required this.icon, required this.tooltip, required this.on, required this.onTap});

  final IconData icon;
  final String tooltip;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: on ? c.textPrimary : c.surface,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(
            dimension: 32,
            child: Icon(icon, size: 16, color: on ? c.surface : c.textSecondary),
          ),
        ),
      ),
    );
  }
}

/// 预览里的应用：自己一套导航（应用里压的页留在框里），不让出状态栏。应用是这次制作的
/// [BuildJob.preview]，模型调试时点的也是它；这里只负责显示，看着的时候不让它关。
class _Preview extends StatefulWidget {
  const _Preview({required this.job});

  final BuildJob job;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  MiniPreview get _preview => widget.job.preview;

  @override
  void initState() {
    super.initState();
    _preview
      ..attach()
      ..addListener(_changed);
    _changed();
  }

  void _changed() {
    // 换了代码（或关了）：看着就重新起。
    if (_preview.host == null && _preview.bundle != null) unawaited(_preview.ensure());
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _preview
      ..removeListener(_changed)
      ..detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = _preview.host;
    if (host == null) return const Center(child: CircularProgressIndicator(strokeWidth: 2.5));
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      child: HeroControllerScope.none(
        // 换一个应用就换一套导航，上一个压的页不留。
        child: Navigator(
          key: ObjectKey(host),
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => MiniAppView.hosted(
              host: host,
              title: widget.job.name,
              onFix: (error) => unawaited(widget.job.fix(error)),
            ),
          ),
        ),
      ),
    );
  }
}

class _Source extends StatelessWidget {
  const _Source({super.key, required this.files});

  final Map<String, String> files;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final names = files.keys.toList()..sort((a, b) => a == 'App.tsx' ? -1 : (b == 'App.tsx' ? 1 : a.compareTo(b)));
    const mono = TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.6);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(Gap.l),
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
      _ when s.web => (failed ? Icons.error_outline : Icons.language, s.title),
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

/// 浏览器开着时对话末尾的卡片：小的实时画面、网页标题和网址，点了打开面板。
class _BrowserCard extends StatefulWidget {
  const _BrowserCard({required this.web});

  final WebDevtool web;

  @override
  State<_BrowserCard> createState() => _BrowserCardState();
}

class _BrowserCardState extends State<_BrowserCard> {
  int? _texture;

  @override
  void initState() {
    super.initState();
    _watch(widget.web);
  }

  @override
  void didUpdateWidget(_BrowserCard old) {
    super.didUpdateWidget(old);
    if (old.web == widget.web) return;
    _texture = null;
    unawaited(old.web.live(false));
    _watch(widget.web);
  }

  @override
  void dispose() {
    unawaited(widget.web.live(false));
    super.dispose();
  }

  void _watch(WebDevtool web) {
    unawaited(
      web.live(true).then((id) {
        if (mounted && identical(web, widget.web)) setState(() => _texture = id);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final at = widget.web.at;
    final url = at == null ? null : Uri.tryParse(at.url);
    final host = url?.host ?? at?.url ?? '';
    final title = at == null || at.title.trim().isEmpty ? host : at.title.trim();
    final screen = MediaQuery.sizeOf(context);
    return Material(
      color: c.surface,
      shape: rucShape(Radii.inner + 4),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openWebPanel(context, widget.web),
        child: Padding(
          padding: const EdgeInsets.all(Gap.s),
          child: Row(
            spacing: Gap.m,
            children: [
              Container(
                width: 72,
                height: 96,
                clipBehavior: Clip.antiAlias,
                decoration: ShapeDecoration(
                  color: c.background,
                  shape: rucShape(Radii.inner).copyWith(side: BorderSide(color: c.border)),
                ),
                child: switch (_texture) {
                  final id? => FittedBox(
                    fit: BoxFit.fitWidth,
                    alignment: Alignment.topCenter,
                    clipBehavior: Clip.hardEdge,
                    child: SizedBox(width: screen.width, height: screen.height, child: Texture(textureId: id)),
                  ),
                  null => null,
                },
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: Gap.xs,
                  children: [
                    Text(title.isEmpty ? '浏览器' : title, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                    Text(
                      host.isEmpty ? '正在使用浏览器' : '正在使用浏览器 · $host',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.rowMeta.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 18, color: c.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// 打开网页面板：浏览器挪到这一页上，用户自己点、自己填（登录、验证码）。开着时模型的
/// 浏览器命令先等着。
Future<void> openWebPanel(BuildContext context, WebDevtool web) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _WebPanelPage(web: web)));

class _WebPanelPage extends StatefulWidget {
  const _WebPanelPage({required this.web});

  final WebDevtool web;

  @override
  State<_WebPanelPage> createState() => _WebPanelPageState();
}

class _WebPanelPageState extends State<_WebPanelPage> {
  bool _left = false;

  @override
  void initState() {
    super.initState();
    widget.web
      ..openPanel()
      ..addListener(_changed);
  }

  void _changed() {
    // 浏览器关了（这一轮做完了）：面板没东西可看，退出去。
    if (!widget.web.isOpen && !_left) {
      _left = true;
      Navigator.of(context).maybePop();
      return;
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.web
      ..removeListener(_changed)
      ..closePanel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final url = widget.web.at?.url;
    final host = url == null ? '' : (Uri.tryParse(url)?.host ?? url);
    return Scaffold(
      backgroundColor: c.background,
      body: RucSystemBars(
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.s, Gap.s),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(host, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                    ),
                    TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('收起')),
                  ],
                ),
              ),
              if (widget.web.isOpen)
                Expanded(
                  child: AndroidView(
                    viewType: webPanelViewType,
                    gestureRecognizers: {Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new)},
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionChip extends StatelessWidget {
  const _OptionChip({required this.label, required this.onTap, this.outlined = false, this.muted = false});

  final String label;
  final VoidCallback onTap;
  final bool outlined;

  /// 放在白色卡片上：用浅灰底。
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return RucPressScale(
      child: Material(
        color: outlined ? Colors.transparent : (muted ? c.surfaceMuted : c.surface),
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

/// 对话里的版本卡：图标、第几版、改了什么，点了在预览里看这一版。
class _VersionCard extends StatelessWidget {
  const _VersionCard({required this.job, required this.number, required this.note, required this.onTap});

  final BuildJob job;
  final int number;
  final String note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return RucPressScale(
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.control),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.m + 2, vertical: Gap.m),
            child: Row(
              spacing: Gap.m,
              children: [
                MiniAppIcon(id: job.iconId, icon: job.iconName, size: 36),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      Text('第 $number 版', style: t.rowTitle.copyWith(fontWeight: FontWeight.w600)),
                      if (note.isNotEmpty)
                        Text(plainAnswer(note), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowMeta),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 20, color: c.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 在预览上回答模型的问题：浮在输入条上方。
class _AskCard extends StatelessWidget {
  const _AskCard({required this.asked, required this.onPick, required this.onOther, this.onWeb});

  final BuildAsked asked;
  final ValueChanged<String> onPick;
  final VoidCallback onOther;

  /// 浏览器开着：点了打开网页面板（比如让用户自己登录）。
  final VoidCallback? onWeb;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: c.surface,
          shape: rucShape(Radii.card),
          shadows: const [BoxShadow(color: Color(0x14000000), blurRadius: 16, offset: Offset(0, 4))],
        ),
        child: Padding(
          padding: const EdgeInsets.all(Gap.l),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Gap.m,
            children: [
              Text(asked.question, style: t.rowTitle),
              Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  for (final o in asked.options) _OptionChip(label: o, muted: true, onTap: () => onPick(o)),
                  _OptionChip(label: '其他', outlined: true, onTap: onOther),
                  if (onWeb case final open?) _OptionChip(label: '打开网页', outlined: true, onTap: open),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 网页上、或预览里应用可能改东西的一步，自动核对没放行，等用户确认：两页都浮在输入条上方。
class _WebConfirmCard extends StatelessWidget {
  const _WebConfirmCard({required this.confirm, this.onWeb});

  final WebConfirm confirm;
  final VoidCallback? onWeb;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final a = confirm.action;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: c.surface,
          shape: rucShape(Radii.card),
          shadows: const [BoxShadow(color: Color(0x14000000), blurRadius: 16, offset: Offset(0, 4))],
        ),
        child: Padding(
          padding: const EdgeInsets.all(Gap.l),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Gap.m,
            children: [
              Text(a.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.rowTitle),
              if (a.details.isNotEmpty)
                Text(
                  a.details.join('\n'),
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: t.rowMeta.copyWith(height: 1.5),
                ),
              Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  _OptionChip(label: a.verb, muted: true, onTap: () => confirm.answer(true)),
                  _OptionChip(label: '暂不${a.verb}', muted: true, onTap: () => confirm.answer(false)),
                  if (onWeb case final open? when a.web) _OptionChip(label: '打开网页', outlined: true, onTap: open),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 预览上、没有待办时：模型此刻在做的那一步。
class _WorkingLine extends StatelessWidget {
  const _WorkingLine({required this.job});

  final BuildJob job;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final step = job.items.whereType<BuildStep>().lastOrNull;
    final text = step == null || step.result != null ? '制作中' : step.title;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l + Gap.s, Gap.xs, Gap.l, Gap.s),
      child: RucShimmerText(text, style: t.rowMeta, base: c.textTertiary, highlight: c.textPrimary),
    );
  }
}

/// 输入条上方的待办：一行写正在做的那步与进度，点开看全部。
class _TodoStrip extends StatelessWidget {
  const _TodoStrip({required this.todos, required this.open, required this.onTap});

  final List<WorkStep> todos;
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

/// 添加前列出应用要用的权限、对 App 的改动，请用户确认。
Future<bool?> confirmInstall(BuildContext context, InstallPlan plan, {required String name}) => showRucSheet<bool>(
  context: context,
  builder: (sheet) => _InstallSheet(plan: plan, name: name),
);

class _InstallSheet extends StatelessWidget {
  const _InstallSheet({required this.plan, required this.name});

  final InstallPlan plan;
  final String name;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final declared = plan.permissions;
    final app = MiniAppManifest(
      id: plan.appJson['id'] as String? ?? '',
      name: name,
      icon: Icons.widgets_outlined,
      scopes: declared.granted,
      api: declared.api,
      purposes: declared.purposes,
    );
    // 用到时会问的，与不问、添加了就能做的，分开列。
    final asked = [for (final n in appNeeds(app, plan.declared)) if (n.declared) n.need];
    final lines = scopeLines(declared.scopes);
    final background = backgroundLines(plan.declared);
    final changes = changeLines(plan.declared);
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
        if (changes.isNotEmpty)
          RucSheetGroup(
            label: '对 RUCGo 的改动',
            children: [for (final (icon, label) in changes) RucSheetOption(icon: icon, label: label)],
          ),
        if (asked.isNotEmpty)
          RucSheetGroup(
            label: '使用时询问',
            children: [
              for (final need in asked) RucSheetOption(icon: permissionIcon(need.permission), label: permissionName(need)),
            ],
          ),
        if (lines.isNotEmpty)
          RucSheetGroup(
            label: '其他',
            children: [for (final (icon, label) in lines) RucSheetOption(icon: icon, label: label)],
          ),
        if (background.isNotEmpty)
          RucSheetGroup(
            label: '后台',
            children: [for (final (icon, label) in background) RucSheetOption(icon: icon, label: label)],
          ),
      ],
    );
  }
}
