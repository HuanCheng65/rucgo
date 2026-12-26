/// 到点要做的事：App 自带的插件往 [agentTriggers] 里各加几项（每日简报、后台检查），由 state/due.dart 到点叫起。
/// 插件停用时它的几项一起撤。
library;

import '../agent/speech.dart' show SaidMessage;
import 'kernel.dart';

/// 什么时候跑。
sealed class TriggerTime {
  const TriggerTime();

  /// [handled] 之后、[now] 为止最近的一次，[EveryInterval] 可以早一点；还没到为空。错过几次也只给最近的那一次。
  DateTime? due(DateTime handled, DateTime now);

  /// [after] 之后最早的一次。
  DateTime next(DateTime after);

  /// [after] 之后，专门为它叫醒后台的时刻。
  DateTime wake(DateTime after) => next(after);
}

/// 每天几点。0 到 6 点后台不跑，写在这段时间里的等 6 点以后补。
class DailyAt extends TriggerTime {
  const DailyAt(this.hour, [this.minute = 0])
    : assert(hour >= 0 && hour < 24),
      assert(minute >= 0 && minute < 60);

  final int hour;
  final int minute;

  @override
  DateTime? due(DateTime handled, DateTime now) {
    var at = DateTime(now.year, now.month, now.day, hour, minute);
    if (at.isAfter(now)) at = DateTime(now.year, now.month, now.day - 1, hour, minute);
    return at.isAfter(handled) ? at : null;
  }

  @override
  DateTime next(DateTime after) {
    final at = DateTime(after.year, after.month, after.day, hour, minute);
    return at.isAfter(after) ? at : DateTime(after.year, after.month, after.day + 1, hour, minute);
  }
}

/// 每隔一阵。后台最密 15 分钟一次，再短也按 15 分钟算。
///
/// 前后各让出间隔的四分之一：早一点遇上后台因为别的事醒着就顺便做，晚了这么久还没遇上才专门叫醒。
class EveryInterval extends TriggerTime {
  const EveryInterval(this._interval);

  static const shortest = Duration(minutes: 15);

  final Duration _interval;
  Duration get interval => _interval < shortest ? shortest : _interval;
  Duration get _slack => interval ~/ 4;

  @override
  DateTime? due(DateTime handled, DateTime now) => switch (next(handled)) {
    final at when at.subtract(_slack).isAfter(now) => null,
    final at => at,
  };

  @override
  DateTime next(DateTime after) => after.add(interval);

  @override
  DateTime wake(DateTime after) => next(after).add(_slack);
}

/// 到点要做的一件事。
class AgentTrigger {
  const AgentTrigger({required this.id, required this.time, required this.run, this.lasts});

  /// 固定的编号，以插件的编号开头，如 `my.plugin.briefing`：跑到哪一次、用量算谁的都按它记。
  final String id;
  final TriggerTime time;

  /// 晚多久还值得做。这段时间里没做成的一直再试，过了就不做这一次。不写的，多晚都做，试过几次不行就算了。
  final Duration? lasts;

  /// 做完才返回。抛错的这一次没做成，过几分钟再试，见 [lasts]。
  /// 先自己比对有没有变化，没有就直接返回，不要起模型。
  final Future<void> Function(TriggerFire fire) run;
}

/// 到点的这一次。
class TriggerFire {
  const TriggerFire({required this.due, required this.now, required this.ask});

  /// 本该是什么时候。同一次重试时不变，可以拿来当只放一次的编号。
  final DateTime due;

  /// 实际是什么时候。后台不准点，App 很久没开也会晚；晚了还做不做见 [AgentTrigger.lasts]。
  final DateTime now;

  /// 早做的为负。
  Duration get late => now.difference(due);

  /// 起一段单独的 Remi 会话，不进主对话，交回它要说的话。算进「每日后台模型调用上限」。
  final Future<BackgroundAnswer> Function(BackgroundAsk ask) ask;
}

/// 单独问一次 Remi。
class BackgroundAsk {
  const BackgroundAsk({
    required this.system,
    required this.opening,
    this.tools = const [],
    this.tells = false,
    this.maxRounds = 8,
  });

  /// 整份系统提示：App 平时的那份不带。
  final String system;

  /// 开头给它的资料与要它做的事。
  final String opening;

  /// 能用哪些工具，写名字。只能是查询的：写了会改数据、能提交、要问用户的，或没有的名字，当场报错。
  final List<String> tools;

  /// 要告诉用户的用 `tell_user` 说，可以分成几条。
  final bool tells;

  /// 最多几轮，一轮是一次模型请求。
  final int maxRounds;
}

/// 后台问的一次得到的：[said] 是要告诉用户的几条（[BackgroundAsk.tells] 时才有），[text] 是最后直接写的，
/// 已经用 `tell_user` 说完的为空。
typedef BackgroundAnswer = ({List<SaidMessage> said, String text});

/// 今天的后台模型调用用完了。这一次不再试。
class BackgroundBudgetSpent implements Exception {
  const BackgroundBudgetSpent();

  @override
  String toString() => '今天的后台模型调用次数已用完';
}

String _triggerId(AgentTrigger t) => t.id;

/// 到点要做的事的全部名单。用户装的插件用不了。
const agentTriggers = ListMethod<void, AgentTrigger>(
  'agent.triggers@1',
  id: _triggerId,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);
