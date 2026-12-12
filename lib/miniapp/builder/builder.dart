/// 开一次制作：备好项目、命令环境、类型检查、说明文件与提示词，交回一个 [BuildSession]。
library;

import 'dart:convert';

import 'package:flutter/services.dart' show AssetBundle;

import '../../agent/llm_client.dart';
import '../../capabilities/capability.dart';
import '../../capabilities/registry.dart';
import '../studio/project.dart';
import '../studio/sandbox.dart';
import '../studio/studio.dart';
import '../studio/types.dart';
import 'session.dart';
import 'tools.dart';

class AppBuilder {
  AppBuilder._(this.session, this.workspace);

  final BuildSession session;
  final BuildWorkspace workspace;

  /// [project] 是这个应用的项目（新应用传一个空的）。[assets] 读 assets/miniapp 下的文件。
  static Future<AppBuilder> open({
    required AssetBundle assets,
    required AppProject project,
    required CapabilityRegistry registry,
    required ChatModel model,
    required String appId,
    int? window,
    bool withReasoning = true,
  }) async {
    final sdk = (jsonDecode(await assets.loadString('assets/miniapp/sdk.json')) as Map).cast<String, String>();
    final docs = {
      'sdk.md': await assets.loadString('assets/miniapp/sdk-index.md'),
      'capabilities.md': capabilityDocs(registry),
    };
    final types = await TypeChecker.start(
      tsc: await assets.loadString('assets/miniapp/tsc/tsc.js'),
      libs: await assets.loadString('assets/miniapp/tsc/libs.json'),
    );
    final draft = await project.draft();
    final studio = await MiniStudio.start(
      studio: await assets.loadString('assets/miniapp/studio.js'),
      runtime: await assets.loadString('assets/miniapp/runtime.js'),
      sandbox: StudioSandbox(registry, appId: appId),
      project: draft,
      sdk: sdk,
      docs: docs,
      types: types,
    );
    final ws = BuildWorkspace(project: project, studio: studio, sdk: sdk, docs: docs);
    final tools = BuildTools(ws, scopes: {for (final c in registry.all) c.scope})..sync(draft);
    final system = await assets.loadString('assets/miniapp/builder-prompt.md');
    return AppBuilder._(
      BuildSession(model: model, tools: tools, system: system, window: window, withReasoning: withReasoning),
      ws,
    );
  }

  /// 第一句话：用户的要求，附上项目现在有哪些文件（改已有应用时模型先知道从哪读起）。
  static String opening(String request, Map<String, String> draft) {
    final files = draft.keys.toList()..sort();
    final listing = files.isEmpty ? '/app 现在是空的，这是一个新应用。' : '/app 里现在有：${files.join('、')}。这是一个已有的应用，先读懂再改。';
    return '$request\n\n（$listing）';
  }

  void dispose() => workspace.studio.dispose();
}

/// /docs/capabilities.md：每个能力一行，名字、要声明的权限、后果。由能力表生成，与 App 里实际的一致。
String capabilityDocs(CapabilityRegistry registry) {
  String level(Consequence c) => switch (c) {
    Consequence.read => '只读',
    Consequence.local => '只改本机',
    Consequence.reversible => '改学校系统，可撤销，每次由用户确认',
    Consequence.irreversible => '撤不回或会送到别人那里，每次由用户确认',
    Consequence.forbidden => '不开放',
  };
  final list = registry.all.where((c) => c.consequence != Consequence.forbidden).toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  final scopes = {for (final c in list) c.scope}.toList()..sort();
  return [
    '# 能力目录',
    '',
    'SDK 里的函数背后就是这些能力。app.json 的 scopes 写用到的权限；没声明的调用会被拒（denied）。',
    '',
    '可用的权限：${scopes.join('、')}',
    '',
    for (final c in list) '- ${c.id}  权限 ${c.scope}  ${level(c.consequence)}  ${c.description}',
    '',
  ].join('\n');
}
