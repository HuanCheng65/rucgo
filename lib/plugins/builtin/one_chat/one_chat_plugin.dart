/// 新版 Remi（Beta）：界面上只有一段一直延续的对话。
///
/// 存着的仍是一段一段的，格式与原来一样，停用后回到原来的用法。隔久了、太长了由
/// [conversationSplit] 另起一段，界面照样连着显示；新的一段发给模型时，前面加上最近几天说过的话
/// （[pickEarlier]），核对授权看的是同一份（[agentEarlierWords]）。加的这段只在发出时有，不写进
/// 对话记录。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent_run.dart';
import '../../../agent/chat.dart';
import '../../../agent/context_budget.dart' show estimateMessages;
import '../../../agent/sse.dart' show ChatDelta;
import '../../../agent/tasks/task_log.dart';
import '../../../state/assistant.dart';
import '../../../state/chat_history.dart';
import '../../../state/conversations.dart';
import '../../../state/past_chats.dart';
import '../../../ui/assistant/assistant_page.dart';
import '../../../ui/today/tiles/tile_specs.dart' show TodayNav;
import '../../agent_services.dart';
import '../../kernel.dart';
import '../../points.dart';
import '../../ui.dart';
import 'earlier.dart';
import 'search_tool.dart';

const _earlierSection = '''
- <earlier>：这位用户最近几天和你说过的话，放在对话的第一条消息最前面，没有就不出现。用来接上话题、认出「那个」「刚才说的」指什么。里面的余额、空位、成绩、日程可能已经变了，要用时重新查；里面的编号不能用。用户当时同意办理的事只算当时那一次，今天要办得由用户重新说；当时说过不要做的事仍然有效。更早的对话用 conversation_search 查。
''';

/// 隔多久另起一段。
const _gap = Duration(hours: 4);

/// 原文超过这么多 token，歇过 [_pause] 再问时另起一段：正说着的事不打断。
const _long = 20000;
const _pause = Duration(minutes: 30);

/// 有没办完的卡片（申请、邮件草稿、待确认的操作）时，这么久以内不另起一段：另起以后就按不了了。
const _hold = Duration(hours: 24);

/// 该不该另起一段。[open] 是那段最后一问还有没办完的卡片。
bool shouldSplit(SplitInput input, {required bool open}) {
  final idle = input.now.difference(input.last);
  if (open && idle < _hold) return false;
  if (idle >= _gap) return true;
  return idle >= _pause && estimateMessages(input.history, withReasoning: false) > _long;
}

class OneChatPlugin extends Plugin {
  OneChatPlugin(this._ref);

  static const pluginId = 'builtin.one_chat';

  final Ref _ref;

  /// 各段带的旧话。一段里不变，前缀缓存才不断；删过对话记录就重算。
  final _earlier = <String, Future<EarlierWords>>{};
  int? _deletions;

  @override
  String get id => pluginId;

  @override
  Trust get trust => Trust.builtin;

  /// 只进主对话。
  @override
  Set<String> get conversations => const {ProfilesPlugin.chat};

  @override
  void setup(PluginScope scope) {
    scope
      ..interceptSync(conversationSplit, (input, next) => next(input) || shouldSplit(input, open: _unsettled()))
      ..after(agentEarlierWords, (all, conversation) async => [...all, ...(await _of(conversation)).questions])
      ..after(
        agentPromptSession,
        (parts, _) => parts.insertAfter('input_head', const PromptSection('earlier_input', _earlierSection)),
      )
      ..interceptSync(
        agentTools,
        (input, next) => [
          for (final tool in next(input))
            tool.name == 'conversation_search' ? DatedConversationSearchTool(log: _ref.read(chatStoreProvider)) : tool,
        ],
      )
      ..interceptStream(agentModel, _withEarlier)
      ..wrapWidget(
        AppPages.remi,
        (context, props, original) => props.task != null
            ? original
            : AssistantPage(
                nav: TodayNav(openCard: props.openCard, openTimetable: props.openTimetable),
                active: props.active,
                listenRequests: props.listenRequests,
                continuous: true,
              ),
      );
  }

  bool _unsettled() => hasOpenCards(_ref.read(assistantChatProvider).turns);

  Stream<ChatDelta> _withEarlier(ModelRequest request, Stream<ChatDelta> Function(ModelRequest) next) async* {
    final conversation = _ref.read(assistantChatProvider.notifier).conversation;
    // 压缩时的摘要不看旧话：摘要只写这一段，旧话以后照样带着。
    if (conversation == null || request.purpose == ModelPurpose.summary) {
      yield* next(request);
      return;
    }
    final text = (await _of(conversation)).text;
    yield* next(text.isEmpty ? request : request.copyWith(messages: withEarlier(request.messages, text)));
  }

  Future<EarlierWords> _of(String conversation) {
    final deletions = _ref.read(chatDeletionsProvider);
    if (deletions != _deletions) {
      _deletions = deletions;
      _earlier.clear();
    }
    return _earlier[conversation] ??= _pick(conversation);
  }

  Future<EarlierWords> _pick(String conversation) async {
    final conversations = _ref.read(conversationsProvider);
    final before = _ref.read(assistantChatProvider.notifier).events.firstOrNull?.at ?? _ref.read(assistantClockProvider)();
    final oldest = DateTime(before.year, before.month, before.day - (earlierDays - 1));
    return pickEarlier(
      <String, List<TaskLogEntry>>{
        for (final c in await conversations.all())
          if (c.id != conversation && !c.updated.isBefore(oldest)) c.id: await conversations.log(c.id),
      },
      before: before,
    );
  }
}

/// 把 [earlier] 加在历史里第一条用户消息的最前面，别的消息不动。
List<ChatMessage> withEarlier(List<ChatMessage> messages, String earlier) {
  final first = messages.indexWhere((m) => m.role == ChatRole.user && !m.attached);
  if (first < 0) return messages;
  return [...messages]..[first] = ChatMessage.user('$earlier\n\n${messages[first].content}');
}
