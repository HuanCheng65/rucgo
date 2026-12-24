// 交给模型的文字里不能有登录凭证。值都是假的。
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/browser/mask_credentials.dart';

void main() {
  const jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIyMDI0In0.c2lnbmF0dXJl';

  test('凭证请求头只留前缀，普通请求头不算', () {
    expect(isCredentialHeader('token'), isTrue);
    expect(isCredentialHeader('cgAuthorization'), isTrue);
    expect(isCredentialHeader('Content-Type'), isFalse);
    expect(isCredentialHeader('app'), isFalse);
    expect(maskHeader('Bearer $jwt'), 'Bearer （不显示）');
    expect(maskHeader('abc'), '（不显示）');
  });

  test('请求里带过的值，出现在哪里都遮', () {
    final known = credentialValues([
      {'Cookie': 'SESSION=0123456789abcdef; lang=zh-CN', 'token': 'plain-session-value'},
    ]);
    expect(known, {'0123456789abcdef', 'plain-session-value'});
    expect(maskCredentials('a 0123456789abcdef b plain-session-value zh-CN', known: known), 'a （不显示） b （不显示） zh-CN');
  });

  test('按样子认：JWT、CAS 票据、地址和 JSON 里的令牌', () {
    expect(maskCredentials('qzdatasoft=$jwt'), 'qzdatasoft=（不显示）');
    expect(maskCredentials('?ticket=ST-12-abcDEF-casruceducn&a=1'), '?ticket=（不显示）&a=1');
    expect(maskCredentials('/x?openid=o123456&page=2'), '/x?openid=（不显示）&page=2');
    expect(maskCredentials('{"access_token":"0a1b2c3d4e5f","name":"课程"}'), '{"access_token":"（不显示）","name":"课程"}');
    expect(maskCredentials(r'"{\"token\":\"0a1b2c3d4e5f\"}"'), r'"{\"token\":\"（不显示）\"}"');
  });

  test('普通内容原样', () {
    const text = '{"code":"CS101","total":12} GET /api/list?page=1&term=2026';
    expect(maskCredentials(text), text);
  });
}
