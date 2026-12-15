import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/llm_client.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/voice.dart';
import '../../voice/speech_client.dart';
import '../settings/settings_widgets.dart';
import 'assistant_model_page.dart';
import 'assistant_settings_page.dart' show llmProviderName, voiceServiceName;

/// Remi › 语音输入：选识别服务；与对话相同时写明用的是哪一家的接口与 Key，单独选时
/// 填接口地址与 Key；有模型可选的给「识别模型」（DeepSeek 没有）。各行的出现与收起
/// 用 [RucExpand]。测试在模型页的「测试连接」里一并做。
///
/// 改了就存：选服务、选模型时立刻存，输入框在离开输入框或这一页时存。
class AssistantVoicePage extends ConsumerStatefulWidget {
  const AssistantVoicePage({super.key, required this.initial});

  final VoiceConfig initial;

  @override
  ConsumerState<AssistantVoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends ConsumerState<AssistantVoicePage> {
  late VoiceService _service = widget.initial.service;
  late final _url = TextEditingController(text: widget.initial.baseUrl);
  late final _key = TextEditingController(text: widget.initial.apiKey);

  /// 为空是那一家默认的识别模型，见 [VoiceConfig.model]。
  late String? _model = widget.initial.model;
  bool _showKey = false;

  /// 离开这一页时存：那时 ref 已经不能用了，先拿住。
  late final _notifier = ref.read(voiceConfigProvider.notifier);

  VoiceConfig get _voice => VoiceConfig(service: _service, baseUrl: _url.text, apiKey: _key.text, model: _model);

  @override
  void initState() {
    super.initState();
    _notifier;
  }

  @override
  void dispose() {
    _notifier.save(_voice);
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  void _pick(VoiceService service, AssistantConfig chat) {
    setState(() {
      _service = service;
      // 自定义保留已经填的，由人自己改；别的换成那一家的地址与默认模型。
      if (service != VoiceService.custom) {
        if (service.llm case final provider?) _url.text = provider.baseUrl;
        _model = null;
      }
      // 单独选的正好是对话那一家、还没填 Key：先填上对话的 Key。
      if (service.llm == chat.provider && _key.text.trim().isEmpty) _key.text = chat.llm.apiKey;
    });
    _notifier.save(_voice);
  }

  void _edited() {
    if (!mounted) return;
    _notifier.save(_voice);
  }

  Future<void> _pickModel(AssistantConfig chat) async {
    final l10n = L10n.of(context);
    final speech = _voice.resolve(chat);
    final picked = await showRucSheet<String>(
      context: context,
      builder: (_) => ModelSheet(
        config: LlmConfig(baseUrl: speech.baseUrl, apiKey: speech.apiKey, model: speech.model),
        current: _voice.modelFor(chat.provider),
        title: l10n.voiceSettingsModel,
        only: _speechModel.hasMatch,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _model = picked);
    await _notifier.save(_voice);
  }

  /// 模型清单里哪些是识别模型：清单里对话、识别、画图的模型混在一起，按名字挑出来。
  static final _speechModel = RegExp(r'transcri|whisper|asr|speech|audio|paraformer|sensevoice', caseSensitive: false);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    // 总览页进来时两份设置都已读出。
    final chat = ref.watch(assistantConfigProvider).requireValue;
    final same = _service == VoiceService.same;
    final hasModel = _voice.resolve(chat).api != SpeechApi.deepseek;
    return Scaffold(
      body: RucPage(
        title: l10n.voiceSettingsGroup,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            children: [
              for (final v in VoiceService.values)
                SettingsChoiceTile(
                  title: voiceServiceName(l10n, v),
                  subtitle: v == VoiceService.same ? l10n.voiceSameValue(llmProviderName(l10n, chat.provider)) : null,
                  selected: v == _service,
                  onTap: () => _pick(v, chat),
                ),
            ],
          ),
          RucExpand(
            open: !same || hasModel,
            builder: (context) => Padding(
              padding: const EdgeInsets.only(top: Gap.l),
              child: RucGroupedItem(
              first: true,
              last: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RucExpand(
                    open: !same,
                    builder: (context) => Column(
                      children: [
                        SettingsInputRow(
                          label: l10n.assistantSettingsBaseUrl,
                          controller: _url,
                          keyboard: TextInputType.url,
                          onChanged: () {},
                          onDone: _edited,
                        ),
                        SettingsInputRow(
                          label: l10n.assistantSettingsApiKey,
                          controller: _key,
                          obscure: !_showKey,
                          onChanged: () {},
                          onDone: _edited,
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
                      ],
                    ),
                  ),
                  RucExpand(
                    open: hasModel,
                    builder: (context) => SettingsHighlight(
                      searchKey: l10n.voiceSettingsModel,
                      child: RucFieldRow(
                        label: l10n.voiceSettingsModel,
                        value: _voice.modelFor(chat.provider),
                        placeholder: l10n.assistantSettingsModelNone,
                        onTap: () => _pickModel(chat),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
            child: Text(l10n.voiceSettingsNote, style: context.type.rowMeta.copyWith(color: c.textTertiary)),
          ),
        ],
      ),
    );
  }
}
