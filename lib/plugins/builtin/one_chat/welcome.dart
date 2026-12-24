/// 启用 Remi Ally 以后的第一次见面：Remi 先介绍自己（写好的话），再说接下来几天的安排（模型现看现写）。
library;

import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/ally_chats.dart';
import '../../../state/assistant.dart';
import '../../../state/chat_history.dart';
import '../../../state/conversations.dart';
import '../../../state/news.dart';
import '../../../state/proactive.dart';
import '../../../state/triggers.dart' show askInBackground;
import 'proactive.dart';

enum WelcomeStage {
  none,

  /// 等对话页打开，Remi 在中间打招呼。
  hello,

  /// 介绍过了，正在看安排。
  looking,

  /// 说完了，输入框上方给 [Welcome.suggestions]。
  done,
}

typedef Welcome = ({WelcomeStage stage, List<String> suggestions});

final allyWelcomeProvider = NotifierProvider<AllyWelcome, Welcome>(AllyWelcome.new, name: 'allyWelcome');

class AllyWelcome extends Notifier<Welcome> {
  /// 介绍逐行出现要这么久，安排看得再快也等它说完。
  static const introTakes = Duration(milliseconds: 3400);

  /// 看不出来就不说了，不让人一直等。
  static const patience = Duration(seconds: 45);

  static const _none = (stage: WelcomeStage.none, suggestions: <String>[]);

  @override
  Welcome build() => _none;

  /// 刚启用。已经有过 Ally 的对话（停用后又启用）时不再介绍，接着原来的说。
  Future<void> begin() async {
    final mine = ref.read(allyChatsProvider.notifier).of(await ref.read(chatStoreProvider).all());
    if (mine.isEmpty) state = (stage: WelcomeStage.hello, suggestions: const []);
  }

  void cancel() => state = _none;

  /// 对话页打过招呼了：介绍放进对话，接着去看安排。
  Future<void> introduce(L10n l10n) async {
    if (state.stage != WelcomeStage.hello) return;
    state = (stage: WelcomeStage.looking, suggestions: const []);
    final conversations = ref.read(conversationsProvider);
    // 同一次启用只介绍一遍。
    final key = (ref.read(allyChatsProvider).lastOrNull?.from ?? ref.read(assistantClockProvider)()).toIso8601String();
    if (await conversations.post(source: welcomeSource, key: key, text: _intro(l10n)) == null) return cancel();
    final (week, _) = await (_week(l10n), Future<void>.delayed(introTakes)).wait;
    if (!ref.mounted || state.stage != WelcomeStage.looking) return;
    // 等的时候用户已经问别的了：不插话。
    final asked = ref.read(assistantChatProvider).turns.any((t) => t is UserTurn);
    if (week != null && !asked) await conversations.post(source: weekSource, key: key, text: week.text);
    if (!ref.mounted || state.stage != WelcomeStage.looking) return;
    state = (
      stage: WelcomeStage.done,
      suggestions: week == null || week.suggestions.isEmpty ? [l10n.allyAskTomorrow, l10n.allyAskNote] : week.suggestions,
    );
  }

  /// 只写会做的：主动程度是「少一些」时没有简报，没有关注的单位时不挑通知。
  String _intro(L10n l10n) => [
    l10n.allyHelloLead,
    [
      if (ref.read(proactiveProvider).level != ProactiveLevel.less) l10n.allyHelloBriefing,
      l10n.allyHelloChanges,
      if (ref.read(newsSubscriptionsProvider).isNotEmpty) l10n.allyHelloNotices,
    ].map((line) => '- $line').join('\n'),
    l10n.allyHelloAsk,
  ].join('\n\n');

  Future<({String text, List<String> suggestions})?> _week(L10n l10n) async {
    try {
      return await Proactive(ref, recent: () async => '')
          .week((ask) => askInBackground(ref.container, ask, l10n, from: 'proactive.welcome'))
          .timeout(patience);
    } on Object catch (error, stack) {
      developer.log('第一次见面没看成安排', name: 'one_chat', error: error, stackTrace: stack);
      return null;
    }
  }
}
