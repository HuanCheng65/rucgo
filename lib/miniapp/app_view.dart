/// 一个迷你应用的整页：起引擎、挂载、照界面树画，关页时关引擎。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../design/components.dart';
import '../design/page.dart';
import 'engine.dart';
import 'render.dart';

class MiniAppView extends StatefulWidget {
  const MiniAppView({
    super.key,
    required this.runtime,
    required this.bundle,
    required this.capabilities,
    this.title = '',
    this.onAskRemi,
    this.onLog,
    this.action,
    this.actions,
  });

  /// 从通知按钮打开时按钮的编号，挂载后交给应用。
  final String? action;

  /// 开着时又点了通知按钮。
  final Stream<String>? actions;

  /// assets/miniapp/runtime.js 的内容。
  final String runtime;

  /// 应用编译好的代码，定义全局的 App 组件。
  final String bundle;
  final CapabilityHandler capabilities;

  /// 挂载完成前、出错时顶栏用的标题。
  final String title;
  final void Function(String prompt, Object? context)? onAskRemi;
  final MiniLog? onLog;

  @override
  State<MiniAppView> createState() => _MiniAppViewState();
}

class _MiniAppViewState extends State<MiniAppView> {
  MiniAppHost? _host;
  late final _renderer = MiniRenderer(
    send: (id, [value]) => _host?.event(id, value),
    onAskRemi: widget.onAskRemi,
  );

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final host = await MiniAppHost.start(
      runtime: widget.runtime,
      bundle: widget.bundle,
      capabilities: widget.capabilities,
      onLog: widget.onLog,
    );
    if (!mounted) {
      host.dispose();
      return;
    }
    host.addListener(_changed);
    if (widget.action case final action?) host.action(action);
    _sub = widget.actions?.listen(host.action);
    setState(() => _host = host);
  }

  void _changed() => setState(() {});

  StreamSubscription<String>? _sub;

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _host
      ?..removeListener(_changed)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = _host;
    final root = host?.root;
    final error = host?.error;
    if (error != null) {
      return Scaffold(
        body: RucPage(
          title: widget.title,
          children: [
            RucMessage(icon: Icons.error_outline, text: '这个应用出错了', detail: error),
          ],
        ),
      );
    }
    if (root == null) {
      return Scaffold(body: RucPage(title: widget.title, children: [RucMessage.loading()]));
    }
    return Scaffold(body: _renderer.page(root));
  }
}
