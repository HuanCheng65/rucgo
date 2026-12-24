import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:python_probe/python_probe.dart';

import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../ui/settings/settings_widgets.dart';

/// 测速用，不进正式版：两种 Python 各从头跑一遍，看启动、读 Office 的时间与内存。
class PythonProbePage extends StatefulWidget {
  const PythonProbePage({super.key});

  @override
  State<PythonProbePage> createState() => _PythonProbePageState();
}

class _PythonProbePageState extends State<PythonProbePage> {
  /// 每种跑过的几次，第一次与之后的差别也要看。
  final _runs = <String, List<Map<String, String>>>{'原生 Python': [], 'Pyodide': []};
  Map<String, String>? _isolated;
  Map<String, String>? _sandbox;
  String? _running;

  Future<void> _run(String name, Future<Map<String, String>> Function() probe, void Function(Map<String, String>) keep) async {
    setState(() => _running = name);
    Map<String, String> got;
    try {
      got = await probe().timeout(const Duration(minutes: 8));
    } on Object catch (error) {
      got = {'error': '$error'};
    }
    if (!mounted) return;
    setState(() {
      keep(got);
      _running = null;
    });
  }

  /// Pyodide 放在看不见的网页里跑，文件都来自安装包。
  static Future<Map<String, String>> _pyodide() async {
    final started = DateTime.now().millisecondsSinceEpoch;
    final loaded = Completer<InAppWebViewController>();
    final view = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri('https://appassets.androidplatform.net/assets/python_probe/index.html')),
      initialSettings: InAppWebViewSettings(
        webViewAssetLoader: WebViewAssetLoader(pathHandlers: [AssetsPathHandler(path: '/assets/')]),
      ),
      onLoadStop: (controller, _) {
        if (!loaded.isCompleted) loaded.complete(controller);
      },
      onReceivedError: (_, request, error) {
        if (request.isForMainFrame == true && !loaded.isCompleted) loaded.completeError(StateError(error.description));
      },
    );
    await view.run();
    try {
      final result = await (await loaded.future).callAsyncJavaScript(
        functionBody: 'return await probe(started);',
        arguments: {'started': started},
      );
      if (result?.error case final error?) return {'error': error};
      return {for (final MapEntry(:key, :value) in (result!.value as Map).entries) '$key': '$value'};
    } finally {
      await view.dispose();
    }
  }

  static String _seconds(String? milliseconds) => '${(int.parse(milliseconds!) / 1000).toStringAsFixed(1)} 秒';

  static String _line(Map<String, String> run) => run['error'] ??
      '启动 ${_seconds(run['start'])}，第一次读 Office ${_seconds(run['read'])}，再读一次 ${_seconds(run['again'])}，'
          '内存 ${run['memory']} MB';

  static String _isolatedText(Map<String, String> got) => got['error'] ??
      '读 App 的文件：${got['files']}\n联网：${got['network']}\n装载 Python：${got['library']}\n读安装包里的资源：${got['assets']}';

  static String _sandboxText(Map<String, String> got) => [for (final MapEntry(:key, :value) in got.entries) '$key：$value'].join('\n');

  String get _report => [
        for (final MapEntry(:key, :value) in _runs.entries)
          for (final (i, run) in value.indexed) '$key 第 ${i + 1} 次：${_line(run)}',
        if (_isolated case final got?) '隔离进程\n${_isolatedText(got)}',
        if (_sandbox case final got?) '隔离进程里的 Python\n${_sandboxText(got)}',
      ].join('\n');

  @override
  Widget build(BuildContext context) => Scaffold(
        body: RucPage(
          title: 'Python 测速',
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            SettingsGroup(
              first: true,
              children: [
                for (final (name, probe) in [('原生 Python', probeNative), ('Pyodide', _pyodide)])
                  SettingsTile(
                    title: _running == name ? '$name 正在运行' : '测 $name',
                    subtitle: _runs[name]!.isEmpty
                        ? null
                        : [for (final (i, run) in _runs[name]!.indexed) '第 ${i + 1} 次：${_line(run)}'].join('\n'),
                    onTap: _running != null ? null : () => _run(name, probe, _runs[name]!.add),
                  ),
                SettingsTile(
                  title: _running == '隔离' ? '隔离进程正在运行' : '测隔离进程',
                  subtitle: _isolated == null ? null : _isolatedText(_isolated!),
                  onTap: _running != null ? null : () => _run('隔离', probeIsolated, (got) => _isolated = got),
                ),
                SettingsTile(
                  title: _running == '沙盒' ? '正在运行，约一分钟' : '在隔离进程里运行 Python',
                  subtitle: _sandbox == null ? null : _sandboxText(_sandbox!),
                  onTap: _running != null ? null : () => _run('沙盒', probeSandbox, (got) => _sandbox = got),
                ),
              ],
            ),
            SettingsGroup(
              children: [
                SettingsTile(
                  title: '复制结果',
                  onTap: _report.isEmpty
                      ? null
                      : () async {
                          final messenger = ScaffoldMessenger.of(context);
                          await Clipboard.setData(ClipboardData(text: _report));
                          messenger.showRucSnackBar('已复制');
                        },
                ),
              ],
            ),
          ],
        ),
      );
}
