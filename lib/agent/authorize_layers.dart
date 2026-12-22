/// 授权怎么判断：一层包一层。每一层要么当场给结论，要么交给里面一层；最里面一律交给用户
/// 确认，所以少了哪一层都不会变成放行。
///
/// 每种办理方式（[AuthMode]）是一组层，见 [authModes]，层可以共用。确定没有危险的在外面几层
/// 就放行了，不问核对模型。装它的插件见 `plugins/builtin/authorize_plugin.dart`。
library;

import 'authorization.dart';
import 'intent_check.dart';

/// 一层。[next] 是里面一层的结论。
typedef AuthLayer = Future<Verdict> Function(AuthCall call, Future<Verdict> Function() next);

/// 正在判断的一步。
class AuthCall {
  AuthCall({
    required this.session,
    required this.state,
    required this.settings,
    required this.tool,
    required this.consequence,
    required this.step,
  });

  final AuthSession session;
  final AuthState state;

  /// 每次判断时现取：用户在对话中途改了办理方式，下一步就按新的。
  final AuthSettings settings;
  final String tool;
  final Consequence consequence;
  final WriteStep step;

  /// 问了核对模型时它的名字与改法，记调试日志用。
  String? model;
  String? fix;
}

/// 一段对话里判断过的：没通过的次数，正在判断的排队。换新对话时换一个。
class AuthState {
  AuthState(AuthSession session)
    : checker = IntentChecker(
        connect: session.connect,
        defaultModel: session.defaultModel,
        record: session.record,
        scene: session.scene,
      );

  final IntentChecker checker;

  /// 连续、累计没通过几次。
  int streak = 0;
  int total = 0;

  /// 没通过过的那几步（按 [WriteStep.intent] 认）与当时核对记录追加到了第几条：之后用户没再
  /// 说话、助手原样再要，就交给用户确认；用户又说了话（回答了 ask_user），重新核对。
  final denied = <String, int>{};

  Future<void> tail = Future.value();
}

/// 核对连续没通过几次就停下这一轮、做成卡片。
const authStreakLimit = 3;

/// 一段对话里累计没通过几次就不再核对，之后的一律做成卡片。
const authTotalLimit = 20;

/// 按 [layers] 从外到里判断。
Future<Verdict> runLayers(List<AuthLayer> layers, AuthCall call) {
  Future<Verdict> at(int i) =>
      i == layers.length ? Future.value(const ToCard(CardReason.mode)) : layers[i](call, () => at(i + 1));
  return at(0);
}

/// 各种方式都有的外面几层。
const _common = [harmless, neverDone, mustBeSeen, pressedByUser];

/// 四种办理方式。
const Map<AuthMode, List<AuthLayer>> authModes = {
  AuthMode.ask: [..._common, alwaysAllowed],
  AuthMode.reversible: [..._common, alwaysAllowed, undoable],
  AuthMode.auto: [..._common, alwaysAllowed, givenUp, checkedByModel],
  AuthMode.all: [..._common, everything],
};

/// 只读、只改本机、只起草：放行。
Future<Verdict> harmless(AuthCall c, Future<Verdict> Function() next) async => switch (c.consequence) {
  Consequence.read || Consequence.local || Consequence.draft => const Allowed(),
  _ => await next(),
};

/// 付款、改密码、绑卡：不办。
Future<Verdict> neverDone(AuthCall c, Future<Verdict> Function() next) async =>
    c.consequence == Consequence.forbidden ? const Refused() : await next();

/// 这一步本身要用户看过（见 [WriteStep.needsUser]）。
Future<Verdict> mustBeSeen(AuthCall c, Future<Verdict> Function() next) async =>
    c.step.needsUser ? const ToCard(CardReason.needsUser) : await next();

/// 用户刚按「办理」确认过的那一步：一字不差的放行，同一个工具却变了的再交给用户。比的是代码
/// 写的那句，不交给模型判断。只管一次。
Future<Verdict> pressedByUser(AuthCall c, Future<Verdict> Function() next) async {
  final confirmed = c.session.confirmed;
  if (confirmed == null || confirmed.tool != c.tool) return next();
  c.session.clearConfirmed();
  return confirmed.intent == c.step.intent
      ? const Allowed(confirmed: true)
      : ToCard(CardReason.changed, detail: confirmed.intent);
}

/// 命中「始终允许」。
Future<Verdict> alwaysAllowed(AuthCall c, Future<Verdict> Function() next) async =>
    c.settings.allows(c.step.scope) ? const Allowed(byRule: true) : await next();

/// 能撤销的直接办。
Future<Verdict> undoable(AuthCall c, Future<Verdict> Function() next) async =>
    c.consequence == Consequence.reversible ? const Allowed() : await next();

/// 全部直接办。
Future<Verdict> everything(AuthCall c, Future<Verdict> Function() next) async => const Allowed();

/// 刚没通过的同一步原样再来，或没通过的次数到了上限：不再核对，交给用户。
Future<Verdict> givenUp(AuthCall c, Future<Verdict> Function() next) async {
  final s = c.state;
  if (s.denied[c.step.intent] == c.session.record.added) return const ToCard(CardReason.repeated);
  if (s.total >= authTotalLimit) return const ToCard(CardReason.limit);
  return next();
}

/// 问核对模型：用户的话授权了这一步没有。通过放行，没通过退回给助手，没核对成交给用户。
Future<Verdict> checkedByModel(AuthCall c, Future<Verdict> Function() next) async {
  final s = c.state;
  final outcome = await s.checker.check(c.step.intent, model: c.settings.checkModel);
  c.model = s.checker.modelName(c.settings.checkModel);
  switch (outcome) {
    case CheckPassed():
      s.streak = 0;
      return const Allowed(checked: true);
    case CheckError(:final error):
      return ToCard(CardReason.checkFailed, detail: '$error');
    case CheckFailed(:final reason, :final fix):
      s.streak++;
      s.total++;
      s.denied[c.step.intent] = c.session.record.added;
      c.fix = fix;
      if (s.streak >= authStreakLimit || s.total >= authTotalLimit) {
        s.streak = 0;
        return ToCard(CardReason.limit, detail: reason);
      }
      return Denied(reason: reason, fix: fix);
  }
}
