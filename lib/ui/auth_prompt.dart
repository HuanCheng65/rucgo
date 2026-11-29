import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/motion_kit.dart';
import '../l10n/l10n.dart';
import '../state/auth.dart';
import '../state/settings.dart';

/// [scope] 现在去做会不会弹验证。动效据此决定要不要先「按下、抬起」等它。
bool willAskFor(BuildContext context, AuthScope scope) {
  final container = ProviderScope.containerOf(context, listen: false);
  return container
      .read(authGateProvider)
      .wouldAsk(container.read(settingsProvider), scope);
}

/// 做 [scope] 之前过一道验证，返回能不能做。
///
/// 用户取消就是不做，什么都不说；验证办不成（被锁定、没设锁屏密码、系统出错）时
/// 在底部说一句原因再返回 false。各处入口都走这里，说法一致。
Future<bool> passGuard(BuildContext context, AuthScope scope) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  try {
    return await container.read(authGateProvider).guard(
        container.read(settingsProvider), scope, authReason(l10n, scope));
  } on AuthUnavailable catch (e) {
    messenger.showRucSnackBar(authFailure(l10n, e));
    return false;
  }
}

/// 系统验证框里的那句「为什么要验证」。
String authReason(L10n l10n, AuthScope scope) => switch (scope) {
      AuthScope.cardFace => l10n.authReasonCardFace,
      AuthScope.payCode => l10n.authReasonPayCode,
      AuthScope.scan => l10n.authReasonScan,
    };

/// 验证办不成时给人看的原因。
String authFailure(L10n l10n, AuthUnavailable e) => e.lockedOut
    ? l10n.authLockedOut
    : e.noCredentials
        ? l10n.authNoCredentials
        : l10n.authFailed(e.code.name);
