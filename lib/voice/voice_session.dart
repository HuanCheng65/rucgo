import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';

import '../net/http_client.dart' show isConnectionDropped, isOffline;
import 'speech_client.dart';
import 'voice_recorder.dart';
import 'wav.dart';

/// 从哪里开始说的：助手页的输入条，或底栏的助手圆钮（长按）。
enum VoiceOrigin { composer, dock }

enum VoicePhase {
  idle,

  /// 按下了，录音还在起（查权限、开麦克风）。
  starting,
  recording,
  recognizing,
}

enum VoiceMode {
  /// 按下还不满 [VoiceSession.holdDelay]：还不知道是轻点还是按住。
  pressing,

  /// 按住说，松手识别，上滑取消。
  holding,

  /// 轻点进来的：手已经松开，左边取消、右边完成。
  locked,

  /// 底栏圆钮长按：与按住一样，只是录音条长在底栏上。
  dock,
}

/// 输入条（或底栏）上方那颗胶囊里说的话。
sealed class VoiceHint {
  const VoiceHint();

  /// 只是提示，不能点：按住时的那几句。
  bool get passive => false;
}

/// 按住时：「松开转成文字，上滑取消」。
class VoiceHoldHint extends VoiceHint {
  const VoiceHoldHint();
  @override
  bool get passive => true;
}

/// 上滑过了线：「松开取消」。
class VoiceCancelHint extends VoiceHint {
  const VoiceCancelHint();
  @override
  bool get passive => true;
}

/// 最后十秒：「还能说 N 秒」。
class VoiceRemainingHint extends VoiceHint {
  const VoiceRemainingHint(this.seconds, {required this.locked});
  final int seconds;

  /// 轻点进来的那种录音，提示不挡着手。
  final bool locked;
  @override
  bool get passive => !locked;
}

class VoiceTooShortHint extends VoiceHint {
  const VoiceTooShortHint();
}

/// 识别回来是空的。
class VoiceNotHeardHint extends VoiceHint {
  const VoiceNotHeardHint();
}

/// 识别失败，带服务端的原话；可以用同一段录音重试，所以不自己消失。
class VoiceFailedHint extends VoiceHint {
  const VoiceFailedHint(this.error);
  final Object error;
}

/// 录音起不来（麦克风被占用之类），带系统的原话。
class VoiceRecordFailedHint extends VoiceHint {
  const VoiceRecordFailedHint(this.error);
  final Object error;
}

/// 没有麦克风权限，给「前往设置」。
class VoicePermissionHint extends VoiceHint {
  const VoicePermissionHint();
}

/// 识别服务没设好（选了单独的服务却没填 Key、没选模型），给「设置」。
class VoiceNotConfiguredHint extends VoiceHint {
  const VoiceNotConfiguredHint();
}

/// 一次语音输入从按下到出字的全过程。
///
/// 输入条与底栏圆钮共用一个：底栏长按录下的那一段，松手后由助手页的输入条接着显示
/// 「正在识别」。界面只把手势报进来（[press]、[drag]、[release]、[pointerCancel]），
/// 状态由这里定，所以按住、轻点、上滑取消、到时自动结束这些规矩能单测。
///
/// 录音只在内存里：识别完（或取消）就丢掉，失败时留着那一段供重试，下一次按下时丢掉。
///
/// 状态变了 [notifyListeners]；音量与波形每一块录音都在变，另走 [signal]，免得每 35
/// 毫秒把整个输入条重建一遍。
class VoiceSession extends ChangeNotifier {
  VoiceSession({
    required this._recorder,
    required this._config,
    required this._transcribe,
    Duration Function()? clock,
    VoidCallback? haptic,
  })  : _clock = clock ?? _stopwatch(),
        _haptic = haptic ?? (() {});

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// 按满这么久算按住，不满就松开算轻点。
  static const holdDelay = Duration(milliseconds: 250);

  /// 按住时往上滑过这么多就是取消。
  static const cancelDistance = 72.0;

  /// 一次最长两分钟（DeepSeek 至多收 120 秒），到点自动结束并识别。
  static const limit = Duration(minutes: 2);

  /// 最后这几秒提示还能说多久。
  static const warnFrom = 10;

  /// 短于这个当作误触，不送去识别。
  static const minimum = Duration(milliseconds: 800);

  /// 波形每一根竖条代表多长的录音：两块录音（各 35 毫秒）一根。
  static const barPeriod = Duration(milliseconds: 70);
  static const _barBytes = voiceBytesPerSecond * 70 ~/ 1000;

  /// 波形最多留多少根，最宽的录音条也只放得下六十来根。
  static const _maxBars = 120;

  final VoiceRecorder _recorder;
  final Future<SpeechConfig> Function() _config;
  final Future<String> Function(SpeechConfig config, Uint8List wav, CancelToken cancel) _transcribe;
  final Duration Function() _clock;
  final VoidCallback _haptic;

  VoicePhase _phase = VoicePhase.idle;
  VoicePhase get phase => _phase;

  VoiceOrigin _origin = VoiceOrigin.composer;

  /// 此刻由哪一处显示：底栏长按松手以后交给助手页的输入条。
  VoiceOrigin get origin => _origin;

  VoiceMode _mode = VoiceMode.pressing;
  VoiceMode get mode => _mode;

  bool _cancelArmed = false;

  /// 上滑过了线，松手就取消。
  bool get cancelArmed => _cancelArmed;

  VoiceHint? _hint;
  VoiceHint? get hint => _hint;

  /// 底栏长按的录音交给了助手页：每交一次加一。外壳据此打开助手页。
  int _handoffs = 0;
  int get handoffs => _handoffs;

  /// 正在听（含起录音的那一下）。
  bool get listening => _phase == VoicePhase.starting || _phase == VoicePhase.recording;

  /// 有没有一件事在进行：按下了、在录、在识别。
  bool get active => _phase != VoicePhase.idle;

  /// 音量与波形的变化。
  final signal = ChangeNotifier();

  /// 最近一块录音的响度，0 到 1。
  double level = 0;

  /// 波形：每 [barPeriod] 一根，最新的在最后。
  final bars = <double>[];

  /// 最后一根竖条是什么时候加上的（[clock] 的读数）：波形据此平滑地往左走。
  Duration lastBarAt = Duration.zero;

  /// 开始录的那一刻（[clock] 的读数）。
  Duration _startAt = Duration.zero;

  /// 每按下一次加一：等录音起来的途中又有了新的一次，旧的就作废。
  int _generation = 0;

  /// 现在几点，与 [lastBarAt] 同一个时钟。
  Duration get now => _clock();

  /// 录了多久。不在录时为零。
  Duration get elapsed => _phase == VoicePhase.recording ? _clock() - _startAt : Duration.zero;

  /// 按下以后、录音起来之前就松手了。
  bool _releasedEarly = false;

  Timer? _holdTimer;
  Timer? _tickTimer;
  Timer? _hintTimer;
  StreamSubscription<Uint8List>? _audio;
  Completer<void>? _audioDone;
  final _pcm = BytesBuilder(copy: false);
  final _barBuffer = BytesBuilder();

  /// 失败以后留着的那一段，重试用。
  Uint8List? _wav;
  CancelToken? _recognition;
  String? _transcript;

  /// 识别出的文字，取走一次就没了。
  String? takeTranscript() {
    final text = _transcript;
    _transcript = null;
    return text;
  }

  /// 有没有识别出来、还没被取走的文字。
  bool get hasTranscript => _transcript != null;

  /// 失败的那一段能不能重试。
  bool get canRetry => _phase == VoicePhase.idle && _wav != null && _hint is VoiceFailedHint;

  // ---------------------------------------------------------------------------
  // 手势
  // ---------------------------------------------------------------------------

  /// 按下：立即开始录，不丢开头的字。底栏的圆钮是按满 300 毫秒才调这里（以前算轻点），
  /// 所以 [origin] 为底栏时直接是 [VoiceMode.dock]。[locked] 用于读屏与键盘：没法按住，
  /// 一开始就是轻点进来的样子。
  Future<void> press(VoiceOrigin origin, {bool locked = false}) async {
    if (_phase != VoicePhase.idle) return;
    final gen = ++_generation;
    // 这一次按下在等的途中被取消了，或者又按了一次：后面的都不做。
    bool stale() => gen != _generation;
    _clearHint();
    _wav = null;
    _phase = VoicePhase.starting;
    _origin = origin;
    _mode = locked
        ? VoiceMode.locked
        : origin == VoiceOrigin.dock
            ? VoiceMode.dock
            : VoiceMode.pressing;
    _cancelArmed = false;
    _releasedEarly = false;
    if (_mode == VoiceMode.pressing) _holdTimer = Timer(holdDelay, _onHold);
    notifyListeners();

    final SpeechConfig config;
    try {
      config = await _config();
    } catch (_) {
      if (gen == _generation) _toIdle();
      rethrow;
    }
    if (stale()) return;
    if (!config.complete) return _toIdle(hint: const VoiceNotConfiguredHint());

    if (!await _recorder.hasPermission(request: false)) {
      if (stale()) return;
      // 系统的授权框会打断这一下按住：这一次不录，授权以后再按。
      _toIdle();
      if (!await _recorder.hasPermission(request: true) && gen == _generation) {
        _showHint(const VoicePermissionHint());
      }
      return;
    }
    if (stale()) return;

    final Stream<Uint8List> stream;
    try {
      stream = await _recorder.start();
    } catch (error) {
      if (gen == _generation) _toIdle(hint: VoiceRecordFailedHint(error));
      return;
    }
    _pcm.clear();
    _barBuffer.clear();
    bars.clear();
    level = 0;
    final done = _audioDone = Completer<void>();
    _audio = stream.listen(_onAudio, onDone: done.complete, onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
    });
    if (stale()) {
      // 麦克风已经开了：关掉，录到的不要。
      await _stopAudio();
      _pcm.clear();
      return;
    }
    _phase = VoicePhase.recording;
    _startAt = _clock();
    lastBarAt = _startAt;
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) => _onSecond());
    if (_mode == VoiceMode.dock) _hint = const VoiceHoldHint();
    _haptic();
    notifyListeners();
    if (_releasedEarly) release();
  }

  void _onHold() {
    _holdTimer = null;
    if (_mode != VoiceMode.pressing || !listening) return;
    _mode = VoiceMode.holding;
    _hint = const VoiceHoldHint();
    notifyListeners();
  }

  /// 手指离开按下时的位置：[dy] 为竖向位移，往上为负。
  void drag(double dy) {
    if (_phase != VoicePhase.recording || (_mode != VoiceMode.holding && _mode != VoiceMode.dock)) return;
    final armed = dy < -cancelDistance;
    if (armed == _cancelArmed) return;
    _cancelArmed = armed;
    _haptic();
    _hint = armed ? const VoiceCancelHint() : _remainingHint() ?? const VoiceHoldHint();
    notifyListeners();
  }

  /// 手指抬起。
  void release() {
    if (_phase == VoicePhase.starting) {
      _releasedEarly = true;
      return;
    }
    if (_phase != VoicePhase.recording) return;
    switch (_mode) {
      case VoiceMode.pressing:
        // 不满 250 毫秒就松开：轻点，接着录，等人点完成。
        _holdTimer?.cancel();
        _holdTimer = null;
        _mode = VoiceMode.locked;
        _hint = _remainingHint();
        notifyListeners();
      case VoiceMode.holding || VoiceMode.dock:
        _cancelArmed ? cancel() : finish();
      case VoiceMode.locked:
        break;
    }
  }

  /// 系统收走了这次触摸（来电、手势被别处接管）：按着的当作取消。
  void pointerCancel() {
    if (_phase == VoicePhase.starting || (_phase == VoicePhase.recording && _mode != VoiceMode.locked)) cancel();
  }

  // ---------------------------------------------------------------------------
  // 结束
  // ---------------------------------------------------------------------------

  /// 说完了：送去识别。太短的当作误触，丢掉。
  Future<void> finish() async {
    if (_phase != VoicePhase.recording) return;
    final took = _clock() - _startAt;
    _stopTimers();
    if (took < minimum) {
      _phase = VoicePhase.idle;
      _cancelArmed = false;
      _showHint(const VoiceTooShortHint());
      await _stopAudio();
      return;
    }
    if (_origin == VoiceOrigin.dock) {
      _origin = VoiceOrigin.composer;
      _handoffs++;
    }
    _phase = VoicePhase.recognizing;
    _cancelArmed = false;
    _hint = null;
    final token = _recognition = CancelToken();
    notifyListeners();
    try {
      await _stopAudio();
    } catch (error) {
      if (_recognition == token) _toIdle(hint: VoiceRecordFailedHint(error));
      return;
    }
    if (_recognition != token) return;
    _wav = wavFromPcm16(_pcm.takeBytes());
    await _recognize(token);
  }

  /// 用失败的那一段再识别一次，不用重录。
  Future<void> retry() async {
    if (!canRetry) return;
    _phase = VoicePhase.recognizing;
    _hint = null;
    _hintTimer?.cancel();
    final token = _recognition = CancelToken();
    notifyListeners();
    await _recognize(token);
  }

  /// 网络不稳自己再试之前等多久。
  static const retryAfter = Duration(seconds: 1);

  /// 识别留着的那一段。连不上、中途断开的自己再试一次，还不行才说。
  Future<String> _transcribeTwice(Uint8List wav, CancelToken token) async {
    try {
      return await _transcribe(await _config(), wav, token);
    } catch (error) {
      if (!isOffline(error) && !isConnectionDropped(error)) rethrow;
      await Future<void>.delayed(retryAfter);
      if (_recognition != token) throw const SpeechCancelled();
      return _transcribe(await _config(), wav, token);
    }
  }

  Future<void> _recognize(CancelToken token) async {
    final wav = _wav!;
    final String text;
    try {
      text = await _transcribeTwice(wav, token);
    } on SpeechCancelled {
      return;
    } catch (error) {
      if (_recognition != token) return;
      _recognition = null;
      _toIdle(hint: VoiceFailedHint(error));
      return;
    }
    if (_recognition != token) return;
    _recognition = null;
    _wav = null;
    if (text.isEmpty) return _toIdle(hint: const VoiceNotHeardHint());
    _transcript = text;
    _toIdle();
  }

  /// 取消：在录的丢掉，在识别的停下。
  void cancel() {
    switch (_phase) {
      case VoicePhase.idle:
        return;
      case VoicePhase.starting:
        _generation++;
        _toIdle();
      case VoicePhase.recording:
        _toIdle();
        unawaited(_stopAudio().then((_) => _pcm.clear(), onError: (Object _) => _pcm.clear()));
      case VoicePhase.recognizing:
        _recognition?.cancel();
        _recognition = null;
        _wav = null;
        _toIdle();
    }
  }

  /// 关掉胶囊（人点了里面的动作以后）。
  void dismissHint() {
    if (_hint == null) return;
    _clearHint();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------

  void _onAudio(Uint8List chunk) {
    _pcm.add(chunk);
    level = pcmLevel(chunk);
    _barBuffer.add(chunk);
    while (_barBuffer.length >= _barBytes) {
      final all = _barBuffer.takeBytes();
      bars.add(pcmLevel(Uint8List.sublistView(all, 0, _barBytes)));
      if (bars.length > _maxBars) bars.removeAt(0);
      lastBarAt = _clock();
      if (all.length > _barBytes) _barBuffer.add(Uint8List.sublistView(all, _barBytes));
    }
    signal.notifyListeners();
  }

  void _onSecond() {
    if (_phase != VoicePhase.recording) return;
    final left = limit - (_clock() - _startAt);
    // 定时器差几毫秒到点是常事，按四舍五入算整秒。
    final seconds = (left.inMilliseconds / 1000).round();
    if (seconds <= 0) {
      finish();
      return;
    }
    if (seconds <= warnFrom && !_cancelArmed) {
      _hint = VoiceRemainingHint(seconds, locked: _mode == VoiceMode.locked);
      notifyListeners();
    }
  }

  VoiceHint? _remainingHint() {
    final left = limit - (_clock() - _startAt);
    final seconds = (left.inMilliseconds / 1000).ceil();
    if (_phase != VoicePhase.recording || seconds > warnFrom) return null;
    return VoiceRemainingHint(seconds, locked: _mode == VoiceMode.locked);
  }

  Future<void> _stopAudio() async {
    final done = _audioDone;
    if (_audio == null) return;
    await _recorder.stop();
    // 停了以后流把最后一块交完才结束：等它，最后几十毫秒的字才不丢。
    final audio = _audio;
    _audio = null;
    _audioDone = null;
    level = 0;
    try {
      await done?.future;
    } catch (_) {
      // 流出错时它自己不会结束，要撤掉监听。错误交给调用方。
      unawaited(audio?.cancel());
      rethrow;
    }
  }

  void _stopTimers() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _tickTimer?.cancel();
    _tickTimer = null;
  }

  void _toIdle({VoiceHint? hint}) {
    _stopTimers();
    _phase = VoicePhase.idle;
    _cancelArmed = false;
    if (hint != null) {
      _showHint(hint);
    } else {
      _clearHint();
      notifyListeners();
    }
  }

  void _showHint(VoiceHint hint) {
    _hintTimer?.cancel();
    _hint = hint;
    final ttl = switch (hint) {
      VoiceTooShortHint() => const Duration(milliseconds: 2200),
      VoiceNotHeardHint() => const Duration(seconds: 3),
      VoicePermissionHint() || VoiceNotConfiguredHint() || VoiceRecordFailedHint() => const Duration(seconds: 6),
      _ => null,
    };
    if (ttl != null) _hintTimer = Timer(ttl, dismissHint);
    notifyListeners();
  }

  void _clearHint() {
    _hintTimer?.cancel();
    _hintTimer = null;
    _hint = null;
  }

  @override
  void dispose() {
    _stopTimers();
    _hintTimer?.cancel();
    _recognition?.cancel();
    unawaited(_audio?.cancel());
    if (_audio != null) unawaited(_recorder.stop());
    signal.dispose();
    super.dispose();
  }
}
