import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/chat_store.dart' show ChatKeep;
import '../../agent/llm_client.dart';
import '../../agent/mcp/mcp.dart' show McpServer;
import '../../design/menu.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/authorization.dart';
import '../../state/chat_history.dart';
import '../../state/mcp.dart';
import '../../state/places.dart';
import '../../state/tasks.dart';
import '../../state/voice.dart';
import '../async_view.dart';
import '../settings/settings_widgets.dart';
import 'amap_settings_page.dart';
import 'assistant_model_page.dart';
import 'mcp_server_page.dart';
import 'assistant_voice_page.dart';
import 'authorization_page.dart';
import 'tasks_page.dart';
import 'remi.dart';

/// Remi 的设置总览：对话（模型、思考）、语音输入、记忆、外部工具、授权，各自一行进下一级。
///
/// 设置首页的「Remi」一行与对话页右上角、语音输入的提示都进这一页。这一页只读设置、
/// 只改开关；改连接、改语音的页面各管各的字段，存的时候只写自己那几项。
class AssistantSettingsPage extends ConsumerWidget {
  const AssistantSettingsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const AssistantSettingsPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final config = ref.watch(assistantConfigProvider);
    final voice = ref.watch(voiceConfigProvider);
    return Scaffold(
      body: RucPage(
        title: l10n.assistantName,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          const Padding(
            padding: EdgeInsets.only(top: Gap.xs, bottom: Gap.xs),
            child: Center(child: Remi(size: 64)),
          ),
          switch ((config, voice)) {
            (AsyncData(:final value), AsyncData(value: final voice)) => _Groups(config: value, voice: voice),
            (AsyncData(), _) => RucAsync(value: voice, onRetry: () => ref.invalidate(voiceConfigProvider), data: (_) => const SizedBox()),
            _ => RucAsync(value: config, onRetry: () => ref.invalidate(assistantConfigProvider), data: (_) => const SizedBox()),
          },
        ],
      ),
    );
  }
}

class _Groups extends ConsumerWidget {
  const _Groups({required this.config, required this.voice});

  final AssistantConfig config;
  final VoiceConfig voice;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final notifier = ref.read(assistantConfigProvider.notifier);
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    final memories = ref.watch(memoryEntriesProvider);
    final chats = ref.watch(chatHistorySettingsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          label: l10n.assistantSettingsConversation,
          children: [
            SettingsTile(
              title: l10n.assistantSettingsModel,
              value: assistantModelSummary(l10n, config),
              onTap: () => push(AssistantModelPage(initial: config)),
            ),
            SettingsTile(
              title: l10n.assistantSettingsThinking,
              value: thinkingName(l10n, config.llm.thinking),
              onTap: () => push(const ThinkingPage()),
            ),
          ],
        ),
        SettingsGroup(
          label: l10n.voiceSettingsGroup,
          children: [
            SettingsTile(
              title: l10n.voiceSettingsService,
              value: voiceServiceName(l10n, voice.service),
              onTap: () => push(AssistantVoicePage(initial: voice)),
            ),
          ],
        ),
        SettingsGroup(
          label: l10n.assistantSettingsMemory,
          footer: l10n.assistantMemoryNote,
          children: [
            SettingsSwitchTile(
              title: l10n.assistantMemoryUse,
              value: config.memory,
              onChanged: (on) => notifier.save(AssistantConfig(provider: config.provider, llm: config.llm, memory: on)),
            ),
            SettingsTile(
              title: switch (memories) {
                AsyncData(:final value) => l10n.assistantMemoryList(value.length),
                _ => l10n.assistantMemoryListTitle,
              },
              searchKey: l10n.assistantMemoryListTitle,
              onTap: () => showRucSheet<void>(context: context, builder: (_) => const _MemorySheet()),
            ),
          ],
        ),
        SettingsGroup(
          label: l10n.chatSettingsGroup,
          footer: l10n.chatSettingsNote,
          children: [
            SettingsSwitchTile(
              title: l10n.chatSettingsSave,
              value: chats.save,
              onChanged: (on) => ref.read(chatHistorySettingsProvider.notifier).setSave(on),
            ),
            RucMenu(
              header: l10n.chatSettingsKeep,
              semanticLabel: l10n.chatSettingsKeep,
              groups: [
                [
                  for (final keep in ChatKeep.values)
                    RucMenuItem(
                      label: chatKeepName(l10n, keep),
                      selected: chats.keep == keep,
                      onTap: () => ref.read(chatHistorySettingsProvider.notifier).setKeep(keep),
                    ),
                ],
              ],
              triggerBuilder: (context, toggle) => SettingsTile(
                title: l10n.chatSettingsKeep,
                value: chatKeepName(l10n, chats.keep),
                onTap: toggle,
              ),
            ),
          ],
        ),
        // 接在 Remi 外面的服务：高德地图与用户自己加的 MCP 服务。
        SettingsGroup(
          label: l10n.externalToolsGroup,
          footer: l10n.externalToolsNote,
          children: [
            SettingsTile(
              title: l10n.amapTitle,
              value: switch (ref.watch(amapKeyProvider)) {
                AsyncData(:final value) => value == null ? l10n.amapOff : l10n.amapOn,
                _ => null,
              },
              onTap: () => push(AmapSettingsPage(initial: ref.read(amapKeyProvider).value)),
            ),
            for (final server in ref.watch(mcpServersProvider).value ?? const <McpServer>[])
              SettingsTile(
                title: server.name,
                value: server.enabled ? l10n.mcpOn : l10n.mcpOff,
                onTap: () => push(McpServerPage(initial: server)),
              ),
            SettingsTile(title: l10n.mcpAdd, onTap: () => push(const McpServerPage())),
          ],
        ),
        // 办理方式、始终允许、核对模型在「办理方式」一页里。
        SettingsGroup(
          label: l10n.authTitle,
          footer: l10n.authNever,
          children: [
            SettingsTile(
              title: l10n.authModeGroup,
              value: switch (ref.watch(authSettingsProvider)) {
                AsyncData(:final value) => authModeName(l10n, value.mode),
                _ => null,
              },
              onTap: () => AuthorizationPage.open(context),
            ),
            SettingsTile(
              title: l10n.tasksTitle,
              value: switch (ref.watch(tasksProvider)) {
                AsyncData(:final value) when value.any((t) => t.active) =>
                  l10n.tasksActiveCount(value.where((t) => t.active).length),
                _ => null,
              },
              onTap: () => TasksPage.open(context),
            ),
          ],
        ),
      ],
    );
  }
}

/// Remi › 思考：自动、低、中、高，选了就存。
class ThinkingPage extends ConsumerWidget {
  const ThinkingPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    // 总览页进来时设置已读出。
    final config = ref.watch(assistantConfigProvider).requireValue;
    final llm = config.llm;
    return Scaffold(
      body: RucPage(
        title: l10n.assistantSettingsThinking,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            footer: l10n.assistantSettingsThinkingNote,
            children: [
              for (final e in ThinkingEffort.values)
                SettingsChoiceTile(
                  title: thinkingName(l10n, e),
                  selected: e == llm.thinking,
                  onTap: () => ref.read(assistantConfigProvider.notifier).save(AssistantConfig(
                        provider: config.provider,
                        memory: config.memory,
                        llm: LlmConfig(baseUrl: llm.baseUrl, apiKey: llm.apiKey, model: llm.model, thinking: e),
                      )),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 服务商在界面上的名字。
String llmProviderName(L10n l10n, LlmProvider p) => switch (p) {
      LlmProvider.openai => l10n.assistantProviderOpenai,
      LlmProvider.deepseek => l10n.assistantProviderDeepseek,
      LlmProvider.qwen => l10n.assistantProviderQwen,
      LlmProvider.custom => l10n.assistantProviderCustom,
    };

/// 识别服务在界面上的名字。
String voiceServiceName(L10n l10n, VoiceService v) => switch (v.llm) {
      null => l10n.voiceServiceSame,
      final p => llmProviderName(l10n, p),
    };

/// 思考强度在界面上的名字。
String thinkingName(L10n l10n, ThinkingEffort e) => switch (e) {
      ThinkingEffort.auto => l10n.assistantThinkingAuto,
      ThinkingEffort.low => l10n.assistantThinkingLow,
      ThinkingEffort.medium => l10n.assistantThinkingMedium,
      ThinkingEffort.high => l10n.assistantThinkingHigh,
    };

/// 「服务商 · 模型」，没填模型时只写服务商。设置首页与总览页的「模型」一行用。
String assistantModelSummary(L10n l10n, AssistantConfig config) => [
      llmProviderName(l10n, config.provider),
      if (config.llm.model.trim().isNotEmpty) config.llm.model.trim(),
    ].join(' · ');

/// 记住的内容：一条一行，右侧红色「删除」，点了就删，不再确认（删的是一句偏好，
/// 用户再说一遍就又记上了）。底部说明这些只是参考。
class _MemorySheet extends ConsumerWidget {
  const _MemorySheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final entries = ref.watch(memoryEntriesProvider);
    return RucSheetFrame(
      title: l10n.assistantMemoryListTitle,
      children: [
        RucAsync(
          value: entries,
          onRetry: () => ref.invalidate(memoryEntriesProvider),
          data: (list) => list.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: Gap.xl),
                  child: Text(l10n.assistantMemoryEmpty, style: t.body.copyWith(color: c.textTertiary), textAlign: TextAlign.center),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, e) in list.indexed)
                      RucSheetGroupItem(
                        first: i == 0,
                        last: i == list.length - 1,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.xs, Gap.xs),
                          child: Row(
                            children: [
                              Expanded(child: Text(e.text, style: t.rowTitle)),
                              const SizedBox(width: Gap.s),
                              TextButton(
                                style: TextButton.styleFrom(foregroundColor: c.brand, shape: rucShape(Radii.inner)),
                                onPressed: () async {
                                  await ref.read(assistantMemoryProvider).delete(e.id);
                                  ref.invalidate(memoryEntriesProvider);
                                },
                                child: Text(l10n.assistantMemoryDelete),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, Gap.m, Gap.s, Gap.s),
          child: Text(l10n.assistantMemorySheetNote, style: t.rowMeta.copyWith(color: c.textTertiary)),
        ),
      ],
    );
  }
}

String chatKeepName(L10n l10n, ChatKeep keep) => switch (keep.days) {
      null => l10n.chatKeepForever,
      final int days => l10n.chatKeepDays(days),
    };
