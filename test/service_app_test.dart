import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/service_app.dart';

/// 真实响应，2026-09-01 从浏览器里的门户抓下来的全量清单。
Map<String, dynamic> _fixture() =>
    asJsonObject(File('test/fixtures/service_apps.json').readAsStringSync());

void main() {
  test('按真实响应解析全量清单', () {
    final apps = parseServiceApps(_fixture());

    expect(apps, hasLength(608));
    expect(apps.where((a) => a.allowed), hasLength(303),
        reason: '本人可办的条数。解析层不做过滤，滤掉是界面的事');

    final first = apps.firstWhere((a) => a.allowed);
    expect(first.name, isNotEmpty);
    expect(first.icon.host, 'my.ruc.edu.cn');
    expect(first.url.hasScheme, isTrue, reason: '相对路径要补成绝对地址');
  });

  test('打开地址取 entranceUrl，不取 appUrl', () {
    // 办事类条目的 appUrl 指向门户自己的「办事指南」中转页，真地址被编码塞在它的
    // 查询串里；entranceUrl 才是直接能办的那一页。取错的话每一项都要多点一次。
    final raw = ((_fixture()['data'] as Map)['appList'] as List)
        .cast<Map<String, dynamic>>();
    final apps = parseServiceApps(_fixture());

    final detour = raw.indexWhere((r) =>
        (r['appUrl'] as String).contains('serviceCenter/details.html'));
    expect(detour, isNonNegative, reason: '样本里应当有走中转页的条目');
    expect(apps[detour].url.toString(), raw[detour]['entranceUrl']);
    expect(apps[detour].url.toString(), isNot(raw[detour]['appUrl']));
  });

  test('没有线上入口时退到办事指南页，并标成非线上', () {
    // 服务端用 entranceUrl == '#' 表示这项办不了线上（多为线下办理）。照直解析
    // 会得到一个点了什么都不发生的地址；本人可办的三百零三条里有八十三条如此。
    final raw = ((_fixture()['data'] as Map)['appList'] as List)
        .cast<Map<String, dynamic>>();
    final apps = parseServiceApps(_fixture());

    final offline = raw.indexWhere((r) =>
        r['isAllow'] == true && (r['entranceUrl'] as String).trim() == '#');
    expect(offline, isNonNegative, reason: '样本里应当有没有线上入口的条目');
    expect(apps[offline].online, isFalse);
    expect(apps[offline].url.host, 'my.ruc.edu.cn');
    expect(apps[offline].url.path, contains('serviceCenter/details.html'));

    expect(apps.where((a) => a.allowed && !a.online), hasLength(83));
  });

  test('地址里的前导空格要去掉', () {
    // 实测有条目写成 " https://xljk.ruc.edu.cn"，带着空格解析会被当成非法 scheme
    // 直接抛出，整份清单一条都读不出来。
    final apps = parseServiceApps(_fixture());
    expect(apps.every((a) => a.url.hasScheme), isTrue);
  });

  test('分类来自 appType，末尾的空段要去掉', () {
    // 服务端给的形如 `认证接入,财务,`，直接 split 会多出一个空串。
    final apps = parseServiceApps(_fixture());
    expect(apps.expand((a) => a.categories).where((c) => c.isEmpty), isEmpty);
    expect(apps.any((a) => a.categories.length > 1), isTrue);
  });

  test('_p 传错时的空结果必须报错，不能当成一项服务都没有', () {
    // 这是 _p 传成别的模块那一串时服务端的真实回复：result 照样是 "1"，
    // 只是把 data 从对象换成了空数组。唯一能抓住它的就是 data 的类型。
    final silentEmpty =
        jsonDecode('{"result":"1","reason":"","data":[]}')
            as Map<String, dynamic>;
    expect(() => parseServiceApps(silentEmpty), throwsFormatException);
  });

  test('result 不是 "1" 时报错', () {
    final failed = jsonDecode('{"result":"0","reason":"boom","data":{}}')
        as Map<String, dynamic>;
    expect(() => parseServiceApps(failed), throwsFormatException);
  });
}
