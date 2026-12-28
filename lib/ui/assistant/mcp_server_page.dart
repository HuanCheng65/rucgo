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
import '../failure.dart' show errorReason;
import '../settings/settings_widgets.dart';
import '../unsaved.dart';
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
/// 新加的服务在填好地址、离开这一页或测试连接时存下，地址或令牌填好就连一次。只接远程
/// 服务（https 地址）。
class McpServerPage extends ConsumerStatefulWidget {
  const McpServerPage({super.key, this.initial, this.kept});

  /// 为空是新加。
  final McpServer? initial;

  /// 上次新加时填了一半的，没有地址就没存下。
  final ({String name, String token})? kept;

  @override
  ConsumerState<McpServerPage> createState() => _McpServerPageState();
}

class _McpServerPageState extends ConsumerState<McpServerPage> {
  late final _name = TextEditingController(text: widget.initial?.name ?? widget.kept?.name ?? '');
  late final _url = TextEditingController(text: widget.initial?.url ?? '');
  late final _token = TextEditingController(text: widget.initial?.token ?? widget.kept?.token ?? '');
  late McpServer? _server = widget.initial;
  late final _notifier = ref.read(mcpServersProvider.notifier);
  late final _hub = ref.read(mcpHubProvider);
  late List<McpToolInfo>? _tools = widget.initial == null ? null : _hub.cached(widget.initial!);
  bool _showToken = false;
  bool _testing = false;
  bool _deleted = false;
  _Test? _result;

  /// 上一次去连用的地址与令牌：没改就不重连。进来时的那组由 [_loadTools] 取。
  late (String, String) _tried = _connection;

  (String, String) get _connection => (tidyMcpUrl(_url.text), _token.text.trim());

  @override
  void initState() {
    super.initState();
    _notifier;
    _tried;
    if (widget.initial case final server? when _tools == null && server.enabled) _loadTools(server);
  }

  /// 这次打开应用还没连过它：取一遍工具，开关才摆得出来。连不上不提示，「测试连接」会说原因。
  Future<void> _loadTools(McpServer server) async {
    try {
      final tools = await _hub.tools(server);
      if (mounted) setState(() => _tools ??= tools);
    } on Object {
      return;
    }
  }

  /// 地址或令牌改完：存下，换了就连一次。
  void _connectionEdited() {
    if (!mounted) return;
    final url = tidyMcpUrl(_url.text);
    if (url != _url.text) _url.text = url;
    setState(_save);
    if (url.isEmpty || _connection == _tried || _testing) return;
    _test();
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
    final url = tidyMcpUrl(_url.text);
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
    final tried = _tried = _connection;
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
      if (!mounted) return;
      result = _TestFailed(errorReason(L10n.of(context), error));
    }
    if (!mounted) return;
    if (tried != _connection) {
      // 连的途中又改了：结果说的是原来那组，不显示，照新的再连。
      setState(() => _testing = false);
      return _connectionEdited();
    }
    setState(() {
      _testing = false;
      _result = result;
      if (tools != null) _tools = tools;
    });
  }

  /// 填了名称或令牌、没填地址就离开：没有地址存不了，留着让人接着填。
  void _left(bool didPop, Object? _) {
    final kept = (name: _name.text.trim(), token: _token.text.trim());
    if (!didPop || _deleted || _server != null || _url.text.trim().isNotEmpty) return;
    if (kept.name.isEmpty && kept.token.isEmpty) return;
    final nav = Navigator.of(context);
    offerKeepEditing(ScaffoldMessenger.of(context), L10n.of(context), () {
      if (nav.mounted) nav.push(MaterialPageRoute<void>(builder: (_) => McpServerPage(kept: kept)));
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
    return PopScope(
      onPopInvokedWithResult: _left,
      child: Scaffold(
        body: RucPage(
        title: widget.initial?.name ?? l10n.mcpAdd,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucMaybe(
                child: result == null ? null : Container(
                  width: double.infinity,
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
                onDone: _connectionEdited,
              ),
              SettingsInputRow(
                label: l10n.mcpToken,
                controller: _token,
                obscure: !_showToken,
                onChanged: () => setState(() => _result = null),
                onDone: _connectionEdited,
                trailing: IconButton(
                  tooltip: _showToken ? l10n.assistantSettingsHideKey : l10n.assistantSettingsShowKey,
                  onPressed: () => setState(() => _showToken = !_showToken),
                  icon: RucSwitcher(
                    fast: true,
                    scale: true,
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
          // 新加的服务存下、连上以后，开关与工具在原处展开。
          RucMaybe(
            child: server == null
                ? null
                : SettingsGroup(
                    children: [
                      SettingsSwitchTile(title: l10n.mcpEnabled, value: server.enabled, onChanged: _enable),
                    ],
                  ),
          ),
          RucMaybe(
            child: server == null || tools == null
                ? null
                : SettingsGroup(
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
          ),
          RucMaybe(
            child: server == null
                ? null
                : SettingsGroup(children: [SettingsTile(title: l10n.mcpDelete, destructive: true, onTap: _delete)]),
          ),
        ],
      ),
      ),
    );
  }
}
