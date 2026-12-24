import 'dart:math' as math;
import 'dart:typed_data';

/// 录音的规格：16 kHz、单声道、16 位小端 PCM。三家识别服务都收这一种 WAV。
const voiceSampleRate = 16000;

/// 每秒多少字节。
const voiceBytesPerSecond = voiceSampleRate * 2;

/// 给一段 16 位 PCM 加上 44 字节的 WAV 头。
Uint8List wavFromPcm16(Uint8List pcm, {int sampleRate = voiceSampleRate}) {
  final header = ByteData(44);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      header.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  header.setUint32(4, 36 + pcm.length, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, 1, Endian.little); // 单声道
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, sampleRate * 2, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  header.setUint32(40, pcm.length, Endian.little);
  return (BytesBuilder(copy: false)
        ..add(header.buffer.asUint8List())
        ..add(pcm))
      .takeBytes();
}

/// [wavFromPcm16] 出的一段有多少秒，不足一秒算一秒。
int wavSeconds(Uint8List wav) => (math.max(0, wav.length - 44) / voiceBytesPerSecond).ceil();

/// 一段 16 位 PCM 的响度，0 到 1。
///
/// 按均方根换成 dBFS，再把 −55 到 −15 dB 线性铺到 0 到 1：安静的房间在 −55 dB 以下，
/// 手机拿在嘴边说话在 −30 到 −15 dB 之间，正好占满上半段。
double pcmLevel(Uint8List pcm) {
  final samples = pcm.length ~/ 2;
  if (samples == 0) return 0;
  final data = ByteData.sublistView(pcm);
  var sum = 0.0;
  for (var i = 0; i < samples; i++) {
    final v = data.getInt16(i * 2, Endian.little) / 32768;
    sum += v * v;
  }
  final rms = math.sqrt(sum / samples);
  if (rms <= 0) return 0;
  final db = 20 * math.log(rms) / math.ln10;
  return ((db + 55) / 40).clamp(0.0, 1.0);
}
