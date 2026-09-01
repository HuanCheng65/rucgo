import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_store.dart';

/// 造一个落盘的 Cookie 罐，用完即弃。
(LatestValueJar, Directory) _jar() {
  final dir = Directory.systemTemp.createTempSync('rucgo_cookies');
  return (
    LatestValueJar(PersistCookieJar(
      persistSession: true,
      storage: FileStorage('${dir.path}/'),
    )),
    dir,
  );
}

void main() {
  group('Cookie 罐', () {
    test('同名 Cookie 换了路径也只留一份', () async {
      // 实测过的样子：登录时从 WebView 采来的 SESSION 落在 `/cas/`，服务端后来
      // 自己下发的同一条落在 `/cas`。两个路径都匹配 /cas/login，请求头里就带了
      // 两个 SESSION，服务端只读第一个——读到旧的那条就把人打回登录页。
      final (jar, dir) = _jar();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/cas/'),
        [Cookie('SESSION', 'harvested')..path = '/cas/'],
      );
      await jar.saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/cas/login'),
        [Cookie('SESSION', 'from-server')..path = '/cas'],
      );

      final sent =
          await jar.loadForRequest(Uri.parse('https://cas.ruc.edu.cn/cas/login'));

      expect(sent.where((c) => c.name == 'SESSION'), hasLength(1));
      expect(sent.firstWhere((c) => c.name == 'SESSION').value, 'from-server');
    });

    test('不同名字的照旧各存各的', () async {
      // 去重只针对同名，别把整个主机的登录态一起清掉。
      final (jar, dir) = _jar();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/cas/'),
        [Cookie('CASTGC', 'tgt')..path = '/cas'],
      );
      await jar.saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/cas/login'),
        [Cookie('SESSION', 'session')..path = '/cas'],
      );

      final sent =
          await jar.loadForRequest(Uri.parse('https://cas.ruc.edu.cn/cas/login'));

      expect(sent.map((c) => c.name), containsAll(['CASTGC', 'SESSION']));
    });

    test('从磁盘载入之后再写也能清干净', () async {
      // 换一个罐子实例，走的是懒加载那条路。载进来的表是一层 cast 视图，静态
      // 类型说是 SerializableCookie，实际是 dynamic——直接遍历会在转换处抛
      // 「_Map<String, dynamic> is not a subtype of Map<String, ...>」，整个应用
      // 的每一次请求都会失败。踩过一次。
      final dir = Directory.systemTemp.createTempSync('rucgo_cookies');
      addTearDown(() => dir.deleteSync(recursive: true));

      LatestValueJar open() => LatestValueJar(PersistCookieJar(
            persistSession: true,
            storage: FileStorage('${dir.path}/'),
          ));

      await open().saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/cas/'),
        [Cookie('SESSION', 'harvested')..path = '/cas/'],
      );

      final reopened = open();
      await reopened.saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/cas/login'),
        [Cookie('SESSION', 'from-server')..path = '/cas'],
      );

      final sent = await reopened
          .loadForRequest(Uri.parse('https://cas.ruc.edu.cn/cas/login'));

      expect(sent.where((c) => c.name == 'SESSION'), hasLength(1));
      expect(sent.single.value, 'from-server');
    });

    test('作用域不相交的同名 Cookie 各存各的', () async {
      // my.ruc.edu.cn 上 /sopplus/ 与 /cas/ 各有一个 SESSION，它们不会出现在同一
      // 个请求里，本来就该并存。按名字一刀切会把门户的会话清掉。
      final (jar, dir) = _jar();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(
        Uri.parse('https://my.ruc.edu.cn/sopplus/'),
        [Cookie('SESSION', 'portal')..path = '/sopplus/'],
      );
      await jar.saveFromResponse(
        Uri.parse('https://my.ruc.edu.cn/cas/'),
        [Cookie('SESSION', 'cas')..path = '/cas/'],
      );

      final portal = await jar
          .loadForRequest(Uri.parse('https://my.ruc.edu.cn/sopplus/api'));

      expect(portal.single.value, 'portal');
    });

    test('采集来的写在根上，能盖掉服务端下发的那条', () async {
      // 反向的情形：新来的作用域比存量宽。重新登录之后带的必须是新会话。
      final (jar, dir) = _jar();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/cas/login'),
        [Cookie('SESSION', 'from-server')..path = '/cas'],
      );
      await jar.saveFromResponse(
        Uri.parse('https://cas.ruc.edu.cn/'),
        [Cookie('SESSION', 'harvested')..path = '/'],
      );

      final sent =
          await jar.loadForRequest(Uri.parse('https://cas.ruc.edu.cn/cas/login'));

      expect(sent.where((c) => c.name == 'SESSION'), hasLength(1));
      expect(sent.single.value, 'harvested');
    });

    test('另一个主机的同名 Cookie 不受牵连', () async {
      final (jar, dir) = _jar();
      addTearDown(() => dir.deleteSync(recursive: true));

      await jar.saveFromResponse(
        Uri.parse('https://zwlib.ruc.edu.cn/'),
        [Cookie('SESSION', 'library')..path = '/'],
      );
      await jar.saveFromResponse(
        Uri.parse('https://jyc.ruc.edu.cn/'),
        [Cookie('SESSION', 'campus')..path = '/'],
      );

      final library =
          await jar.loadForRequest(Uri.parse('https://zwlib.ruc.edu.cn/spa/'));

      expect(library.single.value, 'library');
    });
  });
}
