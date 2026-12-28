/// 对话记录的设置（保存不保存、留多久）与列表。存储本身见 `agent/chat_store.dart`。
library;

import 'package:flutter/material.dart' show DateUtils;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/chat_store.dart';
import 'assistant.dart';
import 'dependencies.dart';
import 'tasks.dart' show taskStoreProvider;

abstract final class ChatHistoryKeys {
  static const save = 'assistant.chats.save';
  static const keep = 'assistant.chats.keep';

  static const all = {save, keep};
}

class ChatHistorySettings {
  const ChatHistorySettings({required this.save, required this.keep});

  /// 读存着的设置。后台与启动时清理也用它，不经 Riverpod。
  factory ChatHistorySettings.read(SharedPreferencesWithCache prefs) => ChatHistorySettings(
        save: prefs.getBool(ChatHistoryKeys.save) ?? true,
        keep: switch (prefs.getString(ChatHistoryKeys.keep)) {
          null => ChatKeep.forever,
          final name => ChatKeep.values.firstWhere((k) => k.name == name,
              orElse: () => throw StateError('存的对话记录保存期限是「$name」，不认得')),
        },
      );

  /// 保存对话记录。在一段对话的第一问时定下，中途改了从下一段起算（见 [AssistantChat]）。
  final bool save;
  final ChatKeep keep;
}

final chatHistorySettingsProvider =
    NotifierProvider<ChatHistorySettingsNotifier, ChatHistorySettings>(ChatHistorySettingsNotifier.new,
        name: 'chatHistorySettings');

class ChatHistorySettingsNotifier extends Notifier<ChatHistorySettings> {
  @override
  ChatHistorySettings build() => ChatHistorySettings.read(ref.watch(preferencesProvider));

  Future<void> setSave(bool save) async {
    await ref.read(preferencesProvider).setBool(ChatHistoryKeys.save, save);
    state = ChatHistorySettings(save: save, keep: state.keep);
  }

  /// 改成 [keep] 会马上删掉几段。
  Future<int> expiring(ChatKeep keep) async => (await expiredChats(
        ref.read(chatStoreProvider),
        keep,
        now: ref.read(assistantClockProvider)(),
        except: ref.read(assistantChatProvider.notifier).conversation,
      ))
          .length;

  /// 改短了期限，超出的立刻删掉（开着的那段不删）。要删的先由界面请用户确认，见 [expiring]。
  Future<void> setKeep(ChatKeep keep) async {
    await ref.read(preferencesProvider).setString(ChatHistoryKeys.keep, keep.name);
    state = ChatHistorySettings(save: state.save, keep: keep);
    await pruneChats(
      ref.read(chatStoreProvider),
      ref.read(taskStoreProvider),
      keep,
      now: ref.read(assistantClockProvider)(),
      except: ref.read(assistantChatProvider.notifier).conversation,
    );
    ref.read(chatDeletionsProvider.notifier).bump();
    ref.invalidate(chatListProvider);
  }
}

/// 删过对话记录就加一：手里留着以前对话的地方跟着清。
final chatDeletionsProvider = NotifierProvider<ChatDeletions, int>(ChatDeletions.new, name: 'chatDeletions');

class ChatDeletions extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

/// 对话记录存在哪，在 `AppServices` 里按应用数据目录给。测试里换成内存里的。
final chatStoreProvider = Provider<ChatStore>(
  (ref) => throw UnimplementedError('chatStoreProvider 要在 AppServices 里给'),
  name: 'chatStore',
);

/// 存着的每一问，搜索对话用，最近的在前。
final exchangesProvider = FutureProvider.autoDispose<List<Exchange>>((ref) async {
  ref.watch(chatDeletionsProvider);
  return (await exchangesIn(ref.watch(chatStoreProvider)))..sort((a, b) => b.at.compareTo(a.at));
}, name: 'exchanges');

/// 对话记录列表，最近的在前。打开列表时先删掉超过保存期限的。对话记下一问、改名、
/// 删除后由改的那一方作废它。
final chatListProvider = FutureProvider.autoDispose<List<ChatSummary>>((ref) async {
  final store = ref.watch(chatStoreProvider);
  await pruneChats(
    store,
    ref.read(taskStoreProvider),
    ref.watch(chatHistorySettingsProvider).keep,
    now: ref.read(assistantClockProvider)(),
    except: ref.read(assistantChatProvider.notifier).conversation,
  );
  return store.all();
}, name: 'chatList');

/// [day] 那天开始的几段。
List<String> startedOn(DateTime day, Iterable<ChatSummary> chats) => [
      for (final c in chats)
        if (DateUtils.isSameDay(c.started, day)) c.id,
    ];

/// 各段对话连同其中的文件占了多少字节，按编号，存储空间页用。
final chatStorageProvider = FutureProvider.autoDispose<Map<String, int>>(
  (ref) => ref.watch(chatStoreProvider).sizes(),
  name: 'chatStorage',
);
