import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';

/// 校园卡挂失与解挂。两样互为撤回：挂失后能解挂，解挂后能再挂失，授权关按可撤销的
/// 操作处理。解挂会让一张可能在别人手里的卡重新能用，写给核对模型的话里写明方向。
class CardLossTool extends WriteTool {
  const CardLossTool();

  static const _actions = {'report', 'cancel'};

  @override
  Consequence get consequence => Consequence.reversible;

  @override
  String get name => 'card_loss';

  @override
  String get returns =>
      '{done: boolean, status?: string, note?, waiting_for_user?: string, not_authorized?: string, how_to_pass?: string}';

  @override
  String get description => '校园卡挂失或解挂。用户说「卡丢了，帮我挂失」时 action 为 report；说「卡找到了，解挂」时为 cancel。'
      'action（用户给）：只按用户的原话定，用户只是问卡的状态时不要调用（状态用 card_overview 查）。'
      '已经是那个状态的不会重复办，结果会说明。是否要用户先确认由 App 决定：done 为 true 是已办（卡上能撤回）；有 waiting_for_user 是放到了待确认卡片上，照结果如实说。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'action': {'type': 'string', 'enum': _actions.toList(), 'description': 'report 挂失，cancel 解挂'},
        },
        'required': ['action'],
      };

  @override
  Set<String> get sites => {Sites.smartcard};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => CardLossTopic(unloss: args.string('action') == 'cancel');

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final action = args.string('action') ?? (throw const ToolArgumentError('action 必填'));
    if (!_actions.contains(action)) throw ToolArgumentError('action 只能是 report 或 cancel，收到的是「$action」');
    final unloss = action == 'cancel';
    final data = context.data;
    // 每次现取：卡的状态可能刚在别处改过。
    final holder = await data.cardHolder();
    if (holder.lost != unloss) {
      return NoAction(ToolOutput(data: {
        'done': false,
        'status': holder.status,
        'note': unloss ? '这张卡现在没有挂失，不用解挂。' : '这张卡已经挂失了，不用再挂失。',
      }));
    }
    final tail = holder.serial.length > 4 ? holder.serial.substring(holder.serial.length - 4) : holder.serial;
    final kind = unloss ? ActionKind.cardUnloss : ActionKind.cardLoss;
    final lines = ['学工号尾号 $tail', '现在的状态：${holder.status}'];
    final describe = unloss ? '解挂校园卡（学工号尾号 $tail）' : '挂失校园卡（学工号尾号 $tail）';
    final id = context.refs.name('cd', action);

    Future<ToolOutput> run() async {
      if (unloss) {
        await data.cancelCardLoss(holder);
      } else {
        await data.reportCardLoss(holder);
      }
      final result = ActionResult(
        kind: kind,
        title: holder.name,
        lines: ['学工号尾号 $tail'],
        describe: describe,
        undo: () async {
          // 撤回时现取一次：用户可能已在卡片页改过。
          final now = await data.cardHolder();
          if (unloss) {
            await data.reportCardLoss(now);
          } else {
            await data.cancelCardLoss(now);
          }
        },
      );
      final card = ActionResultCard(result);
      return ToolOutput(
        items: {id: ActionResultItem(card)},
        cards: [card],
        data: {
          'done': true,
          'result': unloss ? '已解挂，卡可以正常使用。' : '已挂失，这张卡暂时不能消费。',
          'view': viewLine(ViewLayout.group, [id]),
        },
      );
    }

    return WriteStep(
      intent: unloss
          ? '解挂校园卡（学工号尾号 $tail，现在是挂失状态）：解挂后这张卡恢复消费，可以再挂失'
          : '挂失校园卡（学工号尾号 $tail）：挂失后这张卡暂时不能消费，可以再解挂',
      execute: run,
      card: (confirm) {
        final pending = PendingAction(kind: kind, title: holder.name, lines: lines, confirm: confirm, describe: describe, run: run);
        final card = PendingActionCard(pending);
        return ToolOutput(
          items: {id: PendingActionItem(card)},
          cards: [card],
          data: {
            'done': false,
            'waiting_for_user': '已在回复下方放好待确认卡片，用户按「${unloss ? '解挂' : '挂失'}」后才会办理。不要说已经办好。',
            'view': viewLine(ViewLayout.group, [id]),
          },
        );
      },
    );
  }
}

