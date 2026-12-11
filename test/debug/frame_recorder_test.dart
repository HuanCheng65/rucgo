import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/debug/frame_recorder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final r = FrameRecorder.instance;
  setUp(r.debugReset);

  test('帧按开始前最近的事件分组，超过窗口的算「其他」；最慢的帧排在前面', () {
    r
      ..debugAddEvent(1000000, '推入 ClassroomPage')
      ..debugAddFrame(start: 1010000, build: 2000, raster: 30000)
      ..debugAddFrame(start: 1300000, build: 1000, raster: 5000)
      ..debugAddFrame(start: 3000000, build: 1000, raster: 4000);
    final text = r.report();
    expect(text, contains('推入：2 帧'));
    expect(text, contains('其他（滚动、动画等）：1 帧'));
    final worst = text.split('最慢的 40 帧').last.trim().split('\n')[1];
    expect(worst, contains('30.0'));
    expect(worst, contains('推入 ClassroomPage +10ms'));
    expect(text, contains('推入 ClassroomPage：2 帧'));
  });
}
