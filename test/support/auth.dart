import 'package:local_auth/local_auth.dart';

/// 系统验证的替身：按预先给的结果回答，记下被问了几次。
class FakeAuth implements LocalAuthentication {
  /// true 通过，false 取消，[LocalAuthException] 照样抛。
  Object answer = true;
  bool supported = true;
  int asked = 0;

  @override
  Future<bool> authenticate({
    required String localizedReason,
    Iterable<Object> authMessages = const [],
    bool biometricOnly = false,
    bool sensitiveTransaction = true,
    bool persistAcrossBackgrounding = false,
  }) async {
    asked++;
    final answer = this.answer;
    if (answer is LocalAuthException) throw answer;
    return answer as bool;
  }

  @override
  Future<bool> isDeviceSupported() async => supported;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('替身里没有 ${invocation.memberName}');
}
