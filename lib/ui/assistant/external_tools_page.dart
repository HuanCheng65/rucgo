import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/mcp/mcp.dart' show McpServer;
import '../../design/motion_list.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/mcp.dart';
import '../settings/settings_widgets.dart';
import 'mcp_server_page.dart';

/// 设置 › Remi › 外部工具：用户自己加的服务。
class ExternalToolsPage extends ConsumerWidget {
  const ExternalToolsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    final servers = ref.watch(mcpServersProvider).value ?? const <McpServer>[];
    return Scaffold(
      body: RucPage(
        title: l10n.externalToolsGroup,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            footer: l10n.mcpCustomNote,
            children: [
              // 加了、删了一个回到这里：那一行展开或收起，别的让位。
              RucColumnChanges(
                children: [
                  for (final server in servers)
                    SettingsTile(
                      key: ValueKey(server.id),
                      title: server.name,
                      value: server.enabled ? l10n.mcpOn : l10n.mcpOff,
                      onTap: () => push(McpServerPage(initial: server)),
                    ),
                  SettingsTile(
                    key: const ValueKey('add'),
                    title: l10n.mcpAdd,
                    onTap: () => push(const McpServerPage()),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Remi 设置里「外部工具」一行右边的取值：开着的服务有几个。
int externalToolsOn(WidgetRef ref) =>
    (ref.watch(mcpServersProvider).value ?? const <McpServer>[]).where((s) => s.enabled).length;
