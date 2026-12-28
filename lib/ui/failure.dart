import 'dart:async';

import 'package:dio/dio.dart' show DioException, DioExceptionType, Response;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../auth/topology.dart';
import '../design/components.dart';
import '../design/motion_kit.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import '../state/campus_actions.dart';
import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart';
import '../systems/hospital/hospital.dart';
import '../systems/reserve/reserve.dart';
import '../systems/sports/sports.dart';
import '../systems/evaluation.dart';
import '../systems/graduate/evaluation.dart' show GsappRejected;
import '../systems/visitor/visitor.dart';

/// 取数失败时的提示。所有卡片、所有页面共用这一种。
///
/// **原始报错不摆在界面上，但要拿得到。**先前是把错误对象整段打印出来：查问题确实
/// 方便，可用户每次没网都要读四行 `DioException`，而那四行对他没有任何意义。现在
/// 正文只说发生了什么，原文收在「复制错误信息」后面——需要时一键拿走，不需要时不
/// 占地方。
///
/// **没网与出错分开说。**没网是日常，说「加载失败」会让人以为是应用坏了；而真出了
/// 错说成没网，人会去反复检查信号。判据只认连接层的两种错，见 [isOffline]。
/// 连上以后半路断开（[isConnectionDropped]）单说一句「连接中断了」：网多半是通
/// 的，再试一次通常就好，说成「加载失败」会让人以为是应用坏了。页面自己设的总时限
/// 到了（[TimeoutException]）说「学校系统没有回应」，同样是可以再试的事。
///
/// 会话失效不走这里——`RucAsync` 把它分了出去，对应的是 [RucNeedsLogin]。
class RucFailure extends StatelessWidget {
  const RucFailure({super.key, required this.error, this.onRetry});

  final Object error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final offline = isOffline(error);
    final dropped = !offline && isConnectionDropped(error);
    final slow = error is TimeoutException;
    final campusOnly = error is OffCampusBlocked;
    // 学校说了现在不办理（如校园卡在缴费时段之外）：照它的原话，配时钟图标。
    // 「重试」照留，过了时段点一下就好。
    if (error case SystemClosed() && final closed) {
      return RucMessage(
        icon: Icons.schedule_rounded,
        text: closedReason(l10n, closed),
        actionLabel: onRetry == null ? null : l10n.actionRetry,
        onAction: onRetry,
        secondaryLabel: l10n.actionCopyError,
        onSecondary: () => copyError(context, error),
      );
    }
    return RucMessage(
      icon: offline || dropped || slow || campusOnly ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
      text: offline
          ? l10n.stateOffline
          : dropped
              ? l10n.stateConnectionDropped
              : slow
                  ? l10n.stateTimedOut
                  : campusOnly
                      ? l10n.stateCampusOnly
                      : l10n.stateFailed,
      actionLabel: onRetry == null ? null : l10n.actionRetry,
      onAction: onRetry,
      secondaryLabel: l10n.actionCopyError,
      onSecondary: () => copyError(context, error),
    );
  }
}

/// 「复制错误信息」。
Future<void> copyError(BuildContext context, Object error) async {
  final messenger = ScaffoldMessenger.of(context);
  final copied = L10n.of(context).errorCopied;
  await Clipboard.setData(ClipboardData(text: '$error'));
  messenger.showRucSnackBar(copied);
}

/// 放进「…失败：{reason}」的那句原因。
///
/// 学校系统的拒绝照给原话；它没给原话时，说明它没说原因并带上代码，而不是留一句
/// 空白。
///
/// 网络层的错（[DioException]）写成人话：原文是一段英文加请求地址，对用户没有意义，要排查
/// 的有「复制错误信息」。这里只说发生了什么，不说「再试一次」：多数用在提交失败上，没等到
/// 回应的那次可能已经交上去了。别的错误各自的原文就是写给人看的，原样给出。
String errorReason(L10n l10n, Object error) => switch (error) {
  BookingRejected(message: '', :final code) => l10n.schoolRefusedNoReason('${code ?? '-'}'),
  SportsRejected(message: '', :final code) => l10n.schoolRefusedNoReason('$code'),
  ReserveRejected(message: '', :final code) => l10n.schoolRefusedNoReason(code),
  CampusRefusal(message: '', :final code) => l10n.schoolRefusedNoReason(code),
  HospitalRefused(code: 'repeat') => l10n.hospitalRepeat,
  HospitalRefused(code: 'overrun') => l10n.hospitalOverrun,
  HospitalRefused() => l10n.hospitalRefused,
  HospitalNoPatient() => l10n.hospitalNoPatient,
  VisitorFailure(:final message) => message,
  GsappRejected(message: '', :final code) => l10n.schoolRefusedNoReason(code),
  EvaluationSubmitStopped(:final submitted, :final course, :final cause) =>
    l10n.evaluationSubmitStopped(submitted.length, course.name, errorReason(l10n, cause)),
  EmptyQuestionnaire() => l10n.evaluationNoQuestionnaire,
  ActionStopped(:final by, :final reason) => l10n.actionStoppedBy(by, reason),
  SystemClosed() && final closed => closedReason(l10n, closed),
  OffCampusBlocked() => l10n.stateCampusOnly,
  SessionExpired(:final provider) => l10n.reasonSignedOut(provider.label(l10n)),
  TimeoutException() => l10n.reasonTimedOut,
  DioException() when isConnectionDropped(error) => l10n.reasonDropped,
  DioException(type: DioExceptionType.connectionTimeout || DioExceptionType.receiveTimeout || DioExceptionType.sendTimeout) =>
    l10n.reasonTimedOut,
  DioException() when isOffline(error) => l10n.stateOffline,
  DioException(response: Response(statusCode: final code?)) => l10n.reasonHttp(code),
  DioException() => l10n.reasonOther,
  // 原文前面带「Bad state: 」，后面那句才是写给人看的。
  StateError(:final message) => message,
  _ => '$error',
};

/// 学校「现在不办理」的原话；没给原话时用一句通用的。
String closedReason(L10n l10n, SystemClosed closed) =>
    closed.message.isEmpty ? l10n.stateSystemClosed : closed.message;

/// 该系统的会话不可用，需要用户登录一次。
///
/// 与 [RucFailure] 分开，是因为下一步完全不同：这里点一下就好，那里要看错误内容。
/// 而且**多数情况下用户并不需要真的输密码**——认证方的票据还在，唤起登录界面只是
/// 把登录态重新采集一遍。
class RucNeedsLogin extends StatelessWidget {
  const RucNeedsLogin({
    super.key,
    required this.system,
    this.secondFactor = false,
    this.onSignIn,
  });

  final RemoteSystem system;

  /// 认证方认得这个人，要的是二次身份验证，不是重新登录。见 [SecondFactorRequired]。
  final bool secondFactor;
  final VoidCallback? onSignIn;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucMessage(
      icon: Icons.lock_outline_rounded,
      text: secondFactor
          ? l10n.stateNeedsSecondFactor(system.provider.label(l10n))
          : l10n.stateNeedsLogin(system.provider.label(l10n)),
      actionLabel: onSignIn == null
          ? null
          : secondFactor
              ? l10n.actionVerify
              : l10n.actionLogin,
      onAction: onSignIn,
    );
  }
}
