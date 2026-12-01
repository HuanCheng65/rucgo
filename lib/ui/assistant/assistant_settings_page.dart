import 'dart:async';

import 'package:flutter/material.dart';
import 'package:dio/dio.dart' show CancelToken;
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
import '../../state/authorization.dart';
import '../../state/voice.dart';
import '../../voice/speech_client.dart';
import '../async_view.dart';
import '../settings/settings_widgets.dart';
import 'assistant_labels.dart';
import 'authorization_page.dart';
import 'voice_widgets.dart' show voiceFailure;

/// 「助手设置」：服务商、接口地址、API Key、模型，语音输入，底部测试连接。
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
    final voice = ref.watch(voiceConfigProvider);
    return switch ((config, voice)) {
      (AsyncData(:final value), AsyncData(value: final voice)) => _Form(initial: value, initialVoice: voice),
      _ => Scaffold(
          body: RucPage(
            title: l10n.assistantSettingsTitle,
            children: [
              if (config is! AsyncData)
                RucAsync(value: config, onRetry: () => ref.invalidate(assistantConfigProvider), data: (_) => const SizedBox())
              else
                RucAsync(value: voice, onRetry: () => ref.invalidate(voiceConfigProvider), data: (_) => const SizedBox()),
            ],
          ),
        ),
    };
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.initial, required this.initialVoice});

  final AssistantConfig initial;
  final VoiceConfig initialVoice;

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

/// 模型只能通过 Responses 接口调工具（OpenAI 的 GPT-6 Astra 等），这个客户端用的是
/// Chat Completions。
class _TestNeedsResponses extends _Test {
  const _TestNeedsResponses(this.message);
  final String message;
}

class _TestFailed extends _Test {
  const _TestFailed(this.message);
  final String message;
}

/// 语音识别那一项的测试结果：识别内置的一段短录音。
sealed class _VoiceTest {
  const _VoiceTest();
}

class _VoiceOk extends _VoiceTest {
  const _VoiceOk(this.ms);
  final int ms;
}

/// 通了，但那段录音没认出字。
class _VoiceEmpty extends _VoiceTest {
  const _VoiceEmpty();
}

/// 没填全（单独选的服务没填 Key、没选模型）。
class _VoiceIncomplete extends _VoiceTest {
  const _VoiceIncomplete();
}

class _VoiceFailed extends _VoiceTest {
  const _VoiceFailed(this.error);
  final Object error;
}

class _FormState extends ConsumerState<_Form> {
  late LlmProvider _provider = widget.initial.provider;
  late final _baseUrl = TextEditingController(text: widget.initial.llm.baseUrl);
  late final _apiKey = TextEditingController(text: widget.initial.llm.apiKey);
  late String _model = widget.initial.llm.model;
  late ThinkingEffort _thinking = widget.initial.llm.thinking;
  late bool _memory = widget.initial.memory;
  bool _showKey = false;
  bool _testing = false;
  _Test? _result;
  _VoiceTest? _voiceResult;

  late VoiceService _voiceService = widget.initialVoice.service;
  late final _voiceUrl = TextEditingController(text: widget.initialVoice.baseUrl);
  late final _voiceKey = TextEditingController(text: widget.initialVoice.apiKey);
  /// 为空是那一家默认的识别模型，见 [VoiceConfig.model]。
  late String? _voiceModel = widget.initialVoice.model;
  bool _showVoiceKey = false;

  /// 从服务端拉到的模型清单。没拉过、或者拉失败了是空：那时模型那一行照填的显示。
  List<String>? _models;

  /// 上一次去拉清单用的地址与 Key：没改就不重拉。
  (String, String)? _fetchedFor;

  /// 离开这一页时存：那时 ref 已经不能用了，先拿住。
  late final _notifier = ref.read(assistantConfigProvider.notifier);
  late final _voiceNotifier = ref.read(voiceConfigProvider.notifier);

  VoiceConfig get _voice => VoiceConfig(
        service: _voiceService,
        baseUrl: _voiceUrl.text,
        apiKey: _voiceKey.text,
        model: _voiceModel,
      );

  AssistantConfig get _config => AssistantConfig(
        provider: _provider,
        memory: _memory,
        llm: LlmConfig(baseUrl: _baseUrl.text, apiKey: _apiKey.text, model: _model, thinking: _thinking),
      );

  @override
  void initState() {
    super.initState();
    _notifier;
    _voiceNotifier;
    _fetchModels();
  }

  /// 拉一遍服务端的模型清单。地址和 Key 都填了才拉；同一组地址与 Key 不重拉。
  Future<void> _fetchModels() async {
    final config = _config.llm;
    final key = (config.baseUrl.trim(), config.apiKey.trim());
    if (key.$1.isEmpty || key.$2.isEmpty || key == _fetchedFor) return;
    _fetchedFor = key;
    final List<String> models;
    try {
      models = await ref.read(modelListProvider)(config);
    } on Object {
      // 拉不到清单只是少了核对的依据，不是这一页的错误：照填的显示，不提示。真不
      // 通的话「测试连接」会把服务端的原话报出来。
      return;
    }
    // 拉的途中地址或 Key 又改了：这份清单已经不对应现在的服务。
    if (!mounted || _fetchedFor != key) return;
    setState(() => _models = models);
  }

  /// 地址或 Key 改完（离开输入框、按了完成）：换了服务就重拉清单。
  void _connectionEdited() {
    // 离开这一页时输入框也会失去焦点，那时已经由 dispose 存过了。
    if (!mounted) return;
    _notifier.save(_config);
    _fetchModels();
  }

  @override
  void dispose() {
    _notifier.save(_config);
    _voiceNotifier.save(_voice);
    _baseUrl.dispose();
    _apiKey.dispose();
    _voiceUrl.dispose();
    _voiceKey.dispose();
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
      // 语音输入与对话相同时，识别模型跟着换成新服务商默认的那个。
      if (_voiceService == VoiceService.same) {
        _voiceModel = null;
        _voiceResult = null;
      }
    });
    _notifier.save(_config);
    _voiceNotifier.save(_voice);
    // 另选的核对模型是原来那家的，换了服务商就回到与助手相同。
    ref.read(authSettingsProvider.notifier).setCheckModel(null);
    _fetchModels();
  }

  void _pickVoice(VoiceService service) {
    setState(() {
      _voiceService = service;
      _voiceResult = null;
      // 自定义保留已经填的，由人自己改；别的换成那一家的地址与默认模型。
      if (service != VoiceService.custom) {
        if (service.llm case final provider?) _voiceUrl.text = provider.baseUrl;
        _voiceModel = null;
      }
      // 单独选的正好是对话那一家、还没填 Key：先填上对话的 Key。
      if (service.llm == _provider && _voiceKey.text.trim().isEmpty) _voiceKey.text = _apiKey.text;
    });
    _voiceNotifier.save(_voice);
  }

  void _voiceEdited() {
    if (!mounted) return;
    _voiceNotifier.save(_voice);
  }

  /// 此刻语音输入实际发往的服务。
  SpeechConfig get _speech => _voice.resolve(_config);

  Future<void> _pickVoiceModel() async {
    final l10n = L10n.of(context);
    final speech = _speech;
    final picked = await showRucSheet<String>(
      context: context,
      builder: (_) => _ModelSheet(
        config: LlmConfig(baseUrl: speech.baseUrl, apiKey: speech.apiKey, model: speech.model),
        current: _voice.modelFor(_provider),
        title: l10n.voiceSettingsModel,
        only: _speechModel.hasMatch,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _voiceModel = picked;
      _voiceResult = null;
    });
    _voiceNotifier.save(_voice);
  }

  /// 模型清单里哪些是识别模型：清单里对话、识别、画图的模型混在一起，按名字挑出来。
  static final _speechModel = RegExp(r'transcri|whisper|asr|speech|audio|paraformer|sensevoice', caseSensitive: false);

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

  void _setMemory(bool on) {
    setState(() => _memory = on);
    _notifier.save(_config);
  }

  void _pickThinking(ThinkingEffort effort) {
    setState(() => _thinking = effort);
    _notifier.save(_config);
  }

  Future<void> _test() async {
    final config = _config.llm;
    if (!config.complete) {
      setState(() {
        _result = const _TestFailed('');
        _voiceResult = null;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _testing = true;
      _result = null;
      _voiceResult = null;
    });
    await _notifier.save(_config);
    await _voiceNotifier.save(_voice);
    // 语音识别与对话同时测，结果分两行。
    final voice = _testVoice(_speech);
    final watch = Stopwatch()..start();
    _Test result;
    try {
      result = await testConnection(ref.read(chatModelFactoryProvider)(config))
          ? _TestOk(watch.elapsedMilliseconds)
          : const _TestNoTools();
    } on Object catch (error) {
      // 测试连接要把任何失败原样告诉人：这一页存在的意义就是看清楚哪里不通。
      if (!mounted) return;
      result = error is LlmError && needsResponsesApi(error)
          ? _TestNeedsResponses(error.message)
          : _TestFailed(replyFailure(L10n.of(context), error));
    }
    final voiceResult = await voice;
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = result;
      _voiceResult = voiceResult;
    });
  }

  /// 识别内置的一段短录音（「明天有什么课」，1.4 秒）。
  Future<_VoiceTest> _testVoice(SpeechConfig speech) async {
    if (!speech.complete) return const _VoiceIncomplete();
    final clip = await rootBundle.load('assets/agent/voice_test.wav');
    final watch = Stopwatch()..start();
    try {
      final text = await ref.read(speechTranscriberProvider)(speech, clip.buffer.asUint8List(), CancelToken());
      return text.isEmpty ? const _VoiceEmpty() : _VoiceOk(watch.elapsedMilliseconds);
    } on Object catch (error) {
      // 与对话那一项一样，把任何失败原样告诉人。
      return _VoiceFailed(error);
    }
  }

  /// 「语音输入」一组：选识别服务；与对话相同时写明用的是哪一家的接口与 Key，单独选时
  /// 填接口地址与 Key；有模型可选的给「识别模型」（DeepSeek 没有）。各行的出现与收起
  /// 用 [RucExpand]。
  List<Widget> _voiceGroup(BuildContext context, String Function(LlmProvider) providerName) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final same = _voiceService == VoiceService.same;
    final hasModel = _speech.api != SpeechApi.deepseek;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
        child: Text(l10n.voiceSettingsGroup, style: t.label),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset),
        child: Wrap(
          spacing: Gap.s,
          runSpacing: Gap.s,
          children: [
            for (final v in VoiceService.values)
              RucChip(
                label: switch (v.llm) {
                  null => l10n.voiceServiceSame,
                  final p => providerName(p),
                },
                selected: v == _voiceService,
                onPressed: () => _pickVoice(v),
              ),
          ],
        ),
      ),
      const SizedBox(height: Gap.s),
      RucGroupedItem(
        first: true,
        last: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RucExpand(
              open: same,
              builder: (context) => RucFieldRow(
                label: l10n.voiceSameLabel,
                value: l10n.voiceSameValue(providerName(_provider)),
              ),
            ),
            RucExpand(
              open: !same,
              builder: (context) => Column(
                children: [
                  _InputRow(
                    label: l10n.assistantSettingsBaseUrl,
                    controller: _voiceUrl,
                    keyboard: TextInputType.url,
                    onChanged: () => setState(() => _voiceResult = null),
                    onDone: _voiceEdited,
                  ),
                  _InputRow(
                    label: l10n.assistantSettingsApiKey,
                    controller: _voiceKey,
                    obscure: !_showVoiceKey,
                    onChanged: () => setState(() => _voiceResult = null),
                    onDone: _voiceEdited,
                    trailing: IconButton(
                      tooltip: _showVoiceKey ? l10n.assistantSettingsHideKey : l10n.assistantSettingsShowKey,
                      onPressed: () => setState(() => _showVoiceKey = !_showVoiceKey),
                      icon: RucSwitcher(
                        fast: true,
                        alignment: Alignment.center,
                        child: Icon(
                          _showVoiceKey ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                          key: ValueKey(_showVoiceKey),
                          size: 20,
                          color: c.textTertiary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            RucExpand(
              open: hasModel,
              builder: (context) => RucFieldRow(
                label: l10n.voiceSettingsModel,
                value: _voice.modelFor(_provider),
                placeholder: l10n.assistantSettingsModelNone,
                onTap: _pickVoiceModel,
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
        child: Text(l10n.voiceSettingsNote, style: t.rowMeta.copyWith(color: c.textTertiary)),
      ),
    ];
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  switch (result) {
                    _TestOk(:final ms) => Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.check_rounded, size: 18, color: c.positive),
                          const SizedBox(width: Gap.xs + 2),
                          Expanded(child: Text(l10n.assistantTestOk(ms), style: t.rowMeta.copyWith(color: c.positive))),
                        ],
                      ),
                    _TestNeedsResponses(:final message) => Text(
                        l10n.assistantTestNeedsResponses(message),
                        style: t.rowMeta.copyWith(color: c.brand),
                      ),
                    _TestNoTools() => Text(l10n.assistantTestNoTools, style: t.rowMeta.copyWith(color: c.warning)),
                    _TestFailed(:final message) => Text(
                        message.isEmpty ? l10n.assistantTestIncomplete : l10n.assistantTestFailed(message),
                        style: t.rowMeta.copyWith(color: c.brand),
                      ),
                    null => const SizedBox.shrink(),
                  },
                  if (_voiceResult case final voice?)
                    Padding(
                      padding: const EdgeInsets.only(top: Gap.xs),
                      child: switch (voice) {
                        _VoiceOk(:final ms) => Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.check_rounded, size: 18, color: c.positive),
                              const SizedBox(width: Gap.xs + 2),
                              Expanded(child: Text(l10n.voiceTestOk(ms), style: t.rowMeta.copyWith(color: c.positive))),
                            ],
                          ),
                        _VoiceEmpty() => Text(l10n.voiceTestEmpty, style: t.rowMeta.copyWith(color: c.warning)),
                        _VoiceIncomplete() => Text(l10n.voiceTestIncomplete, style: t.rowMeta.copyWith(color: c.brand)),
                        _VoiceFailed(:final error) => Text(
                            l10n.voiceTestFailed(voiceFailure(l10n, error)),
                            style: t.rowMeta.copyWith(color: c.brand),
                          ),
                      },
                    ),
                    ],
                  ),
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
                onDone: _connectionEdited,
              ),
              _InputRow(
                label: l10n.assistantSettingsApiKey,
                controller: _apiKey,
                obscure: !_showKey,
                onChanged: () => setState(() => _result = null),
                onDone: _connectionEdited,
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
                // 拉到了清单而填的模型不在里面（改名、下线了）：当作没选，不替人挑。
                value: _models?.contains(_model) ?? true ? _model : '',
                placeholder: l10n.assistantSettingsModelNone,
                onTap: _pickModel,
              ),
            ],
          ),
          ..._voiceGroup(context, providerName),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(l10n.assistantSettingsThinking, style: t.label),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final e in ThinkingEffort.values)
                  RucChip(
                    label: switch (e) {
                      ThinkingEffort.auto => l10n.assistantThinkingAuto,
                      ThinkingEffort.low => l10n.assistantThinkingLow,
                      ThinkingEffort.medium => l10n.assistantThinkingMedium,
                      ThinkingEffort.high => l10n.assistantThinkingHigh,
                    },
                    selected: e == _thinking,
                    onPressed: () => _pickThinking(e),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
            child: Text(l10n.assistantSettingsThinkingNote, style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
          SettingsGroup(
            label: l10n.assistantSettingsMemory,
            footer: l10n.assistantMemoryNote,
            children: [
              SettingsSwitchTile(title: l10n.assistantMemoryUse, value: _memory, onChanged: _setMemory),
              SettingsTile(
                title: switch (ref.watch(memoryEntriesProvider)) {
                  AsyncData(:final value) => l10n.assistantMemoryList(value.length),
                  _ => l10n.assistantMemoryListTitle,
                },
                onTap: () => showRucSheet<void>(context: context, builder: (_) => const _MemorySheet()),
              ),
            ],
          ),
          // 办理方式、始终允许、核对模型在「授权」一页里。
          SettingsGroup(
            children: [
              SettingsTile(
                title: l10n.authTitle,
                value: switch (ref.watch(authSettingsProvider)) {
                  AsyncData(:final value) => authModeName(l10n, value.mode),
                  _ => null,
                },
                onTap: () => AuthorizationPage.open(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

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

/// 服务端拒绝的原因是这个模型只能通过 Responses 接口调工具。
///
/// OpenAI 的文档写明 GPT-6 Astra、GPT-6.1 Sol 在 Chat Completions 里不能调工具，但没有
/// 给出拒绝时的错误码与原话；这里按 400 且原话提到 Responses 来认。认不出的照常按
/// 一般的失败显示原话，不会被吞掉。
bool needsResponsesApi(LlmError error) =>
    error.status == 400 && error.message.toLowerCase().contains('responses');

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
    required this.onDone,
    this.obscure = false,
    this.keyboard,
    this.trailing,
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback onChanged;

  /// 改完了：离开输入框或按了键盘上的完成。
  final VoidCallback onDone;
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
              child: Focus(
                onFocusChange: (focused) {
                  if (!focused) onDone();
                },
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
                  onSubmitted: (_) => onDone(),
                ),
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
  const _ModelSheet({required this.config, required this.current, required this.title, this.only});

  final LlmConfig config;
  final String current;
  final String title;

  /// 只列出这些（识别模型）。为空列出全部。
  final bool Function(String model)? only;

  @override
  ConsumerState<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends ConsumerState<_ModelSheet> {
  late final Future<List<String>> _models = widget.config.baseUrl.trim().isEmpty || widget.config.apiKey.trim().isEmpty
      ? Future.error(const LlmError(''))
      : ref.read(modelListProvider)(widget.config).then((all) => [
            for (final m in all)
              if (widget.only?.call(m) ?? true) m,
          ]);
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
