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
import 'assistant_settings_page.dart' show voiceServiceName;

/// 模型 › 语音输入：选识别服务；与对话相同时写明用的是哪一家的接口与 Key，单独选时
/// 填接口地址与 Key；有模型可选的给「识别模型」（DeepSeek 没有）。各行的出现与收起
/// 用 [RucExpand]。测试在模型页的「测试连接」里一并做。
///
/// 改了就存：选服务、选模型时立刻存，输入框在离开输入框或这一页时存。各服务填的分开记，
/// 换回来照旧。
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
  late final _chat = ref.read(assistantConfigProvider.notifier);

  VoiceConfig get _voice => VoiceConfig(service: _service, baseUrl: tidyBaseUrl(_url.text), apiKey: _key.text, model: _model);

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

  /// 最近点的那一个：读它上次填的要等一下，途中又点了别的，以后点的为准。
  VoiceService? _picking;

  Future<void> _pick(VoiceService service, AssistantConfig chat) async {
    _picking = service;
    if (service == _service) return;
    // 先把现在这个填的记下。
    await _notifier.save(_voice);
    final saved = await _notifier.lastFor(service);
    var key = saved?.apiKey ?? '';
    var url = saved?.baseUrl ?? service.llm?.baseUrl ?? '';
    // 没单独填过 Key、而对话用过这一家：先填上对话的。地址跟着 Key 走：对话那边填的可能是中转
    // 站，它的 Key 不能发到官方地址去。自定义的两处不一定是同一家，不填。
    if (service.llm case final provider? when key.isEmpty && service != VoiceService.custom) {
      final used = provider == chat.provider
          ? (baseUrl: chat.llm.baseUrl, apiKey: chat.llm.apiKey)
          : switch (await _chat.lastFor(provider)) {
              final last? => (baseUrl: last.baseUrl, apiKey: last.apiKey),
              null => null,
            };
      if (used != null && used.apiKey.isNotEmpty) {
        key = used.apiKey;
        url = used.baseUrl;
      }
    }
    if (!mounted || _picking != service) return;
    setState(() {
      _service = service;
      _url.text = url;
      _key.text = key;
      _model = saved?.model;
    });
    await _notifier.save(_voice);
  }

  void _edited() {
    if (!mounted) return;
    final url = tidyBaseUrl(_url.text);
    if (url != _url.text) _url.text = url;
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
                  subtitle: v == VoiceService.same ? l10n.voiceSameValue(chat.provider.label(l10n)) : null,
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
                              scale: true,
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
