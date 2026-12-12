// 开放给迷你应用的包装点与服务：生成的 miniapps/sdk/points.ts 与 Dart 一致，样例数据、
// 交给 JS 的编码都对得上 Dart 里写的形状。改了 Dart 那边：UPDATE_TYPES=1 跑这个测试重新生成。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/capabilities/general/schema.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/plugin_types.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/state/plugins.dart' show miniAppHookCodecs;

void main() {
  test('miniapps/sdk/points.ts 是从 Dart 生成的最新一版', () {
    final file = File('miniapps/sdk/points.ts');
    final want = pluginTypings();
    if (Platform.environment['UPDATE_TYPES'] != null) file.writeAsStringSync(want);
    expect(file.readAsStringSync(), want, reason: '改了包装点或服务：UPDATE_TYPES=1 flutter test $_self');
  });

  test('检查用的样例数据合包装点的形状', () {
    expect(wrapSamples.keys.toSet(), miniAppWrapPoints);
    for (final p in openWrapPoints) {
      for (final sample in wrapSamples[p.name]!) {
        if (p.type == null) {
          expect(sample, isNull);
        } else {
          expect(shapeError(resolveShape(p.type), sample, p.name), isNull);
        }
      }
    }
  });

  test('交给 JS 的参数、结果合服务的形状；开放的服务都有编码', () {
    expect(miniAppHookCodecs.keys.toSet(), miniAppHookServices);
    final input = PromptInput(
      directory: SiteDirectory(const []),
      now: DateTime(2026, 12, 14, 7),
      features: {'memory': '记忆'},
    );
    const parts = PromptParts(system: [PromptSection('a', '一')], tools: [], turn: [PromptSection('t', '二')]);
    final encoded = {
      agentPromptSession.name: (agentPromptSessionJs.encodeArgs(input), agentPromptSessionJs.encodeResult(parts)),
      agentPromptTurn.name: (agentPromptTurnJs.encodeArgs(input), agentPromptTurnJs.encodeResult(parts.turn)),
    };
    expect(encoded.keys.toSet(), miniAppHookServices);
    for (final s in openServices) {
      final (args, result) = encoded[s.name]!;
      expect(shapeError(resolveShape(s.args), args, '${s.name} 参数'), isNull);
      expect(shapeError(resolveShape(s.result), result, '${s.name} 结果'), isNull);
    }
  });
}

const _self = 'test/plugins/plugin_types_test.dart';
