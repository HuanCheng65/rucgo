import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 这个容器里的数据是不是示例（「添加磁贴」的预览）。
///
/// 子容器会继承根容器的旁观者：预览里的示例一算出来，排提醒、写小组件、记事件、同步
/// 日历的旁观者照样收到通知。它们动手之前先问这一句，是示例就不管。
///
/// 旁观者收到通知时容器正在更新，不能当场读别的 provider，要挪到微任务里再问。
final sampleDataProvider = Provider<bool>((ref) => false, name: 'sampleData');
