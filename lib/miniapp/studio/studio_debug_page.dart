/// 调试页里的「写应用环境」：手动敲写应用的模型会用到的命令，看手机上的速度与输出。
///
/// 项目是取快递源码的一份副本（存在本机，改了会留着，可以重置）。能力按写应用时的规则：
/// 只读的真调，会改东西的拦下。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../state/capabilities.dart';
import '../../workspace/workspace.dart';
import 'project.dart';
import 'sandbox.dart';
import 'studio.dart';
import 'types.dart';

class StudioDebugPage extends ConsumerStatefulWidget {
  const StudioDebugPage({super.key});

  @override
  ConsumerState<StudioDebugPage> createState() => _StudioDebugPageState();
}

class _Entry {
  _Entry(this.command);

  final String command;
  String output = '';
  int? exitCode;
  int? ms;
}

class _StudioDebugPageState extends ConsumerState<StudioDebugPage> {
  static const _quick = ['ls', 'rucgo check', 'rucgo test', 'head -n 40 App.tsx', 'grep -n stored App.tsx', 'ls /sdk /docs'];

  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _entries = <_Entry>[];
  MiniStudio? _studio;
  AppProject? _project;
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void dispose() {
    _studio?.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<Map<String, String>> _asset(String path) async =>
      (jsonDecode(await rootBundle.loadString(path)) as Map<String, Object?>).cast<String, String>();

  Future<void> _open({bool reset = false}) async {
    setState(() {
      _busy = true;
      _status = '正在启动';
    });
    _studio?.dispose();
    final root = await getApplicationSupportDirectory();
    final project = _project = AppProject(Directory('${root.path}/studio/demo'));
    if (reset && await project.dir.exists()) await project.dir.delete(recursive: true);
    if ((await project.draft()).isEmpty) {
      for (final MapEntry(:key, :value) in (await _asset('assets/miniapp/studio-demo.json')).entries) {
        await project.write(key, value);
      }
    }
    final sw = Stopwatch()..start();
    try {
      _studio = await MiniStudio.start(
        shell: await rootBundle.loadString('assets/miniapp/shell.js'),
        runtime: await rootBundle.loadString('assets/miniapp/runtime.js'),
        sandbox: StudioSandbox(ref.read(capabilityRegistryProvider), appId: 'studio-demo'),
        app: DirMount('/app', await project.draftPath(), limits: AppProject.limits),
        sdk: await _asset('assets/miniapp/sdk.json'),
        uiProps: await rootBundle.loadString('assets/miniapp/ui-props.json'),
      );
      _status = '已启动，用时 ${sw.elapsedMilliseconds} ms';
    } catch (e) {
      _status = '启动失败：$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _run(String command) async {
    final studio = _studio;
    if (studio == null || command.trim().isEmpty || _busy) return;
    final entry = _Entry(command);
    setState(() {
      _busy = true;
      _entries.add(entry);
    });
    _input.clear();
    final sw = Stopwatch()..start();
    try {
      final r = await studio.exec(command);
      entry
        ..output = r.text
        ..exitCode = r.exitCode;
    } catch (e) {
      entry
        ..output = '$e'
        ..exitCode = -1;
    }
    entry.ms = sw.elapsedMilliseconds;
    if (!mounted) return;
    setState(() => _busy = false);
    _toEnd();
  }

  Future<void> _typeCheck() async {
    if (_busy) return;
    final entry = _Entry('类型检查（tsc，连跑两次）');
    setState(() {
      _busy = true;
      _entries.add(entry);
    });
    final sw = Stopwatch()..start();
    try {
      final r = await typeCheck(
        tsc: await rootBundle.loadString('assets/miniapp/tsc/tsc.js'),
        libs: await rootBundle.loadString('assets/miniapp/tsc/libs.json'),
        project: await _project!.draft(),
        sdk: await _asset('assets/miniapp/sdk.json'),
        rounds: 2,
      );
      entry
        ..output = [
          '加载 ${r.loadMs} ms，检查 ${r.checkMs.map((x) => '$x ms').join('、')}',
          if (r.error != null) '出错：${r.error}',
          if (r.error == null) r.problems.isEmpty ? '没有类型错误' : r.problems.join('\n'),
        ].join('\n')
        ..exitCode = r.error == null && r.problems.isEmpty ? 0 : 1;
    } catch (e) {
      entry
        ..output = '$e'
        ..exitCode = -1;
    }
    entry.ms = sw.elapsedMilliseconds;
    if (!mounted) return;
    setState(() => _busy = false);
    _toEnd();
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
        title: '写应用环境',
        controller: _scroll,
        actions: [
          RucBarAction(icon: Icons.spellcheck, tooltip: '类型检查', onPressed: _busy ? null : _typeCheck),
          RucBarAction(icon: Icons.restart_alt, tooltip: '重置项目', onPressed: _busy ? null : () => _open(reset: true)),
        ],
        padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: Gap.s,
                  children: [
                    for (final q in _quick) RucChip(label: q, selected: false, onPressed: () => _run(q)),
                  ],
                ),
              ),
              const SizedBox(height: Gap.s),
              TextField(
                controller: _input,
                enabled: _studio != null,
                style: mono,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.send,
                decoration: const InputDecoration(hintText: '输入命令', isDense: true),
                onSubmitted: _run,
              ),
            ],
          ),
        ),
        children: [
          if (_status case final String s) Text(s, style: t.rowMeta),
          const SizedBox(height: Gap.m),
          for (final e in _entries) ...[
            Text('\$ ${e.command}', style: mono.copyWith(color: c.brand, fontWeight: FontWeight.w600)),
            if (e.ms != null) ...[
              SelectableText(e.output.trim().isEmpty ? '（没有输出）' : e.output.trimRight(), style: mono),
              Text(
                '${e.exitCode == 0 ? '完成' : '退出码 ${e.exitCode}'}，${e.ms} ms',
                style: t.rowMeta.copyWith(color: e.exitCode == 0 ? c.textSecondary : c.warning),
              ),
            ] else
              Text('运行中', style: t.rowMeta),
            const SizedBox(height: Gap.l),
          ],
        ],
      ),
    );
  }
}
