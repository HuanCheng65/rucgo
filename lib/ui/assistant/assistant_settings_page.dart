import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/chat_store.dart' show ChatKeep;
import '../../agent/llm_client.dart';
import '../../design/menu.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../plugins/builtin/one_chat/one_chat_plugin.dart';
import '../../plugins/points.dart';
import '../../plugins/switches.dart';
import '../../plugins/ui.dart';
import '../../state/proactive.dart';
import '../../state/assistant.dart';
import '../../state/chat_history.dart';
import '../../state/mail.dart';
import '../../state/tasks.dart';
import '../../state/voice.dart';
import '../async_view.dart';
import '../settings/plugin_settings.dart';
import '../settings/settings_widgets.dart';
import 'external_tools_page.dart';
import 'assistant_model_page.dart' show ModelSettingsPage;
import 'remi_mail_page.dart';
import 'tasks_page.dart';
import 'remi.dart';

/// Remi 的设置总览：思考、记忆、对话记录、可查看的内容、外部工具、授权。
///
/// 设置首页的「Remi」一行与对话页右上角进这一页。模型与语音识别服务别处也用，在设置首页的
/// 「模型」（[ModelSettingsPage]）。
class AssistantSettingsPage extends ConsumerWidget {
  const AssistantSettingsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const AssistantSettingsPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final config = ref.watch(assistantConfigProvider);
    return Scaffold(
      body: RucPage(
        title: l10n.assistantName,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          const Padding(
            padding: EdgeInsets.only(top: Gap.xs, bottom: Gap.xs),
            child: Center(child: Remi(size: 64)),
          ),
          switch (config) {
            AsyncData(:final value) => _Groups(config: value),
            _ => RucAsync(value: config, onRetry: () => ref.invalidate(assistantConfigProvider), data: (_) => const SizedBox()),
          },
        ],
      ),
    );
  }
}

class _Groups extends ConsumerWidget {
  const _Groups({required this.config});

  final AssistantConfig config;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    final chats = ref.watch(chatHistorySettingsProvider);
    final mailboxes = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup(
          label: l10n.assistantSettingsConversation,
          children: [
            SettingsTile(
              title: l10n.assistantSettingsThinking,
              value: thinkingName(l10n, config.llm.thinking),
              onTap: () => push(const ThinkingPage()),
            ),
          ],
        ),
        // 「记忆」一组由记忆插件放进来（停用插件就没有这一组）。
        const PluginWrap<void>(point: remiSettings, data: null, child: SizedBox.shrink()),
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
                popup: true,
                onTap: toggle,
              ),
            ),
          ],
        ),
        if (mailboxes.isNotEmpty)
          SettingsGroup(
            label: l10n.remiCanSee,
            children: [
              SettingsTile(
                title: l10n.remiMail,
                value: remiMailValue(l10n, mailboxes),
                onTap: () => push(const RemiMailPage()),
              ),
            ],
          ),
        // 用户自己加的 MCP 服务单独一页。
        SettingsGroup(
          children: [
            SettingsTile(
              title: l10n.externalToolsGroup,
              value: switch (externalToolsOn(ref)) {
                0 => l10n.mcpOff,
                final n => l10n.externalToolsOnCount(n),
              },
              onTap: () => push(const ExternalToolsPage()),
            ),
          ],
        ),
        // 「办理方式」由管授权的插件放进来，始终允许、核对模型都在那一页里。
        SettingsGroup(
          label: l10n.authTitle,
          footer: l10n.authNever,
          children: [
            for (final p in ref.watch(remiAuthorizationPagesProvider))
              SettingsTile(title: p.title(l10n), value: p.value(l10n, ref.watch), onTap: () => push(p.page())),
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
        const _BetaGroup(),
      ],
    );
  }
}

/// 还在试用的新做法，关了就回到原来的样子。
class _BetaGroup extends ConsumerWidget {
  const _BetaGroup();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return ListenableBuilder(
      listenable: PluginSwitches.changes,
      builder: (context, _) {
        final on = PluginSwitches.isOn(OneChatPlugin.pluginId, byDefault: false);
        final proactive = ref.watch(proactiveProvider);
        return SettingsGroup(
          label: l10n.betaGroup,
          footer: on ? l10n.proactiveNote : l10n.oneChatNote,
          children: [
            SettingsSwitchTile(
              title: l10n.oneChatTitle,
              value: on,
              onChanged: (on) => PluginSwitches.set(OneChatPlugin.pluginId, on),
            ),
            if (on) ...[
              SettingsSwitchTile(
                title: l10n.proactiveBriefing,
                value: proactive.briefing,
                onChanged: (on) => ref.read(proactiveProvider.notifier).setBriefing(on),
              ),
              SettingsSwitchTile(
                title: l10n.proactiveChanges,
                value: proactive.changes,
                onChanged: (on) => ref.read(proactiveProvider.notifier).setChanges(on),
              ),
            ],
          ],
        );
      },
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
            first: true,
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

String chatKeepName(L10n l10n, ChatKeep keep) => switch (keep.days) {
      null => l10n.chatKeepForever,
      final int days => l10n.chatKeepDays(days),
    };
