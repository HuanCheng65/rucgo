import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/chat.dart';
import '../../agent/llm_client.dart';
import '../../agent/sse.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../async_view.dart';
import '../settings/settings_widgets.dart';
import 'assistant_labels.dart';

/// 「助手设置」：服务商、接口地址、API Key、模型，底部测试连接。
///
/// 改了就存：选服务商、选模型时立刻存，输入框在离开这一页或测试连接前存。
class AssistantSettingsPage extends ConsumerWidget {
  const AssistantSettingsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const AssistantSettingsPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final config = ref.watch(assistantConfigProvider);
    return switch (config) {
      AsyncData(:final value) => _Form(initial: value),
      _ => Scaffold(
          body: RucPage(
            title: l10n.assistantSettingsTitle,
            children: [
              RucAsync(value: config, onRetry: () => ref.invalidate(assistantConfigProvider), data: (_) => const SizedBox()),
            ],
          ),
        ),
    };
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.initial});

  final AssistantConfig initial;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

/// 测试连接的结果。
sealed class _Test {
  const _Test();
}

class _TestOk extends _Test {
  const _TestOk(this.ms);
  final int ms;
}

class _TestNoTools extends _Test {
  const _TestNoTools();
}

class _TestFailed extends _Test {
  const _TestFailed(this.message);
  final String message;
}

class _FormState extends ConsumerState<_Form> {
  late LlmProvider _provider = widget.initial.provider;
  late final _baseUrl = TextEditingController(text: widget.initial.llm.baseUrl);
  late final _apiKey = TextEditingController(text: widget.initial.llm.apiKey);
  late String _model = widget.initial.llm.model;
  bool _showKey = false;
  bool _testing = false;
  _Test? _result;

  /// 离开这一页时存：那时 ref 已经不能用了，先拿住。
  late final _notifier = ref.read(assistantConfigProvider.notifier);

  AssistantConfig get _config => AssistantConfig(
        provider: _provider,
        llm: LlmConfig(baseUrl: _baseUrl.text, apiKey: _apiKey.text, model: _model),
      );

  @override
  void initState() {
    super.initState();
    _notifier;
  }

  @override
  void dispose() {
    _notifier.save(_config);
    _baseUrl.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  void _pickProvider(LlmProvider provider) {
    setState(() {
      _provider = provider;
      _result = null;
      // 自定义保留已经填的，由人自己改。
      if (provider != LlmProvider.custom) {
        _baseUrl.text = provider.baseUrl;
        _model = provider.model;
      }
    });
    _notifier.save(_config);
  }

  Future<void> _pickModel() async {
    final l10n = L10n.of(context);
    final picked = await showRucSheet<String>(
      context: context,
      builder: (_) => _ModelSheet(config: _config.llm, current: _model, title: l10n.assistantModelSheetTitle),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _model = picked;
      _result = null;
    });
    _notifier.save(_config);
  }

  Future<void> _test() async {
    final config = _config.llm;
    if (!config.complete) {
      setState(() => _result = const _TestFailed(''));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _testing = true;
      _result = null;
    });
    await _notifier.save(_config);
    final watch = Stopwatch()..start();
    _Test result;
    try {
      result = await testConnection(ref.read(chatModelFactoryProvider)(config))
          ? _TestOk(watch.elapsedMilliseconds)
          : const _TestNoTools();
    } on Object catch (error) {
      // 测试连接要把任何失败原样告诉人：这一页存在的意义就是看清楚哪里不通。
      if (!mounted) return;
      result = _TestFailed(replyFailure(L10n.of(context), error));
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final result = _result;
    String providerName(LlmProvider p) => switch (p) {
          LlmProvider.openai => l10n.assistantProviderOpenai,
          LlmProvider.deepseek => l10n.assistantProviderDeepseek,
          LlmProvider.qwen => l10n.assistantProviderQwen,
          LlmProvider.custom => l10n.assistantProviderCustom,
        };
    return Scaffold(
      body: RucPage(
        title: l10n.assistantSettingsTitle,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          // 结果在按钮正上方原地展开：刚点完的人眼睛就在这里。
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucExpand(
                open: result != null,
                builder: (context) => Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
                  child: switch (result) {
                    _TestOk(:final ms) => Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.check_rounded, size: 18, color: c.positive),
                          const SizedBox(width: Gap.xs + 2),
                          Expanded(child: Text(l10n.assistantTestOk(ms), style: t.rowMeta.copyWith(color: c.positive))),
                        ],
                      ),
                    _TestNoTools() => Text(l10n.assistantTestNoTools, style: t.rowMeta.copyWith(color: c.warning)),
                    _TestFailed(:final message) => Text(
                        message.isEmpty ? l10n.assistantTestIncomplete : l10n.assistantTestFailed(message),
                        style: t.rowMeta.copyWith(color: c.brand),
                      ),
                    null => const SizedBox.shrink(),
                  },
                ),
              ),
              RucButton(label: l10n.assistantSettingsTest, primary: true, busy: _testing, onPressed: _test),
            ],
          ),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.s),
            child: Text(l10n.assistantSettingsProvider, style: t.label),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final p in LlmProvider.values)
                  RucChip(label: providerName(p), selected: p == _provider, onPressed: () => _pickProvider(p)),
              ],
            ),
          ),
          SettingsGroup(
            label: l10n.assistantSettingsConnection,
            footer: l10n.assistantSettingsNote,
            children: [
              _InputRow(
                label: l10n.assistantSettingsBaseUrl,
                controller: _baseUrl,
                keyboard: TextInputType.url,
                onChanged: () => setState(() => _result = null),
              ),
              _InputRow(
                label: l10n.assistantSettingsApiKey,
                controller: _apiKey,
                obscure: !_showKey,
                onChanged: () => setState(() => _result = null),
                trailing: IconButton(
                  tooltip: _showKey ? l10n.assistantSettingsHideKey : l10n.assistantSettingsShowKey,
                  onPressed: () => setState(() => _showKey = !_showKey),
                  icon: RucSwitcher(
                    fast: true,
                    alignment: Alignment.center,
                    child: Icon(
                      _showKey ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      key: ValueKey(_showKey),
                      size: 20,
                      color: c.textTertiary,
                    ),
                  ),
                ),
              ),
              RucFieldRow(
                label: l10n.assistantSettingsModel,
                value: _model,
                placeholder: l10n.assistantSettingsModelNone,
                onTap: _pickModel,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 发一个带测试工具的请求：通了而且模型调用了那个工具，返回真；通了但模型只回了
/// 文字，返回假；不通就把错误抛出来。
Future<bool> testConnection(ChatModel model) async {
  const ping = ToolSpec(
    name: 'ping',
    description: '测试连接时必须调用的工具。',
    parameters: {'type': 'object', 'properties': {}},
  );
  final events = model.stream(
    const [
      ChatMessage.system('这是一次连接测试。请直接调用 ping 工具，不要回复文字。'),
      ChatMessage.user('测试'),
    ],
    const [ping],
    // 测试不会被中途停下。
    cancelled: Completer<void>().future,
  );
  await for (final event in events) {
    if (event case TurnEnd(:final toolCalls)) return toolCalls.any((c) => c.name == ping.name);
  }
  throw const LlmError('模型服务的回复没有结束就断开了');
}

/// 一行输入：左边名字，右边输入框（等宽字），可带一个尾巴（显示 API Key）。
class _InputRow extends StatelessWidget {
  const _InputRow({
    required this.label,
    required this.controller,
    required this.onChanged,
    this.obscure = false,
    this.keyboard,
    this.trailing,
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback onChanged;
  final bool obscure;
  final TextInputType? keyboard;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: Padding(
        padding: EdgeInsets.only(left: Gap.l, right: trailing == null ? Gap.l : Gap.xs),
        child: Row(
          children: [
            Text(label, style: t.rowTitle),
            const SizedBox(width: Gap.l),
            Expanded(
              child: TextField(
                controller: controller,
                obscureText: obscure,
                keyboardType: keyboard,
                autocorrect: false,
                enableSuggestions: false,
                textAlign: TextAlign.right,
                inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'\s'))],
                onChanged: (_) => onChanged(),
                style: t.body.copyWith(color: c.textSecondary),
                decoration: const InputDecoration.collapsed(hintText: ''),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// 选模型：列出服务端的模型清单；取不到或是空的，就让人自己填。
class _ModelSheet extends ConsumerStatefulWidget {
  const _ModelSheet({required this.config, required this.current, required this.title});

  final LlmConfig config;
  final String current;
  final String title;

  @override
  ConsumerState<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends ConsumerState<_ModelSheet> {
  late final Future<List<String>> _models = widget.config.baseUrl.trim().isEmpty || widget.config.apiKey.trim().isEmpty
      ? Future.error(const LlmError(''))
      : ref.read(modelListProvider)(widget.config);
  late final _manual = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _manual.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return FutureBuilder<List<String>>(
      future: _models,
      builder: (context, snapshot) {
        final models = snapshot.data;
        if (snapshot.connectionState != ConnectionState.done) {
          return RucSheetFrame(title: widget.title, children: [RucMessage.loading()]);
        }
        if (models != null && models.isNotEmpty) {
          return RucSheetFrame(
            title: widget.title,
            body: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.xs),
              itemCount: models.length,
              itemBuilder: (context, i) => RucSheetGroupItem(
                first: i == 0,
                last: i == models.length - 1,
                child: RucSheetOption(
                  label: models[i],
                  selected: models[i] == widget.current,
                  onTap: () => Navigator.of(context).pop(models[i]),
                ),
              ),
            ),
          );
        }
        final error = snapshot.error;
        final note = switch (error) {
          LlmError(message: '') || null => l10n.assistantModelEmpty,
          final error => l10n.assistantModelListFailed(replyFailure(l10n, error)),
        };
        return RucSheetFrame(
          title: widget.title,
          action: ListenableBuilder(
            listenable: _manual,
            builder: (context, _) => RucButton(
              label: l10n.actionDone,
              primary: true,
              onPressed: _manual.text.trim().isEmpty ? null : () => Navigator.of(context).pop(_manual.text.trim()),
            ),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
              child: Text(note, style: t.rowMeta),
            ),
            Container(
              height: 52,
              padding: const EdgeInsets.symmetric(horizontal: Gap.l),
              alignment: Alignment.centerLeft,
              decoration: ShapeDecoration(
                color: c.surfaceMuted,
                shape: rucShape(Radii.concentric(Radii.sheet, Gap.m)),
              ),
              child: TextField(
                controller: _manual,
                autofocus: true,
                autocorrect: false,
                style: t.rowTitle,
                decoration: InputDecoration.collapsed(
                  hintText: l10n.assistantModelManual,
                  hintStyle: t.rowTitle.copyWith(color: c.textTertiary),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
