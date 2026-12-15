import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/mcp/mcp.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/mcp.dart';
import '../settings/settings_widgets.dart';
import 'assistant_model_page.dart' show SettingsInputRow;

sealed class _Test {
  const _Test();
}

class _TestOk extends _Test {
  const _TestOk(this.count);
  final int count;
}

class _TestFailed extends _Test {
  const _TestFailed(this.message);
  final String message;
}

class _TestIncomplete extends _Test {
  const _TestIncomplete();
}

/// Remi › 外部工具里的一个 MCP 服务：名称、地址、令牌、启用，连上后逐个开关工具。
///
/// 新加的服务在填好地址、离开这一页或测试连接时存下。只接远程服务（https 地址）。
class McpServerPage extends ConsumerStatefulWidget {
  const McpServerPage({super.key, this.initial});

  /// 为空是新加。
  final McpServer? initial;

  @override
  ConsumerState<McpServerPage> createState() => _McpServerPageState();
}

class _McpServerPageState extends ConsumerState<McpServerPage> {
  late final _name = TextEditingController(text: widget.initial?.name ?? '');
  late final _url = TextEditingController(text: widget.initial?.url ?? '');
  late final _token = TextEditingController(text: widget.initial?.token ?? '');
  late McpServer? _server = widget.initial;
  late final _notifier = ref.read(mcpServersProvider.notifier);
  late final _hub = ref.read(mcpHubProvider);
  late List<McpToolInfo>? _tools = widget.initial == null ? null : _hub.cached(widget.initial!);
  bool _showToken = false;
  bool _testing = false;
  bool _deleted = false;
  _Test? _result;

  @override
  void initState() {
    super.initState();
    _notifier;
  }

  @override
  void dispose() {
    if (!_deleted) _save();
    _name.dispose();
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  /// 地址填了才存。名字没填用地址的主机名。
  McpServer? _save() {
    final url = _url.text.trim();
    if (url.isEmpty) return _server;
    final host = Uri.tryParse(url)?.host ?? url;
    final name = _name.text.trim().isEmpty ? host : _name.text.trim();
    final token = _token.text.trim();
    final current = _server;
    final McpServer next;
    if (current == null) {
      final taken = {for (final s in _notifier.current) s.prefix, 'amap'};
      next = McpServer(
        id: '${DateTime.now().microsecondsSinceEpoch}',
        name: name,
        url: url,
        prefix: McpServer.prefixFor(url, taken),
        token: token.isEmpty ? null : token,
      );
    } else {
      next = McpServer(
        id: current.id,
        name: name,
        url: url,
        prefix: current.prefix,
        token: token.isEmpty ? null : token,
        enabled: current.enabled,
        off: current.off,
      );
      if (next.toJson().toString() == current.toJson().toString()) return current;
    }
    _server = next;
    _notifier.put(next);
    return next;
  }

  Future<void> _test() async {
    final server = _save();
    if (server == null) {
      setState(() => _result = const _TestIncomplete());
      return;
    }
    setState(() {
      _testing = true;
      _result = null;
    });
    _Test result;
    List<McpToolInfo>? tools;
    try {
      tools = await _hub.tools(server, refresh: true);
      result = _TestOk(tools.length);
    } on McpFailure catch (error) {
      result = _TestFailed(error.message);
    } on Object catch (error) {
      result = _TestFailed('$error');
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = result;
      if (tools != null) _tools = tools;
    });
  }

  void _toggle(McpToolInfo tool, bool on) {
    final server = _server;
    if (server == null) return;
    final off = {...server.off};
    if (on) {
      off.remove(tool.name);
    } else {
      off.add(tool.name);
    }
    setState(() => _server = server.copyWith(off: off));
    _notifier.put(_server!);
  }

  void _enable(bool on) {
    final server = _save();
    if (server == null) return;
    setState(() => _server = server.copyWith(enabled: on));
    _notifier.put(_server!);
  }

  Future<void> _delete() async {
    final l10n = L10n.of(context);
    final server = _server;
    if (server == null) {
      _deleted = true;
      Navigator.of(context).pop();
      return;
    }
    final go = await showRucConfirm(
      context,
      title: l10n.mcpDelete,
      body: l10n.mcpDeleteBody(server.name),
      confirm: l10n.mcpDelete,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!go || !mounted) return;
    _deleted = true;
    await _notifier.remove(server.id);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final result = _result;
    final server = _server;
    final tools = _tools;
    return Scaffold(
      body: RucPage(
        title: widget.initial?.name ?? l10n.mcpAdd,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucExpand(
                open: result != null,
                builder: (context) => Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
                  child: switch (result) {
                    _TestOk(:final count) => Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.check_rounded, size: 18, color: c.positive),
                          const SizedBox(width: Gap.xs + 2),
                          Expanded(child: Text(l10n.mcpTestOk(count), style: t.rowMeta.copyWith(color: c.positive))),
                        ],
                      ),
                    _TestFailed(:final message) =>
                      Text(l10n.amapTestFailed(message), style: t.rowMeta.copyWith(color: c.brand)),
                    _TestIncomplete() => Text(l10n.mcpTestNoUrl, style: t.rowMeta.copyWith(color: c.warning)),
                    null => const SizedBox.shrink(),
                  },
                ),
              ),
              RucButton(label: l10n.amapTest, primary: true, busy: _testing, onPressed: _test),
            ],
          ),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xl),
        children: [
          SettingsGroup(
            first: true,
            footer: l10n.mcpConnectionNote,
            children: [
              SettingsInputRow(label: l10n.mcpName, controller: _name, onChanged: () {}, onDone: () => setState(_save)),
              SettingsInputRow(
                label: l10n.mcpUrl,
                controller: _url,
                keyboard: TextInputType.url,
                onChanged: () => setState(() => _result = null),
                onDone: () => setState(_save),
              ),
              SettingsInputRow(
                label: l10n.mcpToken,
                controller: _token,
                obscure: !_showToken,
                onChanged: () => setState(() => _result = null),
                onDone: () => setState(_save),
                trailing: IconButton(
                  tooltip: _showToken ? l10n.assistantSettingsHideKey : l10n.assistantSettingsShowKey,
                  onPressed: () => setState(() => _showToken = !_showToken),
                  icon: RucSwitcher(
                    fast: true,
                    alignment: Alignment.center,
                    child: Icon(
                      _showToken ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      key: ValueKey(_showToken),
                      size: 20,
                      color: c.textTertiary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (server != null)
            SettingsGroup(
              children: [
                SettingsSwitchTile(title: l10n.mcpEnabled, value: server.enabled, onChanged: _enable),
              ],
            ),
          if (server != null && tools != null)
            SettingsGroup(
              label: l10n.mcpTools(tools.length),
              footer: l10n.mcpToolsNote,
              children: [
                if (tools.isEmpty)
                  SettingsTile(title: l10n.mcpNoTools)
                else
                  for (final tool in tools)
                    SettingsSwitchTile(
                      title: tool.title ?? tool.name,
                      subtitle: tool.readOnly ? l10n.mcpToolReadOnly : l10n.mcpToolConfirm,
                      value: !server.off.contains(tool.name),
                      onChanged: server.enabled ? (on) => _toggle(tool, on) : null,
                    ),
              ],
            ),
          if (server != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, 0),
              child: RucButton(label: l10n.mcpDelete, onPressed: _delete),
            ),
        ],
      ),
    );
  }
}
