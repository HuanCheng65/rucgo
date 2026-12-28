import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart' show CancelToken, DioException, DioExceptionType, RequestOptions;
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/voice/speech_client.dart';
import 'package:rucgo/voice/voice_recorder.dart';
import 'package:rucgo/voice/voice_session.dart';

const _ready = SpeechConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk', model: '');

class _Recorder implements VoiceRecorder {
  bool granted = true;
  bool grantOnRequest = false;
  int requests = 0;
  int starts = 0;

  /// 不为空时，start 要等它完成才交回。
  Completer<void>? gate;
  StreamController<Uint8List>? live;

  @override
  Future<bool> hasPermission({required bool request}) async {
    if (request) {
      requests++;
      if (grantOnRequest) granted = true;
    }
    return granted;
  }

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    await gate?.future;
    return (live = StreamController<Uint8List>()).stream;
  }

  @override
  Future<void> stop() async => live?.close();

  void feed(int bytes) => live!.add(Uint8List(bytes));
}

class _Harness {
  _Harness(this.async) {
    session = VoiceSession(
      recorder: recorder,
      config: () async => config,
      transcribe: (config, wav, cancel) {
        sent.add(wav);
        tokens.add(cancel);
        final reply = Completer<String>();
        if (replies.isNotEmpty) {
          final next = replies.removeAt(0);
          next is String ? reply.complete(next) : reply.completeError(next);
        }
        cancel.whenCancel.then((_) {
          if (!reply.isCompleted) reply.completeError(const SpeechCancelled());
        });
        return reply.future;
      },
      clock: () => async.elapsed,
      haptic: () => haptics++,
    );
  }

  final FakeAsync async;
  final recorder = _Recorder();
  SpeechConfig config = _ready;
  late final VoiceSession session;
  final sent = <Uint8List>[];
  final tokens = <CancelToken>[];
  /// 依次给出的识别结果：文字，或者要抛的错。没排的一直不回。
  final replies = <Object>[];
  int haptics = 0;


  void wait(int ms) => async.elapse(Duration(milliseconds: ms));
}

void _run(void Function(_Harness h) body) => fakeAsync((async) {
      final h = _Harness(async);
      body(h);
      h.session.dispose();
    });

void main() {
  test('按住超过 250 毫秒算按住：提示松开转成文字，松手送去识别、填出文字', () => _run((h) {
        h.replies.add('明天有什么课');
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.recording);
        expect(h.session.mode, VoiceMode.pressing);
        expect(h.session.hint, isNull);
        h.wait(250);
        expect(h.session.mode, VoiceMode.holding);
        expect(h.session.hint, isA<VoiceHoldHint>());
        h.recorder.feed(32000);
        h.wait(1000);
        h.session.release();
        h.async.flushMicrotasks();
        expect(h.session.hint, isNull);
        // 录到的那一秒原样带上 44 字节的头送出去。
        expect(h.sent.single.length, 44 + 32000);
        expect(h.session.phase, VoicePhase.idle);
        expect(h.session.takeTranscript(), '明天有什么课');
        expect(h.session.takeTranscript(), isNull);
      }));

  test('不满 250 毫秒松开算轻点：接着录，点完成才识别', () => _run((h) {
        h.replies.add('好');
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        h.wait(120);
        h.session.release();
        expect(h.session.mode, VoiceMode.locked);
        expect(h.session.phase, VoicePhase.recording);
        h.wait(3000);
        expect(h.session.mode, VoiceMode.locked, reason: '过了 250 毫秒也不变成按住');
        h.session.finish();
        h.async.flushMicrotasks();
        expect(h.session.takeTranscript(), '好');
      }));

  test('上滑过 72 进入取消，松手丢掉不识别；滑回来又能松手识别', () => _run((h) {
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        h.wait(1000);
        final before = h.haptics;
        h.session.drag(-60);
        expect(h.session.cancelArmed, isFalse);
        h.session.drag(-80);
        expect(h.session.cancelArmed, isTrue);
        expect(h.session.hint, isA<VoiceCancelHint>());
        h.session.drag(-90);
        expect(h.haptics, before + 1, reason: '只在过线时轻触一下');
        h.session.drag(-10);
        expect(h.session.cancelArmed, isFalse);
        expect(h.session.hint, isA<VoiceHoldHint>());
        h.session.drag(-100);
        h.session.release();
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.idle);
        expect(h.session.hint, isNull);
        expect(h.sent, isEmpty);
      }));

  test('不到 0.8 秒的当作误触：提示说话时间太短，过一会儿自己收起', () => _run((h) {
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        h.wait(500);
        h.session.release();
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.idle);
        expect(h.session.hint, isA<VoiceTooShortHint>());
        expect(h.sent, isEmpty);
        h.wait(2300);
        expect(h.session.hint, isNull);
      }));

  test('录音还没起来就松手了：起来以后当作轻点', () => _run((h) {
        h.recorder.gate = Completer();
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.starting);
        h.wait(100);
        h.session.release();
        h.recorder.gate!.complete();
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.recording);
        expect(h.session.mode, VoiceMode.locked);
      }));

  test('录音还没起来就被打断：起来以后立刻关掉，不进入录音', () => _run((h) {
        h.recorder.gate = Completer();
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        h.session.pointerCancel();
        expect(h.session.phase, VoicePhase.idle);
        h.recorder.gate!.complete();
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.idle);
        expect(h.recorder.live!.isClosed, isTrue);
      }));

  test('按住时触摸被系统收走：取消', () => _run((h) {
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        h.wait(1500);
        h.session.pointerCancel();
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.idle);
        expect(h.sent, isEmpty);
      }));

  test('最后十秒提示还能说几秒，到两分钟自动识别，之后的松手不再算数', () => _run((h) {
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        h.wait(300);
        h.wait(109 * 1000);
        expect(h.session.hint, isA<VoiceHoldHint>());
        h.wait(1000);
        expect(h.session.hint, isA<VoiceRemainingHint>().having((x) => x.seconds, 'seconds', 10));
        expect(h.session.hint!.passive, isTrue);
        h.wait(5000);
        expect((h.session.hint! as VoiceRemainingHint).seconds, 5);
        // 上滑时说的是取消，滑回来接着报剩几秒。
        h.session.drag(-100);
        h.wait(1000);
        expect(h.session.hint, isA<VoiceCancelHint>());
        h.session.drag(0);
        expect(h.session.hint, isA<VoiceRemainingHint>());
        h.wait(4000);
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.recognizing);
        expect(h.sent, hasLength(1));
        h.session.release();
        h.async.flushMicrotasks();
        expect(h.sent, hasLength(1));
        expect(h.session.phase, VoicePhase.recognizing);
      }));

  test('轻点进来的录音，最后十秒的提示可以点（不是按住时那种）', () => _run((h) {
        h.session.press(VoiceOrigin.composer, locked: true);
        h.async.flushMicrotasks();
        h.wait(111 * 1000);
        expect(h.session.hint, isA<VoiceRemainingHint>().having((x) => x.passive, 'passive', isFalse));
      }));

  test('识别回来是空的：没有听清', () => _run((h) {
        h.replies.add('');
        h.session.press(VoiceOrigin.composer, locked: true);
        h.async.flushMicrotasks();
        h.wait(2000);
        h.session.finish();
        h.async.flushMicrotasks();
        expect(h.session.hint, isA<VoiceNotHeardHint>());
        expect(h.session.hasTranscript, isFalse);
      }));

  test('识别失败带原话，重试用同一段录音', () => _run((h) {
        h.replies.addAll([const LlmError('服务繁忙', status: 503), '重试成功']);
        h.session.press(VoiceOrigin.composer, locked: true);
        h.async.flushMicrotasks();
        h.recorder.feed(3200);
        h.wait(2000);
        h.session.finish();
        h.async.flushMicrotasks();
        final hint = h.session.hint;
        expect(hint, isA<VoiceFailedHint>());
        expect(((hint! as VoiceFailedHint).error as LlmError).status, 503);
        expect(h.session.canRetry, isTrue);
        h.session.retry();
        h.async.flushMicrotasks();
        expect(h.recorder.starts, 1, reason: '不重录');
        expect(h.sent, hasLength(2));
        expect(h.sent[1], same(h.sent[0]));
        expect(h.session.takeTranscript(), '重试成功');
        expect(h.session.canRetry, isFalse);
      }));

  test('连不上网自己再试一次；还不行才提示，提示一直留着', () => _run((h) {
        final offline = DioException(requestOptions: RequestOptions(), type: DioExceptionType.connectionError);
        h.replies.addAll([offline, '接上了', offline, offline]);
        void say() {
          h.session.press(VoiceOrigin.composer, locked: true);
          h.async.flushMicrotasks();
          h.recorder.feed(3200);
          h.wait(2000);
          h.session.finish();
          h.async.flushMicrotasks();
        }

        say();
        expect(h.session.phase, VoicePhase.recognizing);
        h.wait(1000);
        expect(h.session.takeTranscript(), '接上了');
        expect(h.sent, hasLength(2));

        say();
        h.wait(1000);
        expect(h.sent, hasLength(4));
        expect(h.session.hint, isA<VoiceFailedHint>());
        h.wait(60000);
        expect(h.session.hint, isA<VoiceFailedHint>());
        expect(h.session.canRetry, isTrue);
      }));

  test('识别中按停止：请求取消，回到空闲，晚到的结果不填进去', () => _run((h) {
        h.session.press(VoiceOrigin.composer, locked: true);
        h.async.flushMicrotasks();
        h.wait(2000);
        h.session.finish();
        h.async.flushMicrotasks();
        expect(h.session.phase, VoicePhase.recognizing);
        h.session.cancel();
        h.async.flushMicrotasks();
        expect(h.tokens.single.isCancelled, isTrue);
        expect(h.session.phase, VoicePhase.idle);
        expect(h.session.hint, isNull);
        expect(h.session.hasTranscript, isFalse);
      }));

  test('第一次按：申请权限，这一下不录；拒绝了提示前往设置', () => _run((h) {
        h.recorder.granted = false;
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        expect(h.recorder.requests, 1);
        expect(h.recorder.starts, 0);
        expect(h.session.phase, VoicePhase.idle);
        expect(h.session.hint, isA<VoicePermissionHint>());
      }));

  test('第一次按：同意了也不录，再按才录', () => _run((h) {
        h.recorder.granted = false;
        h.recorder.grantOnRequest = true;
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        expect(h.recorder.starts, 0);
        expect(h.session.hint, isNull);
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        expect(h.recorder.starts, 1);
        expect(h.recorder.requests, 1);
      }));

  test('识别服务没设好：提示去设置，不录', () => _run((h) {
        h.config = const SpeechConfig(baseUrl: 'https://example.com/v1', apiKey: 'k', model: '');
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        expect(h.recorder.starts, 0);
        expect(h.session.hint, isA<VoiceNotConfiguredHint>());
      }));

  test('底栏长按：一起来就提示，松手交给助手页的输入条', () => _run((h) {
        h.session.press(VoiceOrigin.dock);
        h.async.flushMicrotasks();
        expect(h.session.mode, VoiceMode.dock);
        expect(h.session.hint, isA<VoiceHoldHint>());
        h.wait(1500);
        h.session.release();
        h.async.flushMicrotasks();
        expect(h.session.handoffs, 1);
        expect(h.session.origin, VoiceOrigin.composer);
        expect(h.session.phase, VoicePhase.recognizing);
      }));

  test('底栏长按太短：不交给助手页', () => _run((h) {
        h.session.press(VoiceOrigin.dock);
        h.async.flushMicrotasks();
        h.wait(400);
        h.session.release();
        h.async.flushMicrotasks();
        expect(h.session.handoffs, 0);
        expect(h.session.origin, VoiceOrigin.dock);
        expect(h.session.hint, isA<VoiceTooShortHint>());
      }));

  test('波形：每 70 毫秒的录音一根，音量跟着最近一块', () => _run((h) {
        h.session.press(VoiceOrigin.composer, locked: true);
        h.async.flushMicrotasks();
        var signals = 0;
        h.session.signal.addListener(() => signals++);
        for (var i = 0; i < 5; i++) {
          h.recorder.feed(1120);
        }
        h.async.flushMicrotasks();
        expect(signals, 5);
        expect(h.session.bars, hasLength(2));
        expect(h.session.level, 0);
      }));

  test('新的一次按下丢掉上一次失败留着的录音', () => _run((h) {
        h.replies.add(const LlmError('x'));
        h.session.press(VoiceOrigin.composer, locked: true);
        h.async.flushMicrotasks();
        h.wait(1000);
        h.session.finish();
        h.async.flushMicrotasks();
        expect(h.session.canRetry, isTrue);
        h.session.press(VoiceOrigin.composer);
        h.async.flushMicrotasks();
        h.session.cancel();
        h.async.flushMicrotasks();
        expect(h.session.canRetry, isFalse);
      }));
}
