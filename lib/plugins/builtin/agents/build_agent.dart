/// 做应用。另有自己的制作页，看预览与过程。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agents.dart';
import '../../../agent/tool.dart' show ToolUnavailable;
import '../../../miniapp/apps.dart' show MiniAppManifest;
import '../../../miniapp/builder/app_build_card.dart' show buildLook;
import '../../../miniapp/builder/build_job.dart';
import '../../../miniapp/user_apps.dart';
import '../../../state/agents.dart';
import '../../../ui/assistant/child_looks.dart';
import '../../kernel.dart';

const _use = '制作或修改安装在 RUCGo 中的小应用。用户需要反复使用的工具（如记账、余额提醒、按自己的规则计算），'
    '或要改 App 的页面（如在课表上加标记）时使用。';

class BuildAgentPlugin extends Plugin {
  BuildAgentPlugin(this._ref);

  final Ref _ref;

  @override
  String get id => 'remi.agent.build';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..contribute(
      agentTypes,
      (_) => [AgentType(id: buildKind, use: _use, find: _find, active: _active, prepare: _prepare, run: _run)],
    )
    ..contribute(childLooks, (_) => const [buildLook]);

  BuildJobs get _jobs => _ref.read(buildJobsProvider);

  /// 要求里写明了 /apps 下的哪个应用，就在它的项目里改；没有写、或写了几个的，做一个新的。
  Future<String> _prepare(AgentRequest request) async {
    final app = _named(request.prompt);
    if (app?.project case final project?) {
      final job = await _jobs.open(project);
      if (job.running) {
        final agent = await _ref.read(agentsProvider).latest(buildKind, project);
        throw ToolUnavailable(
          agent != null && agent.reports
              ? '「${app!.name}」正在修改，用 message_agent 把要求发给 ${agent.id}'
              : '「${app!.name}」正在制作中，请用户打开制作页接着说',
        );
      }
      return project;
    }
    return (await _jobs.create(hint: request.name.replaceFirst(RegExp('^(制作|做)(一个)?'), ''))).projectName;
  }

  static MiniAppManifest? _named(String prompt) {
    final ids = {for (final m in RegExp(r'/?apps/([\w-]+)').allMatches(prompt)) m[1]!};
    final apps = [for (final id in ids) if (UserApps.byId(id) case final app? when app.project != null) app];
    return apps.length == 1 ? apps.single : null;
  }

  void _run(AgentRecord record, AgentRequest request) => unawaited(() async {
    final job = await _jobs.open(record.subject);
    job.begin(record);
    await job.send(request.prompt, words: request.words);
  }());

  Future<RunningAgent?> _find(String id) async {
    // 不认识的编号不去建一个空项目出来。
    if (_jobs.find(id) == null && !await UserApps.hasProject(id)) return null;
    return _jobs.open(id);
  }

  Iterable<RunningAgent> _active() => _jobs.all.where((job) => job.running || job.question != null);
}
