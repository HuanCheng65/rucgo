/// 填到一半关掉的面板与页，内容留在内存里，下次打开同一个时还在。见 `ui/unsaved.dart`。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 键是「哪种表单:哪一条」，新增的写 `new`。值由各表单自己定。
///
/// 只在内存里：换身份、关掉应用就没了，不落盘。
final formDraftsProvider = Provider<Map<String, Object>>((_) => {}, name: 'formDrafts');
