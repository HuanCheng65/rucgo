/// 填到一半关掉了面板：内容先留着，给一次接着填的机会。全应用只此一种。
///
/// 面板拖一下、点一下外面就关，误触很常见，但每次都拦下来问「要不要放弃」又打断真想
/// 关的人。所以照样关，填过的留在内存里：提示条上有「继续编辑」，错过了提示条，下次
/// 打开同一个面板时内容也还在。保存成功、清空了就不再留。
///
/// 整页的表单（报修、办事大厅、访客预约）存成草稿，见各自的 drafts。
library;

import 'package:flutter/material.dart';

import '../design/motion_kit.dart';
import '../l10n/l10n.dart';

/// 关掉的面板里还有没存的内容，已经留下。[reopen] 带着它重新打开。
///
/// [messenger] 与 [l10n] 在打开面板之前拿好：面板关掉以后，它的 context 已经不能用。
void offerKeepEditing(ScaffoldMessengerState messenger, L10n l10n, VoidCallback reopen) {
  if (!messenger.mounted) return;
  messenger.showRucSnackBar(
    l10n.unsavedContent,
    replace: true,
    action: SnackBarAction(label: l10n.unsavedContinue, onPressed: reopen),
  );
}
