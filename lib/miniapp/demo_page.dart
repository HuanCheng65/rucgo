/// 调试页里的「迷你应用组件目录」：用演示应用把组件目录 v1 全画一遍。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/components.dart';
import 'app_view.dart';

class MiniAppDemoPage extends StatelessWidget {
  const MiniAppDemoPage({super.key});

  static Future<(String, String)> _load() async => (
        await rootBundle.loadString('assets/miniapp/runtime.js'),
        await rootBundle.loadString('assets/miniapp/demo/catalog.js'),
      );

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: _load(),
        builder: (context, snap) => switch (snap.data) {
          (final runtime, final bundle) => MiniAppView(
              title: '组件目录',
              runtime: runtime,
              bundle: bundle,
              capabilities: (name, args) async => null,
              onAskRemi: (prompt, _) => ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text('问 Remi：$prompt'))),
            ),
          null => Scaffold(body: RucMessage.loading()),
        },
      );
}
