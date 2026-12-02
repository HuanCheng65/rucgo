/// 授权关：助手每一步写操作在执行之前，由这里决定直接办理、退回给助手，还是做成待
/// 确认卡片。
///
/// 判断全部在代码里，不交给助手模型：工具声明后果（[Consequence]），用户在设置里选
/// 办理方式（[AuthMode]），卡片上勾过的「始终允许」记成规则（[AllowRule]）；自动模式
/// 下规则没覆盖的，交给只看用户原话的核对模型（见 `intent_check.dart`）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'intent_check.dart';
import 'results.dart';

/// 一步操作的后果，决定它要不要过授权关。
enum Consequence {
  /// 只读，以及只改本机的东西（记忆、问用户）。永远直接做。
  read,

  /// 只在这段对话里起草，不发到学校系统（填申请表）。直接做。
  draft,

  /// 会办理，但做完能撤销（预约：卡片上有「撤销」）。
  reversible,

  /// 撤不回，或会送到别人那里（提交申请、取消预约）。
  irreversible,

  /// 任何办理方式下都不做：付款与充值、修改密码、绑定银行卡。现有工具里没有这一类，
  /// 先在判断里留出来。
  forbidden,
}

/// 办理方式，照 Claude Code 的 Ask、Accept edits、Auto、bypass 四档。
enum AuthMode {
  /// 每次确认：所有写操作都做成待确认卡片。
  ask,

  /// 自动办理可撤销的操作：可撤销的直接办理，撤不回的做成卡片。
  reversible,

  /// 自动模式（默认）：先查规则，规则没覆盖的交给核对模型。
  auto,

  /// 全部直接办理：不核对。
  all,
}

/// 「始终允许」覆盖哪一类操作。界面按它查 l10n 写成「预约研讨室」「提交 在读证明」
/// 「报名讲座类活动」。
enum AllowAction { book, submit, joinActivity }

/// 一条「始终允许」规则的范围：哪个工具、哪一处或哪个事项。由代码从这一步的参数推出，
/// 不让模型写。
@immutable
class AllowScope {
  const AllowScope({required this.tool, required this.key, required this.action, required this.subject, this.place});

  /// 工具名，如 `space_book`。
  final String tool;

  /// 范围的标识，同一工具下唯一：空间是站点加楼加空间类型，申请是事项编号。
  final String key;

  final AllowAction action;

  /// 操作的对象：空间类型（研讨室）、事项名（在读证明）或活动类别（讲座）。
  final String subject;

  /// 空间所在的楼或站点，申请没有。
  final String? place;

  Map<String, Object?> toJson() =>
      {'tool': tool, 'key': key, 'action': action.name, 'subject': subject, 'place': ?place};

  factory AllowScope.fromJson(Map<String, dynamic> json) => AllowScope(
        tool: json['tool'] as String,
        key: json['key'] as String,
        action: AllowAction.values.byName(json['action'] as String),
        subject: json['subject'] as String,
        place: json['place'] as String?,
      );

  @override
  bool operator ==(Object other) => other is AllowScope && other.tool == tool && other.key == key;

  @override
  int get hashCode => Object.hash(tool, key);
}

/// 一条存在本机的「始终允许」规则。
@immutable
class AllowRule {
  const AllowRule({required this.scope, required this.added});

  final AllowScope scope;
  final DateTime added;

  bool covers(AllowScope other) => scope == other;

  Map<String, Object?> toJson() => {
        'tool': scope.tool,
        'key': scope.key,
        'action': scope.action.name,
        'subject': scope.subject,
        'place': ?scope.place,
        'added': added.toIso8601String(),
      };

  factory AllowRule.fromJson(Map<String, dynamic> json) => AllowRule(
        scope: AllowScope(
          tool: json['tool'] as String,
          key: json['key'] as String,
          action: AllowAction.values.byName(json['action'] as String),
          subject: json['subject'] as String,
          place: json['place'] as String?,
        ),
        added: DateTime.parse(json['added'] as String),
      );
}

/// 用户确认过的一个事项的须知与本人声明。原文变了（[digest] 对不上）要重新确认。
@immutable
class DeclarationRecord {
  const DeclarationRecord({required this.matterId, required this.matter, required this.digest, required this.added});

  final int matterId;

  /// 事项名，设置页列出来用。
  final String matter;

  /// 须知与声明原文的摘要，见 `HallFilling.declarationDigest`。
  final String digest;
  final DateTime added;

  Map<String, Object?> toJson() =>
      {'matter_id': matterId, 'matter': matter, 'digest': digest, 'added': added.toIso8601String()};

  factory DeclarationRecord.fromJson(Map<String, dynamic> json) => DeclarationRecord(
        matterId: json['matter_id'] as int,
        matter: json['matter'] as String,
        digest: json['digest'] as String,
        added: DateTime.parse(json['added'] as String),
      );
}

/// 授权设置：办理方式、始终允许的规则、核对模型，以及确认过的声明、提交过的事项。
/// 每次判断时现取，改了设置立刻生效。
@immutable
class AuthSettings {
  const AuthSettings({
    this.mode = AuthMode.auto,
    this.rules = const [],
    this.checkModel,
    this.declarations = const [],
    this.submitted = const {},
  });

  final AuthMode mode;
  final List<AllowRule> rules;

  /// 核对模型的名字；为空是「与助手相同」。
  final String? checkModel;

  /// 确认过的须知与声明。
  final List<DeclarationRecord> declarations;

  /// 用户通过助手提交过的事项。同一事项第一次提交一律先给预览卡，由用户按。
  final Set<int> submitted;

  bool allows(AllowScope? scope) => scope != null && rules.any((r) => r.covers(scope));

  bool declared(int matterId, String digest) => declarations.any((d) => d.matterId == matterId && d.digest == digest);
}

/// 授权设置存在哪。对话与工具经它读设置、记下卡片上的确认；测试里用 [MemoryAuthStore]。
abstract interface class AuthStore {
  Future<AuthSettings> read();

  /// 卡片上勾了「始终允许」、办成以后记一条。
  Future<void> addRule(AllowScope scope);

  /// 用户在确认卡上确认了一个事项的须知与声明。
  Future<void> declare(DeclarationRecord record);

  /// 用户通过助手提交了一个事项。
  Future<void> markSubmitted(int matterId);
}

class MemoryAuthStore implements AuthStore {
  MemoryAuthStore([this.settings = const AuthSettings()]);

  AuthSettings settings;

  @override
  Future<AuthSettings> read() async => settings;

  @override
  Future<void> addRule(AllowScope scope) async => settings = AuthSettings(
        mode: settings.mode,
        rules: [
          for (final r in settings.rules)
            if (!r.covers(scope)) r,
          AllowRule(scope: scope, added: DateTime.now()),
        ],
        checkModel: settings.checkModel,
        declarations: settings.declarations,
        submitted: settings.submitted,
      );

  @override
  Future<void> declare(DeclarationRecord record) async => settings = AuthSettings(
        mode: settings.mode,
        rules: settings.rules,
        checkModel: settings.checkModel,
        declarations: [
          for (final d in settings.declarations)
            if (d.matterId != record.matterId) d,
          record,
        ],
        submitted: settings.submitted,
      );

  @override
  Future<void> markSubmitted(int matterId) async => settings = AuthSettings(
        mode: settings.mode,
        rules: settings.rules,
        checkModel: settings.checkModel,
        declarations: settings.declarations,
        submitted: {...settings.submitted, matterId},
      );
}

// ---------------------------------------------------------------------------
// 一步写操作
// ---------------------------------------------------------------------------

/// 写操作工具查实参数的结果：不用办理（[NoAction]），或要办理的一步（[WriteStep]）。
sealed class Prepared {
  const Prepared();
}

/// 不用办理：参数不全、只是列出来、还要用户先做一件事。照常把结果交出去。
class NoAction extends Prepared {
  const NoAction(this.output);

  final ToolOutput output;
}

/// 一步已经查实了参数、只差执行的写操作。核对模型看到的、规则比对的、执行的、卡片上
/// 显示的都出自同一份查实的参数：核对过的就是要办的。
class WriteStep extends Prepared {
  WriteStep({
    required this.intent,
    required this.execute,
    required this.card,
    this.scope,
    this.needsUser = false,
    this.consequence,
  });

  /// 这一步的后果比工具声明的重时给出（访客预约遇上要审批的日子，交出去就到了审批人
  /// 那里，撤不回）。为空按工具声明的算。
  final Consequence? consequence;

  /// 这一步要做的事，由代码用真实数据写成的一句话，给核对模型看，也记进核对记录。
  /// 如「预约 明德楼 302，12月2日（周三）14:00-17:00，参与人 2023000001，用途：讨论」。
  final String intent;

  /// 直接办理，返回办理后的结果（结果卡显示已办理的状态）。
  final Future<ToolOutput> Function() execute;

  /// 做成待确认卡片，由用户在卡片上按了才办理。
  final ToolOutput Function(PendingConfirm pending) card;

  /// 「始终允许」能覆盖这一步时的范围；不提供始终允许（取消预约）为空。
  final AllowScope? scope;

  /// 这一步本身要用户在卡片上看过才能办：申请上有须知、本人声明或只提醒的问题，
  /// 按「提交申请」即确认它们。任何办理方式下都做成卡片。
  final bool needsUser;
}

/// 待确认卡片上的确认部分：「始终允许」勾选与「暂不办理」。卡片按下主按钮、办理成功
/// 后调 [confirmed]，勾了始终允许的由对话记下规则。
class PendingConfirm extends ChangeNotifier {
  PendingConfirm({required this.intent, this.scope});

  final String intent;

  /// 卡片上能勾的「始终允许」范围；为空不显示勾选行。
  final AllowScope? scope;

  /// 勾了「始终允许」。
  bool allow = false;

  /// 用户按了「暂不……」。
  bool declined = false;

  /// 由对话接上：办理成功后记下规则（勾了的话）、记进核对记录。
  void Function(PendingConfirm)? onConfirmed;

  /// 由对话接上：用户按了「暂不……」。
  void Function(PendingConfirm)? onDeclined;

  void toggleAllow() {
    allow = !allow;
    notifyListeners();
  }

  /// 卡片上的这一步办成了。
  void confirmed() => onConfirmed?.call(this);

  void decline() {
    if (declined) return;
    declined = true;
    notifyListeners();
    onDeclined?.call(this);
  }
}

// ---------------------------------------------------------------------------
// 判断
// ---------------------------------------------------------------------------

/// 授权关拦下一步时过程行上写的那一行。
enum AuthNoteKind {
  /// 核对没通过，退回给了助手。
  denied,

  /// 核对没完成（出错、超时、读不出结论），做成了卡片。
  checkFailed,

  /// 没通过的次数到了上限，做成了卡片。
  limit,

  /// 任何方式下都不办。
  refused,
}

@immutable
class AuthNote {
  const AuthNote(this.kind, {this.detail});

  final AuthNoteKind kind;

  /// 没通过的理由，或核对出的错。
  final String? detail;
}

/// 授权关的结论。
sealed class Verdict {
  const Verdict();
}

/// 放行：直接办理。[byRule] 是命中了始终允许，[checked] 是核对模型通过了。
class Allowed extends Verdict {
  const Allowed({this.byRule = false, this.checked = false, this.confirmed = false});

  final bool byRule;
  final bool checked;

  /// 用户在待确认卡上按「办理」确认过这一步。
  final bool confirmed;
}

/// 为什么做成了待确认卡片。
enum CardReason {
  /// 办理方式要求确认（每次确认，或可撤销档下撤不回的操作）。
  mode,

  /// 这一步本身要用户看过（见 [WriteStep.needsUser]）。
  needsUser,

  /// 核对没通过以后，助手原样再要这一步：用户确实要这样办，交给用户确认。
  repeated,

  /// 核对没完成（出错、超时、答复看不懂），按没通过处理。
  checkFailed,

  /// 这段对话里核对连续或累计没通过的次数到了上限。
  limit,

  /// 用户按「办理」确认的是同一个工具的另一步：重查后参数变了，再交给用户确认。
  changed,
}

/// 做成待确认卡片。[detail] 是要显示在过程行上的原因（核对出的错、没通过的理由），
/// 只在拦下时有。
class ToCard extends Verdict {
  const ToCard(this.reason, {this.detail});

  final CardReason reason;
  final String? detail;
}

/// 核对没通过：理由与改法退回给助手。
class Denied extends Verdict {
  const Denied({required this.reason, this.fix});

  final String reason;
  final String? fix;
}

/// 任何方式下都不办（[Consequence.forbidden]）。
class Refused extends Verdict {
  const Refused();
}

/// 核对的结果，由 [IntentChecker] 给出。
sealed class CheckOutcome {
  const CheckOutcome();
}

class CheckPassed extends CheckOutcome {
  const CheckPassed();
}

class CheckFailed extends CheckOutcome {
  const CheckFailed({required this.reason, this.fix});

  final String reason;
  final String? fix;
}

/// 核对没有完成：请求出错、超时、答复里读不出结论。按没通过处理（fail closed）。
class CheckError extends CheckOutcome {
  const CheckError(this.error);

  final Object error;
}

/// 每次判断记一条本机调试日志，不进界面。
abstract interface class AuthLog {
  void record(AuthLogEntry entry);

  /// 退出登录时删掉：日志里有这个人要办的事。
  Future<void> clear();
}

class AuthLogEntry {
  const AuthLogEntry({
    required this.at,
    required this.tool,
    required this.intent,
    required this.mode,
    required this.verdict,
    this.model,
    this.reason,
    this.fix,
    this.ruleHit = false,
  });

  final DateTime at;
  final String tool;
  final String intent;
  final AuthMode mode;

  /// allowed、denied、card:<原因>、refused。
  final String verdict;

  /// 调了核对模型时它的名字。
  final String? model;
  final String? reason;
  final String? fix;

  /// 命中了始终允许、跳过了核对。
  final bool ruleHit;

  Map<String, Object?> toJson() => {
        'at': at.toIso8601String(),
        'tool': tool,
        'intent': intent,
        'mode': mode.name,
        'verdict': verdict,
        'model': ?model,
        'reason': ?reason,
        'fix': ?fix,
        if (ruleHit) 'rule_hit': true,
      };
}

/// 一段对话的授权关。判断顺序见 [decide]；计数、核对记录跟着对话走，换新对话时换一个。
///
/// 同一轮里几个写操作并行执行时，判断一个一个来：核对记录只追加、连续没通过的计数
/// 要有先后。
class Authorizer {
  Authorizer({
    required this.store,
    required this.checker,
    required this.now,
    this.log,
    this.onExecuted,
  });

  /// 授权设置，每次判断时现取：用户在对话中途改了办理方式，下一步就按新的。
  final AuthStore store;

  /// 这段对话的核对模型与核对记录。
  final IntentChecker checker;
  final DateTime Function() now;
  final AuthLog? log;

  /// 一步办成以后接着做的事：自动任务的后台把它立刻记进任务记录，进程中途没了也不会
  /// 再办一次。
  final void Function(String intent)? onExecuted;

  /// 用户在自动任务的待确认卡上按了「办理」：那一步的工具与写给核对的那句。下一步是
  /// 同一个工具、同一句的，直接放行（每次确认档也一样）；同一个工具、话不一样的，再
  /// 做成卡片。只管一次，用户再说话就作废。
  ({String tool, String intent})? _confirmed;

  void confirmOnce({required String tool, required String intent}) => _confirmed = (tool: tool, intent: intent);

  void clearConfirmed() => _confirmed = null;

  /// 连续没通过几次就停下这一轮、做成卡片。
  static const streakLimit = 3;

  /// 一段对话里累计没通过几次就不再核对，之后的一律做成卡片。
  static const totalLimit = 20;

  int _streak = 0;
  int _total = 0;

  /// 核对没通过过的那几步（按 [WriteStep.intent] 认）与当时核对记录追加到了第几条：
  /// 之后用户没再说话、助手原样再要，就交给用户确认；用户又说了话（回答了 ask_user），
  /// 重新核对。
  final _denied = <String, int>{};

  Future<void> _tail = Future.value();

  /// 判断一步。按顺序：
  /// 1. 后果是 read、draft 放行；forbidden 拒绝。
  /// 2. 全部直接办理：放行（这一步本身要用户看过的除外，做成卡片）。
  /// 3. 这一步本身要用户看过：做成卡片。
  /// 4. 命中始终允许：放行。
  /// 5. 每次确认：做成卡片；可撤销档：reversible 放行，irreversible 做成卡片。
  /// 6. 自动模式：没通过过的同一步原样再来，做成卡片；累计到上限的，做成卡片；
  ///    否则核对，通过放行，没通过退回给助手（连续到上限的做成卡片），出错做成卡片。
  Future<Verdict> decide({required String tool, required Consequence consequence, required WriteStep step}) {
    final result = _tail.then((_) => _decide(tool, consequence, step));
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Verdict> _decide(String tool, Consequence consequence, WriteStep step) async {
    switch (consequence) {
      case Consequence.read || Consequence.draft:
        return const Allowed();
      case Consequence.forbidden:
        return _logged(tool, step, AuthMode.ask, const Refused());
      case Consequence.reversible || Consequence.irreversible:
        break;
    }
    final settings = await store.read();
    final mode = settings.mode;
    if (step.needsUser) return _logged(tool, step, mode, const ToCard(CardReason.needsUser));
    // 按「办理」确认过的那一步：一字不差的放行，同一个工具却变了的再交给用户。比的是
    // 代码写的那句，不交给模型判断。
    if (_confirmed case final confirmed? when confirmed.tool == tool) {
      _confirmed = null;
      if (confirmed.intent == step.intent) return _logged(tool, step, mode, const Allowed(confirmed: true));
      return _logged(tool, step, mode, ToCard(CardReason.changed, detail: confirmed.intent));
    }
    if (mode == AuthMode.all) return _logged(tool, step, mode, const Allowed());
    if (settings.allows(step.scope)) return _logged(tool, step, mode, const Allowed(byRule: true), ruleHit: true);
    switch (mode) {
      case AuthMode.ask:
        return _logged(tool, step, mode, const ToCard(CardReason.mode));
      case AuthMode.reversible:
        return _logged(
          tool,
          step,
          mode,
          consequence == Consequence.reversible ? const Allowed() : const ToCard(CardReason.mode),
        );
      case AuthMode.all:
      case AuthMode.auto:
        break;
    }
    if (_denied[step.intent] == checker.record.added) {
      return _logged(tool, step, mode, const ToCard(CardReason.repeated));
    }
    if (_total >= totalLimit) return _logged(tool, step, mode, const ToCard(CardReason.limit));
    final outcome = await checker.check(step.intent, model: settings.checkModel);
    final model = checker.modelName(settings.checkModel);
    switch (outcome) {
      case CheckPassed():
        _streak = 0;
        return _logged(tool, step, mode, const Allowed(checked: true), model: model);
      case CheckError(:final error):
        return _logged(tool, step, mode, ToCard(CardReason.checkFailed, detail: '$error'), model: model);
      case CheckFailed(:final reason, :final fix):
        _streak++;
        _total++;
        _denied[step.intent] = checker.record.added;
        if (_streak >= streakLimit || _total >= totalLimit) {
          _streak = 0;
          return _logged(tool, step, mode, ToCard(CardReason.limit, detail: reason), model: model, fix: fix);
        }
        return _logged(tool, step, mode, Denied(reason: reason, fix: fix), model: model);
    }
  }

  /// 这一步办成了（直接办理，或用户在卡片上按了）：记进核对记录，之后的核对知道已经
  /// 办过什么。
  void executed(String intent) {
    checker.record.done(intent);
    onExecuted?.call(intent);
  }

  Verdict _logged(
    String tool,
    WriteStep step,
    AuthMode mode,
    Verdict verdict, {
    String? model,
    String? fix,
    bool ruleHit = false,
  }) {
    log?.record(AuthLogEntry(
      at: now(),
      tool: tool,
      intent: step.intent,
      mode: mode,
      verdict: switch (verdict) {
        Allowed() => 'allowed',
        Denied() => 'denied',
        ToCard(:final reason) => 'card:${reason.name}',
        Refused() => 'refused',
      },
      model: model,
      reason: switch (verdict) {
        Denied(:final reason) => reason,
        ToCard(:final detail) => detail,
        _ => null,
      },
      fix: switch (verdict) {
        Denied(:final fix) => fix,
        _ => fix,
      },
      ruleHit: ruleHit,
    ));
    return verdict;
  }
}
