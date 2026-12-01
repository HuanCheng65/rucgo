import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/voice/speech_client.dart';
import 'package:rucgo/voice/wav.dart';

const _openai = SpeechConfig(baseUrl: 'https://api.openai.com/v1', apiKey: ' sk-o ', model: 'gpt-transcribe');
const _deepseek = SpeechConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-d', model: '');
const _qwen = SpeechConfig(
  baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1/',
  apiKey: 'sk-q',
  model: 'qwen3-asr-flash',
);

final _wav = wavFromPcm16(Uint8List.fromList(List.filled(64, 1)));

void main() {
  group('SpeechConfig', () {
    test('按地址认接口', () {
      expect(_openai.api, SpeechApi.openai);
      expect(_deepseek.api, SpeechApi.deepseek);
      expect(_qwen.api, SpeechApi.qwen);
      expect(const SpeechConfig(baseUrl: 'https://example.com/v1', apiKey: 'k', model: 'm').api, SpeechApi.openai);
    });

    test('DeepSeek 的地址带不带 /v1、末尾带不带斜杠，都落到 /v1/tools/asr', () {
      for (final base in ['https://api.deepseek.com', 'https://api.deepseek.com/', 'https://api.deepseek.com/v1', 'https://api.deepseek.com/v1/']) {
        expect(SpeechConfig(baseUrl: base, apiKey: 'k', model: '').endpoint.toString(), 'https://api.deepseek.com/v1/tools/asr');
      }
    });

    test('OpenAI 格式与百炼的地址', () {
      expect(_openai.endpoint.toString(), 'https://api.openai.com/v1/audio/transcriptions');
      expect(_qwen.endpoint.toString(), 'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions');
    });

    test('DeepSeek 不要模型也算填好了，别的要', () {
      expect(_deepseek.complete, isTrue);
      expect(const SpeechConfig(baseUrl: 'https://example.com/v1', apiKey: 'k', model: ' ').complete, isFalse);
      expect(const SpeechConfig(baseUrl: 'https://api.deepseek.com', apiKey: '', model: '').complete, isFalse);
    });
  });

  group('buildSpeechRequest', () {
    test('OpenAI：multipart 的 file 与 model', () {
      final r = buildSpeechRequest(_openai, _wav);
      expect(r.uri.path, '/v1/audio/transcriptions');
      expect(r.headers['Authorization'], 'Bearer sk-o');
      final form = r.body as FormData;
      expect({for (final f in form.fields) f.key: f.value}, {'model': 'gpt-transcribe'});
      expect(form.files.single.key, 'file');
      expect(form.files.single.value.filename, 'speech.wav');
      expect(form.files.single.value.contentType.toString(), 'audio/wav');
      expect(form.files.single.value.length, _wav.length);
    });

    test('DeepSeek：multipart 只有 file，没有 model 与 language', () {
      final form = buildSpeechRequest(_deepseek, _wav).body as FormData;
      expect(form.fields, isEmpty);
      expect(form.files.single.key, 'file');
    });

    test('百炼：chat/completions，用户消息里一段 base64 的 input_audio', () {
      final r = buildSpeechRequest(_qwen, _wav);
      expect(r.headers['Content-Type'], 'application/json');
      final json = jsonDecode(r.body as String) as Map<String, dynamic>;
      expect(json['model'], 'qwen3-asr-flash');
      expect(json['stream'], false);
      final content = (json['messages'] as List).single['content'] as List;
      expect(content.single['type'], 'input_audio');
      expect(content.single['input_audio']['data'], 'data:audio/wav;base64,${base64Encode(_wav)}');
    });
  });

  group('parseTranscript', () {
    test('三家的结果', () {
      expect(parseTranscript(SpeechApi.openai, '{"text":" 明天有什么课 "}'), '明天有什么课');
      expect(parseTranscript(SpeechApi.deepseek, '{"request_id":"r1","text":"明天有什么课","duration_ms":1830}'), '明天有什么课');
      expect(
        parseTranscript(SpeechApi.qwen, jsonEncode({
          'choices': [
            {'message': {'role': 'assistant', 'content': '明天有什么课'}},
          ],
        })),
        '明天有什么课',
      );
    });

    test('空的结果原样给空：由界面说「没有听清」', () {
      expect(parseTranscript(SpeechApi.deepseek, '{"request_id":"r1","text":"","duration_ms":900}'), '');
    });

    test('认不出的格式报出来，不当成没听清', () {
      expect(() => parseTranscript(SpeechApi.openai, '{"result":"x"}'), throwsA(isA<LlmError>()));
      expect(() => parseTranscript(SpeechApi.qwen, '<html>'), throwsA(isA<LlmError>()));
    });
  });

  group('SpeechClient', () {
    test('非 200 时带上服务端的原话与状态码', () async {
      final dio = Dio()..httpClientAdapter = _Reply(503, '{"error":{"message":"Service is busy","code":"overloaded"}}');
      final error = await SpeechClient(_deepseek, dio: dio).transcribe(_wav).then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<LlmError>().having((e) => e.status, 'status', 503).having((e) => e.message, 'message', 'Service is busy'));
    });

    test('响应体不是 JSON 时原样截一段', () async {
      final dio = Dio()..httpClientAdapter = _Reply(413, 'Request Entity Too Large');
      final error = await SpeechClient(_deepseek, dio: dio).transcribe(_wav).then<Object?>((_) => null, onError: (Object e) => e);
      expect((error! as LlmError).message, 'Request Entity Too Large');
    });

    test('200 取出文字，发到的是识别的地址', () async {
      final adapter = _Reply(200, '{"text":"好"}');
      final dio = Dio()..httpClientAdapter = adapter;
      expect(await SpeechClient(_openai, dio: dio).transcribe(_wav), '好');
      expect(adapter.uri.toString(), 'https://api.openai.com/v1/audio/transcriptions');
    });

    test('取消时抛 SpeechCancelled', () async {
      final dio = Dio()..httpClientAdapter = _Reply(200, '{"text":"好"}', hang: true);
      final cancel = CancelToken();
      final future = SpeechClient(_openai, dio: dio).transcribe(_wav, cancel: cancel);
      cancel.cancel();
      await expectLater(future, throwsA(isA<SpeechCancelled>()));
    });
  });

  test('WAV 头：16 kHz 单声道 16 位，长度对得上', () {
    final pcm = Uint8List(320);
    final wav = wavFromPcm16(pcm);
    final h = ByteData.sublistView(wav);
    expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
    expect(h.getUint32(4, Endian.little), 36 + 320);
    expect(ascii.decode(wav.sublist(8, 16)), 'WAVEfmt ');
    expect(h.getUint16(22, Endian.little), 1);
    expect(h.getUint32(24, Endian.little), 16000);
    expect(h.getUint16(34, Endian.little), 16);
    expect(h.getUint32(40, Endian.little), 320);
    expect(wav.length, 44 + 320);
  });

  test('响度：静音为 0，满幅为 1', () {
    expect(pcmLevel(Uint8List(320)), 0);
    final loud = ByteData(320);
    for (var i = 0; i < 160; i++) {
      loud.setInt16(i * 2, i.isEven ? 32767 : -32768, Endian.little);
    }
    expect(pcmLevel(loud.buffer.asUint8List()), 1);
  });
}

class _Reply implements HttpClientAdapter {
  _Reply(this.status, this.body, {this.hang = false});

  final int status;
  final String body;
  final bool hang;
  Uri? uri;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    uri = options.uri;
    if (hang) await cancelFuture;
    if (hang) throw DioException.requestCancelled(requestOptions: options, reason: 'cancelled');
    return ResponseBody.fromString(body, status);
  }

  @override
  void close({bool force = false}) {}
}
