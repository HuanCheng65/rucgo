/// 最简的制作页（调试页入口）：跟写应用的模型说要什么，看它列步骤、调工具、交付，交付后预览。
///
/// 正式的制作页（上半实时预览、下半对话、添加时的权限单）在第三步按原型 v6 做；这一页只为
/// 在手机上用真模型把整个过程跑通。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../state/assistant.dart';
import '../../state/capabilities.dart';
import '../app_view.dart';
import '../studio/project.dart';
import '../studio/sandbox.dart';
import 'builder.dart';
import 'session.dart';
import 'tools.dart';

class BuildPage extends ConsumerStatefulWidget {
  const BuildPage({super.key});

  @override
  ConsumerState<BuildPage> createState() => _BuildPageState();
}

sealed class _Item {}

class _Said extends _Item {
  _Said(this.text);
  final String text;
}

class _Reply extends _Item {
  final text = StringBuffer();
}

class _Step extends _Item {
  _Step(this.id, this.title);
  final String id;
  final String title;
  BuildToolResult? result;
  bool open = false;
}

class _Note extends _Item {
  _Note(this.text, {this.error = false});
  final String text;
  final bool error;
}

class _BuildPageState extends ConsumerState<BuildPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _items = <_Item>[];
  AppBuilder? _builder;
  AppProject? _project;
  List<BuildTodo> _todos = const [];
  BuildAsked? _asked;
  Completer<void>? _stop;
  int? _version;
  String? _status;
  final _clock = Stopwatch();

  bool get _running => _stop != null;

  @override
  void dispose() {
    _stop?.complete();
    _builder?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _ensure() async {
    if (_builder != null) return;
    setState(() => _status = '正在准备');
    final config = await ref.read(assistantConfigProvider.future);
    if (config.llm.apiKey.trim().isEmpty) throw StateError('请先在 Remi 设置里填写模型服务的 API Key');
    final root = await getApplicationSupportDirectory();
    final project = _project = AppProject(
      Directory('${root.path}/builder/draft-${DateTime.now().millisecondsSinceEpoch}'),
    );
    _builder = await AppBuilder.open(
      assets: rootBundle,
      project: project,
      registry: ref.read(capabilityRegistryProvider),
      model: ref.read(chatModelFactoryProvider)(config.llm),
      appId: 'draft',
    );
    setState(() => _status = '模型 ${config.llm.model}');
  }

  Future<void> _send(String text) async {
    text = text.trim();
    if (text.isEmpty || _running) return;
    _input.clear();
    final first = _builder == null;
    setState(() {
      _items.add(_Said(text));
      _asked = null;
      _stop = Completer<void>();
    });
    _toEnd();
    try {
      await _ensure();
      final message = first ? AppBuilder.opening(text, await _project!.draft()) : text;
      _clock
        ..reset()
        ..start();
      _Reply? reply;
      await for (final e in _builder!.session.send(message, cancelled: _stop!.future)) {
        if (!mounted) return;
        setState(() {
          switch (e) {
            case BuildText(:final text):
              if (reply == null) _items.add(reply = _Reply());
              reply!.text.write(text);
            case BuildThinking():
              break;
            case BuildStepStarted(:final id, :final title):
              reply = null;
              _items.add(_Step(id, title));
            case BuildStepFinished(:final id, :final result):
              _items.whereType<_Step>().lastWhere((s) => s.id == id).result = result;
            case BuildTodos(:final items):
              _todos = items;
            case BuildAsked():
              _asked = e;
            case BuildDelivered(:final version, :final summary):
              _version = version;
              _items.add(_Note('第 $version 版：$summary'));
            case BuildIdle(:final error, :final stopped):
              if (error != null) _items.add(_Note(error, error: true));
              if (stopped) _items.add(_Note('已停止'));
          }
        });
        _toEnd();
      }
      _clock.stop();
      if (mounted) setState(() => _status = '${_status?.split('，').first}，本轮 ${_clock.elapsed.inSeconds} 秒');
    } catch (e) {
      if (mounted) setState(() => _items.add(_Note('$e', error: true)));
    } finally {
      if (mounted) setState(() => _stop = null);
    }
  }

  Future<void> _preview() async {
    final b = _builder;
    if (b == null) return;
    final r = await b.workspace.studio.compile();
    if (!mounted) return;
    if (r['ok'] != true) {
      ScaffoldMessenger.of(context).showRucSnackBar('编译失败');
      return;
    }
    final sandbox = StudioSandbox(ref.read(capabilityRegistryProvider), appId: 'draft');
    final runtime = await rootBundle.loadString('assets/miniapp/runtime.js');
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MiniAppView(runtime: runtime, bundle: r['code']! as String, capabilities: sandbox.call),
      ),
    );
  }

  void _toEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    const mono = TextStyle(fontSize: 12, fontFamily: 'monospace', height: 1.4);
    return Scaffold(
      body: RucPage(
        title: '写应用',
        controller: _scroll,
        actions: [
          if (_running) RucBarAction(icon: Icons.stop, tooltip: '停止', onPressed: () => _stop?.complete()),
          if (_version != null) RucBarAction(icon: Icons.play_arrow, tooltip: '预览', onPressed: _preview),
        ],
        padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_asked case final asked?) ...[
                Text(asked.question, style: t.rowTitle),
                const SizedBox(height: Gap.s),
                Wrap(
                  spacing: Gap.s,
                  runSpacing: Gap.s,
                  children: [
                    for (final o in asked.options) RucChip(label: o, selected: false, onPressed: () => _send(o)),
                  ],
                ),
                const SizedBox(height: Gap.s),
              ],
              TextField(
                controller: _input,
                enabled: !_running,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                decoration: InputDecoration(hintText: _builder == null ? '想要一个什么样的应用' : '继续说', isDense: true),
                onSubmitted: _send,
              ),
            ],
          ),
        ),
        children: [
          if (_status case final s?) Text(s, style: t.rowMeta),
          if (_todos.isNotEmpty) ...[
            const SizedBox(height: Gap.m),
            Container(
              padding: const EdgeInsets.all(Gap.l),
              decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(Radii.card)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: Gap.s,
                children: [
                  for (final todo in _todos)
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
                          color: todo.done || todo.active ? c.brand : c.textTertiary,
                        ),
                        Expanded(
                          child: Text(
                            todo.text,
                            style: t.rowTitle.copyWith(color: todo.done ? c.textSecondary : c.textPrimary),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: Gap.m),
          for (final item in _items) ...[
            switch (item) {
              _Said(:final text) => Align(
                alignment: Alignment.centerRight,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.s),
                  decoration: BoxDecoration(color: c.surfaceMuted, borderRadius: BorderRadius.circular(Radii.card)),
                  child: Text(text, style: t.rowTitle),
                ),
              ),
              _Reply(:final text) => Text(text.toString(), style: t.rowTitle),
              _Note(:final text, :final error) => Text(
                text,
                style: t.rowTitle.copyWith(color: error ? c.warning : c.brand),
              ),
              final _Step s => InkWell(
                onTap: s.result == null ? null : () => setState(() => s.open = !s.open),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      spacing: Gap.s,
                      children: [
                        Icon(
                          switch (s.result) {
                            null => Icons.more_horiz,
                            final r when r.ok => Icons.check,
                            _ => Icons.error_outline,
                          },
                          size: 16,
                          color: s.result?.ok == false ? c.warning : c.textSecondary,
                        ),
                        Expanded(child: Text(s.title, style: t.rowMeta)),
                      ],
                    ),
                    if (s.open && s.result != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 24, top: Gap.xs),
                        child: SelectableText(s.result!.text.trimRight(), style: mono),
                      ),
                  ],
                ),
              ),
            },
            const SizedBox(height: Gap.s),
          ],
        ],
      ),
    );
  }
}
