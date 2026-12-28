import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/ui/assistant/chat/chat_input.dart';
import 'package:rucgo/voice/voice_session.dart';

import '../voice/fake_voice.dart';

void main() {
  testWidgets('替人先写好的一段接在已经写着的后面，不盖掉，也不接两遍', (tester) async {
    final voice = VoiceSession(
      recorder: FakeRecorder(),
      config: () => throw UnimplementedError(),
      transcribe: (_, _, _) => throw UnimplementedError(),
    );
    final input = ChatInput(vsync: tester, voice: voice, context: () => null);
    addTearDown(() {
      input.dispose();
      voice.dispose();
    });
    input.append('修改任务：');
    expect(input.text.text, '修改任务：');
    input.text.text = '明天还有空吗 ';
    input.append('修改任务：');
    expect(input.text.text, '明天还有空吗\n修改任务：');
    input.append('修改任务：');
    expect(input.text.text, '明天还有空吗\n修改任务：');
  });
}
