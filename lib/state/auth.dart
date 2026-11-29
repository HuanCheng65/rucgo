import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import 'settings.dart';

/// 系统验证没办成，而且不是用户自己取消的：被锁定了、设备没设锁屏密码、系统出错。
///
/// 取消不算这一类——那是人自己的选择，界面什么都不该说。这一类要说一句原因。
class AuthUnavailable implements Exception {
  AuthUnavailable(this.code, this.description);

  final LocalAuthExceptionCode code;
  final String? description;

  /// 被锁定了：连续失败太多次，要等一会儿或者先解一次锁屏。
  bool get lockedOut =>
      code == LocalAuthExceptionCode.temporaryLockout ||
      code == LocalAuthExceptionCode.biometricLockout;

  /// 设备上没有任何可用的验证方式（没设锁屏密码）。
  bool get noCredentials => code == LocalAuthExceptionCode.noCredentialsSet;

  @override
  String toString() => 'AuthUnavailable(${code.name}: $description)';
}

/// 出示卡面、付款码、扫码付款之前的那道验证。
///
/// 只用系统的验证（指纹、面部，以及兜底的锁屏密码）：失败几次锁定、怎么解锁都由
/// 系统管，本应用不自造密码。验证过一次后，[AppSettings.grace] 之内几处都不再
/// 问；**App 一退到后台就作废**，不等时间到——手机被人拿走时，有效期已经不在了。
/// 验证过的时刻只记在内存里，App 重启就重新验证。
class AuthGate {
  AuthGate(this._auth);

  final LocalAuthentication _auth;

  DateTime? _verifiedAt;

  /// 设备上有没有能用的验证方式。没设锁屏密码时为假，安全设置里的开关都不能开。
  Future<bool> available() => _auth.isDeviceSupported();

  /// 不看有效期，直接验证一次。开、关安全设置时用。
  ///
  /// 通过返回 true，用户取消返回 false，其余情况抛 [AuthUnavailable]。
  Future<bool> verify(String reason) async {
    final bool ok;
    try {
      ok = await _auth.authenticate(
        localizedReason: reason,
        // 退回锁屏密码时，系统会切到它自己的一页，本应用短暂退到后台；不加这个，
        // 验证会被系统当成中断而取消。
        persistAcrossBackgrounding: true,
        // 默认为真时，面部识别通过后系统还要人再点一次「确认」。验证由用户点按卡片
        // 或按钮主动发起，意图已经明确，这一步只是多余的打断。
        sensitiveTransaction: false,
      );
    } on LocalAuthException catch (e) {
      switch (e.code) {
        case LocalAuthExceptionCode.userCanceled ||
              LocalAuthExceptionCode.systemCanceled ||
              LocalAuthExceptionCode.timeout ||
              LocalAuthExceptionCode.userRequestedFallback:
          return false;
        default:
          throw AuthUnavailable(e.code, e.description);
      }
    }
    if (ok) _verifiedAt = DateTime.now();
    return ok;
  }

  /// 做 [scope] 这件事之前要不要、以及能不能过验证。
  ///
  /// 没开这一处的验证、或者还在有效期内，直接放行；否则弹系统验证。
  Future<bool> guard(AppSettings settings, AuthScope scope, String reason) async {
    if (!settings.guarded.contains(scope)) return true;
    final at = _verifiedAt;
    if (at != null && DateTime.now().difference(at) < settings.grace.duration) {
      return true;
    }
    return verify(reason);
  }

  /// 作废这次验证。App 退到后台时调用。
  void forget() => _verifiedAt = null;

  /// [scope] 这件事现在去做，会不会弹验证。动效要据此决定先不先「按下、抬起」。
  bool wouldAsk(AppSettings settings, AuthScope scope) {
    if (!settings.guarded.contains(scope)) return false;
    final at = _verifiedAt;
    return at == null ||
        DateTime.now().difference(at) >= settings.grace.duration;
  }
}

final authGateProvider = Provider<AuthGate>((ref) {
  final gate = AuthGate(LocalAuthentication());
  final lifecycle = AppLifecycleListener(onHide: gate.forget);
  ref.onDispose(lifecycle.dispose);
  return gate;
}, name: 'authGate');
