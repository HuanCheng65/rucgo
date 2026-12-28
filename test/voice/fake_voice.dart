import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rucgo/state/assistant.dart' show SecretStore;
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/voice/voice_recorder.dart';

/// 语音输入的设置固定在内存里，存的时候只改状态。
class FixedVoiceConfig extends VoiceConfigNotifier {
  FixedVoiceConfig(this.initial);

  final VoiceConfig initial;
  VoiceConfig? saved;

  @override
  Future<VoiceConfig> build() async => initial;

  @override
  Future<void> save(VoiceConfig config) async {
    saved = config;
    state = AsyncData(config);
  }
}

/// 默认：与 Remi 相同，DeepSeek 不用模型。
const sameAsChat = VoiceConfig(service: VoiceService.same, baseUrl: '', apiKey: '');

/// 内存里的安全存储。
class MemorySecrets implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async =>
      value == null || value.isEmpty ? values.remove(key) : values[key] = value;
}

/// 假的录音：有权限，[feed] 喂进一块字节，停了流就结束。
class FakeRecorder implements VoiceRecorder {
  bool granted = true;
  StreamController<Uint8List>? live;

  @override
  Future<bool> hasPermission({required bool request}) async => granted;

  @override
  Future<Stream<Uint8List>> start() async => (live = StreamController<Uint8List>()).stream;

  @override
  Future<void> stop() async => live?.close();

  void feed(Uint8List bytes) => live!.add(bytes);
}
