import 'dart:typed_data';

import 'package:record/record.dart';

import 'wav.dart';

/// 录音的口子。测试里换成假的。
abstract interface class VoiceRecorder {
  /// 有没有麦克风权限；[request] 为真时没有就向系统申请（弹系统的授权框）。
  Future<bool> hasPermission({required bool request});

  /// 开始录 16 kHz 单声道 16 位 PCM，交回一路字节流。[stop] 以后流在交完最后一块时结束。
  Future<Stream<Uint8List>> start();

  Future<void> stop();
}

/// 用 record 插件录。录音只在内存里流过，不写文件。
class RecordVoiceRecorder implements VoiceRecorder {
  RecordVoiceRecorder();

  final _recorder = AudioRecorder();

  @override
  Future<bool> hasPermission({required bool request}) => _recorder.hasPermission(request: request);

  @override
  Future<Stream<Uint8List>> start() => _recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: voiceSampleRate,
        numChannels: 1,
        // 40 毫秒一块：音量跟得上嘴，又不至于每帧好几块。
        streamBufferSize: voiceBytesPerSecond ~/ 25,
      ));

  @override
  Future<void> stop() => _recorder.stop();

  Future<void> dispose() => _recorder.dispose();
}
