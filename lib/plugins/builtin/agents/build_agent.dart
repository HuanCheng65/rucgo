/// 做应用，作为主对话能交办的一种 Agent。另有自己的制作页，看预览与过程。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/children.dart';
import '../../../miniapp/builder/app_build_card.dart' show buildLook;
import '../../../miniapp/builder/build_job.dart';
import '../../../miniapp/user_apps.dart';
import '../../../ui/assistant/child_looks.dart';
import '../../kernel.dart';

class BuildAgentPlugin extends Plugin {
  BuildAgentPlugin(this._ref);

  final Ref _ref;

  @override
  String get id => 'remi.agent.build';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..contribute(agentKinds, (_) => [AgentKind(id: buildKind, label: '制作应用', find: _find, active: _active)])
    ..contribute(childLooks, (_) => const [buildLook]);

  Future<ChildAgent?> _find(String id) async {
    final jobs = _ref.read(buildJobsProvider);
    // 不认识的编号不去建一个空项目出来。
    if (jobs.find(id) == null && !await UserApps.hasProject(id)) return null;
    return jobs.open(id);
  }

  Iterable<ChildAgent> _active() =>
      _ref.read(buildJobsProvider).all.where((job) => job.running || job.question != null);
}
