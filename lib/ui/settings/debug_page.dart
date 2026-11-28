import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../card/exchange_log_page.dart';
import '../session_page.dart';
import 'settings_widgets.dart';

/// 排查问题用的两个工具。平时用不上，但出了问题要发给开发者的东西都在这里。
class DebugPage extends ConsumerWidget {
  const DebugPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    void push(Widget page) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            RucPageHeader(title: l10n.settingsDebug),
            SettingsGroup(
              footer: l10n.settingsDebugFooter,
              children: [
                SettingsTile(
                  title: l10n.actionSessionDebug,
                  subtitle: l10n.settingsSessionDebugHint,
                  onTap: () => push(SessionPage(
                    store: ref.read(sessionStoreProvider),
                    manager: ref.read(sessionManagerProvider),
                  )),
                ),
                SettingsTile(
                  title: l10n.exchangesTitle,
                  subtitle: l10n.settingsExchangeLogHint,
                  onTap: () => push(const ExchangeLogPage()),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
