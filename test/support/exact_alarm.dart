import 'package:rucgo/background/exact_alarm.dart';

/// 不碰系统的准时叫醒：授权由测试给，打开过哪几处设置记在 [opened]。
class FakeAlarm implements ExactAlarm {
  FakeAlarm([this.now = BackgroundAccess.free]);

  BackgroundAccess now;
  final opened = <String>[];

  @override
  Future<BackgroundAccess> access() async => now;
  @override
  Future<void> requestUnrestricted() async => opened.add('电池');
  @override
  Future<void> openAlarmSettings() async => opened.add('闹钟');
  @override
  Future<void> openAppSettings() async => opened.add('应用');
  @override
  Future<void> set(DateTime at, {required String title, required String stop, required String target}) async {}
  @override
  Future<void> cancel() async {}
}
