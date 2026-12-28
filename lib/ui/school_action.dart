/// 向学校办一件事（提交、取消、上传、取数）时各页共用的两样：登录过期登录一次再接着做，
/// 没等到回应时给出核对的入口。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/topology.dart';
import '../design/dialogs.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import '../state/campus_actions.dart';
import 'async_view.dart';

/// 要登录才能办，用户关掉了登录页。各页对 [ActionDeclined] 本来就不再说什么。
class SignInDeclined extends ActionDeclined {
  const SignInDeclined(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 登录过一次，再办仍说没有登录。原文是写给人看的，见 `errorReason`。
class SignInRepeated implements Exception {
  const SignInRepeated(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 办 [action]。登录过期的，登录回来接着办：到这里都已确认过，不再问。
///
/// 只重来一次，第二次仍过期按失败说明（[SignInRepeated]），免得一直弹登录页。重来时要做的
/// 不一样（签名只认一次、要重新取）就给 [again]。用户没登录是 [SignInDeclined]。任何错误都
/// 收在返回值里，不抛出来：调用方的「进行中」因此总能复位。
Future<AsyncValue<T>> guardSignedIn<T>(
  BuildContext context,
  WidgetRef ref,
  Future<T> Function() action, {
  Future<T> Function()? again,
}) {
  final l10n = L10n.of(context);
  return AsyncValue.guard(() async {
    try {
      return await action();
    } on SessionExpired catch (expired) {
      if (!context.mounted) rethrow;
      final message = l10n.reasonSignedOut(expired.provider.label(l10n));
      if (!await signIn(context, ref, expired.system)) throw SignInDeclined(message);
      if (!context.mounted) rethrow;
      try {
        return await (again ?? action)();
      } on SessionExpired {
        throw SignInRepeated(message);
      }
    }
  });
}

/// 交上去了没等到回应（[outcomeUnknown]）：学校可能已经受理，不能说失败，否则人会再交一遍。
/// 指去 [place]（清单的名字）核对，[onCheck] 打开它；清单在办理时已经标为要重取。
Future<void> showOutcomeUnknown(BuildContext context, {required String place, required VoidCallback onCheck}) async {
  final l10n = L10n.of(context);
  final check = await showRucConfirm(
    context,
    title: l10n.outcomeUnknownTitle,
    body: l10n.outcomeUnknownBody(place),
    confirm: l10n.outcomeUnknownCheck(place),
    dismiss: l10n.actionClose,
  );
  if (check && context.mounted) onCheck();
}
