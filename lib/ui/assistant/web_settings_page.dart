import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/web_access.dart';
import '../../web/search.dart' show BlockedSite;
import '../browser/browser.dart';
import '../settings/settings_widgets.dart';
import 'assistant_model_page.dart' show SettingsInputRow;

final _pricing = Uri.parse('https://api-docs.deepseek.com/zh-cn/quick_start/pricing');

/// Remi 总览页「联网」一行的取值。
String webValue(L10n l10n, WebSettings settings) => switch (settings) {
      WebSettings(on: false) => l10n.webOff,
      WebSettings(way: WebWay.deepseek) => l10n.assistantProviderDeepseek,
      _ => l10n.webWayEngines,
    };

/// 打开 [site] 的验证页；关掉以后再试一次，能用了就恢复，交回是否恢复。试的时候与没恢复
/// 都用提示条说一声：要等几秒，不说像是没有反应。
Future<bool> verifySite(BuildContext context, BlockedSite site) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  await openInApp(context, site.page, site.name);
  final waiting =
      messenger.mounted ? messenger.showRucSnackBarOf(Text(l10n.webVerifyChecking), duration: const Duration(minutes: 5)) : null;
  var passed = false;
  try {
    passed = await site.recheck();
  } finally {
    waiting?.close();
  }
  if (!passed && messenger.mounted) messenger.showRucSnackBar(l10n.webVerifyFailed);
  return passed;
}

/// Remi › 联网：开关、从哪里搜、论文来源。
class WebSettingsPage extends ConsumerWidget {
  const WebSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final settings = ref.watch(webSettingsProvider);
    final notifier = ref.read(webSettingsProvider.notifier);
    final engines = settings.way == WebWay.engines;
    final blocked = settings.on ? ref.watch(blockedSitesProvider).firstOrNull : null;

    // 至少留一项：只剩它开着时关不掉。
    Widget toggle(Iterable<String> group, String id, String name) {
      final on = [for (final e in group) if (!settings.off.contains(e)) e];
      final locked = on.length == 1 && on.single == id;
      return SettingsSwitchTile(
        title: name,
        subtitle: locked ? l10n.settingsKeepOne : null,
        value: on.contains(id),
        onChanged: locked ? null : (value) => notifier.toggle(id, value),
      );
    }

    return Scaffold(
      body: RucPage(
        title: l10n.webTitle,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          // 验证通过以后收起，下面的补上来。
          RucMaybe(
            child: blocked == null
                ? null
                : SettingsBanner(
                    icon: Icons.shield_outlined,
                    title: l10n.webBlocked(blocked.name),
                    body: l10n.webBlockedNote,
                    actionLabel: l10n.webVerify,
                    onAction: () => verifySite(context, blocked),
                  ),
          ),
          SettingsGroup(
            first: true,
            footer: l10n.webAllowNote,
            children: [SettingsSwitchTile(title: l10n.webAllow, value: settings.on, onChanged: notifier.setOn)],
          ),
          RucExpand(
            open: settings.on,
            builder: (context) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsGroup(
                  label: l10n.webWay,
                  footer: engines ? l10n.webEnginesNote : l10n.webDeepSeekNote,
                  children: [
                    SettingsChoiceTile(
                      title: l10n.webWayEngines,
                      selected: engines,
                      onTap: () => notifier.setWay(WebWay.engines),
                    ),
                    SettingsChoiceTile(
                      title: l10n.assistantProviderDeepseek,
                      selected: !engines,
                      onTap: () => notifier.setWay(WebWay.deepseek),
                    ),
                  ],
                ),
                RucSwitcher(
                  resize: true,
                  child: engines
                      ? SettingsGroup(
                          key: const ValueKey('engines'),
                          label: l10n.webEngines,
                          footer: l10n.webEnginesHow,
                          children: [
                            for (final e in searchEngines) toggle([for (final e in searchEngines) e.id], e.id, e.name),
                          ],
                        )
                      : const _DeepSeek(),
                ),
                SettingsGroup(
                  label: l10n.webPapers,
                  footer: l10n.webOpenAlexNote,
                  children: [
                    // 放在一块里：Key 那一行收起以后，分组末尾的圆角还在。
                    Column(
                      children: [
                        for (final MapEntry(key: id, value: name) in paperSources.entries)
                          toggle(paperSources.keys, id, name),
                        RucExpand(
                          open: !settings.off.contains('openalex'),
                          builder: (_) => _KeyRow(
                            name: WebKeys.openAlexKey,
                            label: l10n.webOpenAlexKey,
                            hint: l10n.webOptional,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DeepSeek extends ConsumerWidget {
  const _DeepSeek();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final config = ref.watch(assistantConfigProvider).value;
    return SettingsGroup(
      children: [
        if (config != null && sharesDeepSeekKey(config))
          SettingsTile(
            title: l10n.assistantSettingsApiKey,
            trailing: Text(
              l10n.webSameKey,
              style: context.type.rowMeta.copyWith(color: context.colors.textSecondary),
            ),
          )
        else
          _KeyRow(name: WebKeys.deepseekKey, label: l10n.assistantSettingsApiKey),
        SettingsTile(
          title: l10n.webPricing,
          external: true,
          onTap: () => launchUrl(_pricing, mode: LaunchMode.externalApplication),
        ),
      ],
    );
  }
}

/// 填一个 Key。离开输入框、按完成或离开这一页时存。
class _KeyRow extends ConsumerStatefulWidget {
  const _KeyRow({required this.name, required this.label, this.hint});

  final String name;
  final String label;
  final String? hint;

  @override
  ConsumerState<_KeyRow> createState() => _KeyRowState();
}

class _KeyRowState extends ConsumerState<_KeyRow> {
  final _text = TextEditingController();
  late final _notifier = ref.read(webKeyProvider(widget.name).notifier);
  String? _saved;

  @override
  void dispose() {
    _save();
    _text.dispose();
    super.dispose();
  }

  void _save() {
    final saved = _saved;
    final text = _text.text.trim();
    // 还没读出来，或没有改过。
    if (saved == null || text == saved) return;
    _saved = text;
    _notifier.save(text);
  }

  @override
  Widget build(BuildContext context) {
    final stored = ref.watch(webKeyProvider(widget.name));
    if (_saved == null && stored.hasValue) _text.text = _saved = stored.value ?? '';
    return SettingsInputRow(
      label: widget.label,
      controller: _text,
      hint: widget.hint,
      obscure: true,
      onChanged: () {},
      onDone: _save,
    );
  }
}
