/// Remi 办理之前的授权：四种办理方式、始终允许、核对模型，连同设置里的「办理方式」一页。
///
/// 判断写在 `agent/authorize_layers.dart`。想更严就由另一个 App 自带的插件在外面包一层
/// [agentAuthorize]；整个换掉就停用这个、另提供一份。用户装的应用不能改它。没有任何插件提供
/// 时，每一步都交给用户确认（见 `ToolBox`）。
library;

import '../../agent/agent_run.dart';
import '../../agent/authorization.dart';
import '../../agent/authorize_layers.dart';
import '../../ui/assistant/authorization_page.dart' show authorizationSettings;
import '../../ui/settings/plugin_settings.dart' show remiAuthorizationPages;
import '../kernel.dart';

class AuthorizePlugin extends Plugin {
  AuthorizePlugin({this.modes = authModes});

  /// 每种办理方式的一组层，从外到里。
  final Map<AuthMode, List<AuthLayer>> modes;

  @override
  String get id => 'builtin.authorize';

  @override
  Trust get trust => Trust.builtin;

  /// 跟着对话走的计数。插件只有一份，对话有好几段。
  final _states = Expando<AuthState>();

  @override
  void setup(PluginScope scope) {
    scope
      ..provide(agentAuthorize, decide)
      ..contribute(remiAuthorizationPages, (_) => const [authorizationSettings]);
  }

  /// 同一轮里几个写操作并行执行时，判断一个一个来：核对记录只追加，没通过的计数要有先后。
  Future<Verdict> decide(AuthorizeRequest r) {
    final state = _states[r.session] ??= AuthState(r.session);
    final result = state.tail.then((_) => _decide(r, state));
    state.tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Verdict> _decide(AuthorizeRequest r, AuthState state) async {
    final session = r.session;
    final settings = await session.store.read();
    final call = AuthCall(
      session: session,
      state: state,
      settings: settings,
      tool: r.tool,
      consequence: r.consequence,
      step: r.step,
    );
    final verdict = await runLayers(modes[settings.mode] ?? modes[AuthMode.ask]!, call);
    // 只读这类本来就不拦的不记。
    if (r.consequence.needsConfirm || verdict is! Allowed) _log(call, verdict);
    return verdict;
  }

  static void _log(AuthCall c, Verdict verdict) => c.session.log?.record(
    AuthLogEntry(
      at: c.session.now(),
      tool: c.tool,
      intent: c.step.intent,
      mode: c.settings.mode,
      verdict: switch (verdict) {
        Allowed() => 'allowed',
        Denied() => 'denied',
        ToCard(:final reason) => 'card:${reason.name}',
        Refused() => 'refused',
      },
      model: c.model,
      reason: switch (verdict) {
        Denied(:final reason) => reason,
        ToCard(:final detail) => detail,
        _ => null,
      },
      fix: c.fix,
      ruleHit: verdict is Allowed && verdict.byRule,
    ),
  );
}
