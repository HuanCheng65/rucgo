import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/campus/images.dart';
import '../../agent/chat.dart';
import '../../agent/llm_client.dart';
import '../../agent/model_usage.dart';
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
import 'assistant_settings_page.dart' show voiceServiceName;
import 'assistant_voice_page.dart';
import 'voice_widgets.dart' show voiceFailure;
import 'usage_page.dart';

/// 设置 › 模型：等两份设置读出来再显示 [AssistantModelPage]。
///
/// Remi、迷你应用、整理待办、待处理邮件与语音输入都用这里的服务，所以不放在 Remi 下面。
/// 各处提示还没配模型、语音没配好时也直接进这一页。
class ModelSettingsPage extends ConsumerWidget {
  const ModelSettingsPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ModelSettingsPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chat = ref.watch(assistantConfigProvider);
    final voice = ref.watch(voiceConfigProvider);
    // 存的途中也留着这一页：填了一半的不能丢。
    if (chat.value case final config? when voice.hasValue) return AssistantModelPage(initial: config);
    return Scaffold(
      body: RucPage(
        title: L10n.of(context).assistantSettingsModel,
        children: [
          if (chat.hasValue)
            RucAsync(value: voice, onRetry: () => ref.invalidate(voiceConfigProvider), data: (_) => const SizedBox())
          else
            RucAsync(value: chat, onRetry: () => ref.invalidate(assistantConfigProvider), data: (_) => const SizedBox()),
        ],
      ),
    );
  }
}

/// 模型页的内容：服务商、接口地址、API Key、模型、图片理解、语音识别服务，底部测试连接。
///
/// 改了就存：选服务商、选模型时立刻存，输入框在离开这一页或测试连接前存。各服务商填的
/// 分开记，换回来照旧。三项填齐、又没测过，自动测一次。
///
/// 测试连接同时识别一段内置的短录音，测的是语音输入此刻实际用的服务；连上了再发一张写着
/// 数字的小图检测图片理解，记下结果。各项结果分行。
class AssistantModelPage extends ConsumerStatefulWidget {
  const AssistantModelPage({super.key, required this.initial});

  /// 进来时的设置。思考与记忆不在这一页改，存的时候原样带上。
  final AssistantConfig initial;

  @override
  ConsumerState<AssistantModelPage> createState() => _ModelPageState();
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

/// 图片理解那一项的测试结果。
sealed class _ImageTest {
  const _ImageTest();
}

class _ImageOk extends _ImageTest {
  const _ImageOk();
}

class _ImageNo extends _ImageTest {
  const _ImageNo();
}

class _ImageFailed extends _ImageTest {
  const _ImageFailed(this.message);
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

class _ModelPageState extends ConsumerState<AssistantModelPage> {
  late LlmProvider _provider = widget.initial.provider;
  late final _baseUrl = TextEditingController(text: widget.initial.llm.baseUrl);
  late final _apiKey = TextEditingController(text: widget.initial.llm.apiKey);
  late String _model = widget.initial.llm.model;
  bool _showKey = false;
  bool _testing = false;

  /// 测过的几组地址、Key 与模型，不再自动测。进来时的那组一直在用，也算。
  late final _tested = {_connection};
  _Test? _result;
  _VoiceTest? _voiceResult;
  _ImageTest? _imageResult;

  /// 从服务端拉到的模型清单。没拉过、或者拉失败了是空：那时模型那一行照填的显示。
  List<String>? _models;

  /// 上一次去拉清单用的地址与 Key：没改就不重拉。
  (String, String)? _fetchedFor;

  /// 离开这一页时存：那时 ref 已经不能用了，先拿住。
  late final _notifier = ref.read(assistantConfigProvider.notifier);
  late final _voiceNotifier = ref.read(voiceConfigProvider.notifier);

  AssistantConfig get _config => AssistantConfig(
        provider: _provider,
        llm: LlmConfig(
            baseUrl: tidyBaseUrl(_baseUrl.text), apiKey: _apiKey.text, model: _model, thinking: widget.initial.llm.thinking, provider: _provider.id),
      );

  (String, String, String) get _connection {
    final LlmConfig(:baseUrl, :apiKey, :model) = _config.llm;
    return (baseUrl, apiKey.trim(), model.trim());
  }

  @override
  void initState() {
    super.initState();
    _notifier;
    _voiceNotifier;
    _tested;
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
    } on Object catch (error) {
      // Key 被拒是填错了，马上说。别的原因拉不到清单只是少了核对的依据，不是这一页的错误：
      // 照填的显示，不提示。真不通的话「测试连接」会把服务端的原话报出来。
      if (error case LlmError(status: 401 || 403) when mounted && _fetchedFor == key) {
        setState(() => _result = _TestFailed(replyFailure(L10n.of(context), error)));
      }
      return;
    }
    // 拉的途中地址或 Key 又改了：这份清单已经不对应现在的服务。
    if (!mounted || _fetchedFor != key) return;
    setState(() => _models = models);
  }

  /// 地址或 Key 改完（离开输入框、按了完成）：换了服务就重拉清单，再看要不要自动测。
  void _connectionEdited() {
    // 离开这一页时输入框也会失去焦点，那时已经由 dispose 存过了。
    if (!mounted) return;
    _showTidied();
    _notifier.save(_config);
    _checkConnection();
  }

  /// 输入框里写成实际用的地址。
  void _showTidied() {
    final url = tidyBaseUrl(_baseUrl.text);
    if (url != _baseUrl.text) _baseUrl.text = url;
  }

  /// 换了连接以后：拉清单，三项都齐、这组又没测过的，替人测一次。
  Future<void> _checkConnection() async {
    await _fetchModels();
    if (!mounted || _testing || _result != null) return;
    if (!_config.llm.complete || _tested.contains(_connection)) return;
    // 清单里没有的模型那一行显示成没选，等选了再测。
    if (!(_models?.contains(_model) ?? true)) return;
    await _test();
  }

  @override
  void dispose() {
    _notifier.save(_config);
    _baseUrl.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  /// 最近点的那一家：读它上次填的要等一下，途中又点了别家的，以后点的为准。
  LlmProvider? _picking;

  Future<void> _pickProvider(LlmProvider provider) async {
    _picking = provider;
    if (provider == _provider) return;
    // 先把现在这家填的记下。
    await _notifier.save(_config);
    final saved = await _notifier.lastFor(provider);
    if (!mounted || _picking != provider) return;
    setState(() {
      _provider = provider;
      _clearResults();
      _models = null;
      _fetchedFor = null;
      _baseUrl.text = saved?.baseUrl ?? provider.baseUrl;
      _apiKey.text = saved?.apiKey ?? '';
      _model = saved?.model ?? provider.model;
    });
    await _notifier.save(_config);
    if (!mounted) return;
    // 语音输入与对话相同时，识别模型跟着换成新服务商默认的那个。
    final voice = ref.read(voiceConfigProvider).requireValue;
    if (voice.service == VoiceService.same) {
      setState(() => _voiceResult = null);
      unawaited(_voiceNotifier.save(VoiceConfig(service: voice.service, baseUrl: voice.baseUrl, apiKey: voice.apiKey)));
    }
    // 另选的核对模型是原来那家的，换了服务商就回到与助手相同。
    unawaited(ref.read(authSettingsProvider.notifier).setCheckModel(null));
    unawaited(_checkConnection());
  }

  void _clearResults() {
    _result = null;
    _voiceResult = null;
    _imageResult = null;
  }

  Future<void> _pickModel() async {
    final l10n = L10n.of(context);
    final picked = await showRucSheet<String>(
      context: context,
      builder: (_) => ModelSheet(config: _config.llm, current: _model, title: l10n.assistantModelSheetTitle),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _model = picked;
      _clearResults();
    });
    await _notifier.save(_config);
    unawaited(_checkConnection());
  }

  Future<void> _test() async {
    _showTidied();
    final config = _config.llm;
    final connection = _connection;
    if (!config.complete) {
      setState(() {
        _result = const _TestFailed('');
        _voiceResult = null;
        _imageResult = null;
      });
      return;
    }
    _tested.add(connection);
    setState(() {
      _testing = true;
      _clearResults();
    });
    await _notifier.save(_config);
    // 语音识别与对话同时测，结果分两行。测的是语音输入此刻实际发往的服务。
    final voice = _testVoice(ref.read(voiceConfigProvider).requireValue.resolve(_config));
    final model = ref.read(chatModelFactoryProvider)(config.forUse(ModelUseKind.test));
    final watch = Stopwatch()..start();
    _Test result;
    try {
      result = await testConnection(model) ? _TestOk(watch.elapsedMilliseconds) : const _TestNoTools();
    } on Object catch (error) {
      // 测试连接要把任何失败原样告诉人：这一页存在的意义就是看清楚哪里不通。
      if (!mounted) return;
      result = error is LlmError && needsResponsesApi(error)
          ? _TestNeedsResponses(error.message)
          : _TestFailed(replyFailure(L10n.of(context), error));
    }
    // 连上了才测图片理解；测出来的记下，对话里按它决定发不发图。
    _ImageTest? imageResult;
    if (result is _TestOk || result is _TestNoTools) {
      final store = ref.read(imageInputStoreProvider);
      try {
        final sees = await testImageInput(model);
        await store.set(config, sees ? ImageInput.supported : ImageInput.unsupported);
        imageResult = sees ? const _ImageOk() : const _ImageNo();
      } on Object catch (error) {
        if (!mounted) return;
        imageResult = _ImageFailed(replyFailure(L10n.of(context), error));
      }
    }
    final voiceResult = await voice;
    if (!mounted) return;
    if (connection != _connection) {
      // 测的途中改了设置：结果说的是原来那组，不显示，照新的再看一遍。
      setState(() => _testing = false);
      return _checkConnection();
    }
    setState(() {
      _testing = false;
      _result = result;
      _imageResult = imageResult;
      _voiceResult = voiceResult;
    });
  }

  /// 手动改图片理解：检测不准时（服务端不报错却看不到图，或者反过来）由人自己定。
  Future<void> _pickImageInput() async {
    final l10n = L10n.of(context);
    final store = ref.read(imageInputStoreProvider);
    final config = _config.llm;
    final current = store.of(config);
    final picked = await showRucSheet<ImageInput>(
      context: context,
      builder: (context) => RucSheetFrame(
        title: l10n.assistantSettingsImageInput,
        children: [
          for (final (i, option) in const [ImageInput.supported, ImageInput.unsupported].indexed)
            RucSheetGroupItem(
              first: i == 0,
              last: i == 1,
              child: RucSheetOption(
                label: imageInputName(l10n, option),
                selected: option == current,
                onTap: () => Navigator.of(context).pop(option),
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    await store.set(config, picked);
    if (!mounted) return;
    setState(() => _imageResult = null);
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

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final result = _result;
    final voice = ref.watch(voiceConfigProvider).requireValue;
    return Scaffold(
      body: RucPage(
        title: l10n.assistantSettingsModel,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          // 结果在按钮正上方原地展开：刚点完的人眼睛就在这里。
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucMaybe(
                child: result == null ? null : Padding(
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
                  },
                  if (_imageResult case final image?)
                    Padding(
                      padding: const EdgeInsets.only(top: Gap.xs),
                      child: switch (image) {
                        _ImageOk() => Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.check_rounded, size: 18, color: c.positive),
                              const SizedBox(width: Gap.xs + 2),
                              Expanded(child: Text(l10n.assistantTestImageOk, style: t.rowMeta.copyWith(color: c.positive))),
                            ],
                          ),
                        _ImageNo() => Text(l10n.assistantTestImageNo, style: t.rowMeta.copyWith(color: c.warning)),
                        _ImageFailed(:final message) =>
                          Text(l10n.assistantTestImageFailed(message), style: t.rowMeta.copyWith(color: c.brand)),
                      },
                    ),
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
              RucButton(
                label: l10n.assistantSettingsTest,
                primary: true,
                busy: _testing,
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  _test();
                },
              ),
            ],
          ),
        ),
        padding: const EdgeInsets.only(bottom: Gap.xl),
        children: [
          const SettingsGroup(first: true, children: [UsageTile()]),
          SettingsHighlight(
            searchKey: l10n.assistantSettingsProvider,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
              child: Text(l10n.assistantSettingsProvider, style: t.label),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              children: [
                for (final p in ref.watch(llmProvidersProvider))
                  RucChip(label: p.label(l10n), selected: p == _provider, onPressed: () => _pickProvider(p)),
              ],
            ),
          ),
          SettingsGroup(
            label: l10n.assistantSettingsConnection,
            footer: l10n.assistantSettingsNote,
            children: [
              SettingsInputRow(
                label: l10n.assistantSettingsBaseUrl,
                controller: _baseUrl,
                keyboard: TextInputType.url,
                onChanged: () => setState(_clearResults),
                onDone: _connectionEdited,
              ),
              SettingsInputRow(
                label: l10n.assistantSettingsApiKey,
                controller: _apiKey,
                obscure: !_showKey,
                onChanged: () => setState(_clearResults),
                onDone: _connectionEdited,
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
              SettingsHighlight(
                searchKey: l10n.assistantSettingsModel,
                child: RucFieldRow(
                label: l10n.assistantSettingsModel,
                // 拉到了清单而填的模型不在里面（改名、下线了）：当作没选，不替人挑。
                value: _models?.contains(_model) ?? true ? _model : '',
                placeholder: l10n.assistantSettingsModelNone,
                onTap: _pickModel,
              ),
              ),
              SettingsHighlight(
                searchKey: l10n.assistantSettingsImageInput,
                child: RucFieldRow(
                  label: l10n.assistantSettingsImageInput,
                  value: imageInputName(l10n, ref.read(imageInputStoreProvider).of(_config.llm)),
                  onTap: _pickImageInput,
                ),
              ),
            ],
          ),
          SettingsGroup(
            label: l10n.voiceSettingsGroup,
            children: [
              SettingsTile(
                title: l10n.voiceSettingsService,
                value: voiceServiceName(l10n, voice.service),
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => AssistantVoicePage(initial: voice))),
              ),
            ],
          ),
        ],
      ),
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

/// 发一张写着随机两位数的小图，请模型只回答那个数：答对了返回真；答错了、或者服务端
/// 以 400 拒收图片，返回假；别的错误抛出来。
Future<bool> testImageInput(ChatModel model, {Random? random}) async {
  final number = 10 + (random ?? Random()).nextInt(90);
  final events = model.stream(
    [
      ChatMessage.attached([
        const TextPart('这是一次连接测试。图片里写着一个两位数，只回答这个数字。'),
        ImagePart('data:image/png;base64,${base64Encode(numberImage(number))}'),
      ]),
    ],
    const [],
    // 测试不会被中途停下。
    cancelled: Completer<void>().future,
  );
  final text = StringBuffer();
  try {
    await for (final event in events) {
      switch (event) {
        case TextDelta(text: final piece):
          text.write(piece);
        case TurnEnd():
          return text.toString().contains('$number');
        case ReasoningDelta() || ToolCallsBegun() || ToolCallWriting() || StreamRestarted():
          break;
      }
    }
  } on LlmError catch (error) {
    // 同一个服务刚刚连通，这次只多了一张图：400 就是不收图片。
    if (error.status == 400) return false;
    rethrow;
  }
  throw const LlmError('模型服务的回复没有结束就断开了');
}

/// 图片理解的取值在界面上的叫法。
String imageInputName(L10n l10n, ImageInput value) => switch (value) {
      ImageInput.supported => l10n.assistantImageInputYes,
      ImageInput.unsupported => l10n.assistantImageInputNo,
      ImageInput.unknown => l10n.assistantImageInputUnknown,
    };

/// 设置里的一行输入：左边名字，右边裸编辑区；点整行都能聚焦。
class SettingsInputRow extends StatefulWidget {
  const SettingsInputRow({
    super.key,
    required this.label,
    required this.controller,
    required this.onChanged,
    required this.onDone,
    this.obscure = false,
    this.keyboard,
    this.trailing,
    this.hint,
    this.suffix,
    this.labelWidth,
    this.maxLength,
    this.freeText = false,
    this.focusNode,
    this.action,
    this.onSubmitted,
  });

  final String label;
  final TextEditingController controller;
  final VoidCallback onChanged;

  /// 改完了：离开输入框或按了键盘上的完成。
  final VoidCallback onDone;
  final bool obscure;
  final TextInputType? keyboard;
  final Widget? trailing;

  /// 没填时的提示，默认「请输入」。
  final String? hint;

  /// 接在输入后面、改不了的一段（邮箱地址的 @ 后面）。
  final String? suffix;

  /// 给了就把名字排成这么宽的一列、输入靠左：一组里连着几行要对齐着填时用。
  final double? labelWidth;
  final int? maxLength;

  /// 能不能打空格。地址与密钥这类不能，默认不能。
  final bool freeText;

  /// 外面要把光标移过来时给一个；不给就自己建。
  final FocusNode? focusNode;

  /// 键盘右下角那个键是什么。
  final TextInputAction? action;

  /// 按了键盘右下角那个键。与 [onDone] 分开：离开输入框不算按了它。
  final VoidCallback? onSubmitted;

  @override
  State<SettingsInputRow> createState() => _SettingsInputRowState();
}

class _SettingsInputRowState extends State<SettingsInputRow> {
  late final _focus = widget.focusNode ?? FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    if (!_focus.hasFocus) widget.onDone();
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    if (widget.focusNode == null) _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return SettingsHighlight(
      searchKey: widget.label,
      child: InkWell(
        onTap: _focus.requestFocus,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: EdgeInsets.only(left: Gap.l, right: widget.trailing == null ? Gap.l : Gap.xs),
            child: Row(
              children: [
                if (widget.labelWidth case final double width)
                  SizedBox(width: width, child: Text(widget.label, style: t.rowTitle))
                else
                  Text(widget.label, style: t.rowTitle),
                SizedBox(width: widget.labelWidth == null ? Gap.l : Gap.s),
                Expanded(
                  child: TextField(
                    focusNode: _focus,
                    controller: widget.controller,
                    obscureText: widget.obscure,
                    keyboardType: widget.keyboard,
                    autocorrect: false,
                    enableSuggestions: false,
                    textAlign: widget.labelWidth == null ? TextAlign.right : TextAlign.left,
                    inputFormatters: [
                      if (!widget.freeText) FilteringTextInputFormatter.deny(RegExp(r'\s')),
                      if (widget.maxLength case final int max) LengthLimitingTextInputFormatter(max),
                    ],
                    onChanged: (_) => widget.onChanged(),
                    style: t.body.copyWith(color: c.textPrimary),
                    decoration: InputDecoration.collapsed(
                      hintText: widget.hint ?? L10n.of(context).hallInput,
                      hintStyle: t.body.copyWith(color: c.textTertiary),
                    ),
                    textInputAction: widget.action,
                    onSubmitted: (_) => (widget.onSubmitted ?? widget.onDone)(),
                  ),
                ),
                if (widget.suffix case final String suffix) Text(suffix, style: t.body.copyWith(color: c.textTertiary)),
                ?widget.trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 选模型：列出服务端的模型清单；取不到或是空的，就让人自己填。
class ModelSheet extends ConsumerStatefulWidget {
  const ModelSheet({super.key, required this.config, required this.current, required this.title, this.only});

  final LlmConfig config;
  final String current;
  final String title;

  /// 只列出这些（识别模型）。为空列出全部。
  final bool Function(String model)? only;

  @override
  ConsumerState<ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends ConsumerState<ModelSheet> {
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
        final loading = snapshot.connectionState != ConnectionState.done;
        if (loading || (models != null && models.isNotEmpty)) {
          return RucSheetFrame(
            title: widget.title,
            // 清单取到以后原地淡换，面板的上沿滑上去。
            body: RucSwitcher(
              child: loading
                  ? ListView(
                      key: const ValueKey('loading'),
                      primary: false,
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.xs),
                      children: [RucMessage.loading()],
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.xs),
                      itemCount: models!.length,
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
