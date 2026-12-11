import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassBackdropGroup;
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/ui/assistant/voice_dock.dart';
import 'package:rucgo/ui/assistant/voice_widgets.dart';
import 'package:rucgo/voice/speech_client.dart';
import 'package:rucgo/voice/voice_session.dart';

import 'fake_voice.dart';

class _Config extends AssistantConfigNotifier {
  _Config(this.config);
  final AssistantConfig config;
  @override
  Future<AssistantConfig> build() async => config;
}

AssistantConfig _config(String key) => AssistantConfig(
      provider: LlmProvider.deepseek,
      llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: key, model: 'deepseek-flash'),
    );

class _Dock {
  late VoiceSession session;
  final recorder = FakeRecorder();
  final held = ValueNotifier(false);
  final opens = <bool>[];
}

Future<_Dock> _pump(WidgetTester tester, {String key = 'sk'}) async {
  final d = _Dock();
  final start = tester.binding.clock.now();
  d.session = VoiceSession(
    recorder: d.recorder,
    config: () async => const SpeechConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk', model: ''),
    // 识别一直不回：这里只看底栏这一侧。
    transcribe: (config, wav, cancel) => Completer<String>().future,
    clock: () => tester.binding.clock.now().difference(start),
  );
  addTearDown(d.session.dispose);
  await tester.pumpWidget(ProviderScope(
    overrides: [assistantConfigProvider.overrideWith(() => _Config(_config(key)))],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              height: 62,
              child: AssistantDock(
                height: 62,
                voice: d.session,
                held: d.held,
                buttonKey: GlobalKey(),
                onOpen: ({bool listen = false}) => d.opens.add(listen),
                tabBar: const ColoredBox(color: Colors.white, child: Center(child: Text('标签栏'))),
              ),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  return d;
}

Future<void> _frames(WidgetTester tester, int ms) async {
  for (var t = 0; t < ms; t += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Offset _button(WidgetTester tester) => tester.getCenter(find.bySemanticsLabel('助手'));

void main() {
  testWidgets('轻点打开助手，不录音', (tester) async {
    final d = await _pump(tester);
    await tester.tap(find.bySemanticsLabel('助手'));
    await _frames(tester, 400);
    expect(d.opens, [false]);
    expect(d.session.active, isFalse);
  });

  testWidgets('按满 300 毫秒开始录：录音条盖住标签栏，松手交给助手页', (tester) async {
    final d = await _pump(tester);
    final g = await tester.startGesture(_button(tester));
    await _frames(tester, 250);
    expect(d.session.active, isFalse, reason: '不满 300 毫秒还不录');
    await _frames(tester, 100);
    expect(d.session.mode, VoiceMode.dock);
    expect(d.session.listening, isTrue);
    await _frames(tester, 400);
    expect(find.byType(VoiceTimer), findsOneWidget);
    final bar = tester.widget<Opacity>(find.ancestor(of: find.text('标签栏'), matching: find.byType(Opacity)).first);
    expect(bar.opacity, 0);
    expect(tester.widget<GlassBackdropGroup>(find.byType(GlassBackdropGroup)).enabled, isFalse,
        reason: '录音条压在底栏和圆钮之间，玻璃分开读');
    d.recorder.feed(Uint8List(32000));
    await _frames(tester, 1000);
    await g.up();
    await _frames(tester, 100);
    expect(d.session.handoffs, 1);
    expect(d.session.phase, VoicePhase.recognizing);
    expect(d.opens, isEmpty, reason: '交给助手页由外壳听 handoffs 去开');
  });

  testWidgets('按住上滑取消：录音条收回圆钮，不交给助手页', (tester) async {
    final d = await _pump(tester);
    final g = await tester.startGesture(_button(tester));
    await _frames(tester, 1500);
    await g.moveBy(const Offset(0, -50));
    await g.moveBy(const Offset(0, -50));
    await _frames(tester, 100);
    expect(d.session.cancelArmed, isTrue);
    await g.up();
    await _frames(tester, 400);
    expect(d.session.active, isFalse);
    expect(d.session.handoffs, 0);
    expect(find.byType(VoiceTimer), findsNothing);
    // 底栏淡回来以后头上不再套透明度，两块玻璃重新共用一次读取。
    expect(find.ancestor(of: find.text('标签栏'), matching: find.byType(Opacity)), findsNothing);
    expect(tester.widget<GlassBackdropGroup>(find.byType(GlassBackdropGroup)).enabled, isTrue);
  });

  testWidgets('助手没设好：长按当作轻点，松手打开助手页', (tester) async {
    final d = await _pump(tester, key: '');
    final g = await tester.startGesture(_button(tester));
    await _frames(tester, 1000);
    expect(d.session.active, isFalse);
    await g.up();
    await _frames(tester, 100);
    expect(d.opens, [false]);
  });

  testWidgets('读屏：圆钮上有「语音提问」，打开助手页并开始录音', (tester) async {
    final semantics = tester.ensureSemantics();
    final d = await _pump(tester);
    final node = tester.getSemantics(find.bySemanticsLabel('助手'));
    final actions = node.getSemanticsData().customSemanticsActionIds!.map(CustomSemanticsAction.getAction).map((a) => a!.label);
    expect(actions, contains('语音提问'));
    final widget = tester.widget<Semantics>(find.byWidgetPredicate((w) => w is Semantics && w.properties.label == '助手'));
    widget.properties.customSemanticsActions![const CustomSemanticsAction(label: '语音提问')]!();
    expect(d.opens, [true]);
    semantics.dispose();
  });
}
