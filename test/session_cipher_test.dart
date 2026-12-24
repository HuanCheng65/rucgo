import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_cipher.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/token_vault.dart';
import 'package:rucgo/auth/topology.dart';

final _site = Uri.parse('https://my.ruc.edu.cn/');

LatestValueJar _jar(Directory dir, SessionCipher? cipher) => LatestValueJar(PersistCookieJar(
    persistSession: true, storage: SealedCookieStorage(dir.path, cipher: () async => cipher)));

List<Cookie> _cookies(String value) => [
      Cookie('SESSION', value)..path = '/',
      Cookie('WIDE', value)
        ..path = '/'
        ..domain = '.ruc.edu.cn',
    ];

Future<Map<String, String>> _sent(CookieJar jar) async =>
    {for (final c in await jar.loadForRequest(_site)) c.name: c.value};

List<File> _files(Directory dir) => dir.listSync(recursive: true).whereType<File>().toList();

bool _leaks(Directory dir, String secret) =>
    _files(dir).any((f) => latin1.decode(f.readAsBytesSync()).contains(secret));

void main() {
  late Directory dir;
  late SessionCipher cipher;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('rucgo_sealed');
    cipher = SessionCipher(SessionCipher.randomBytes(32));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('加密', () {
    test('解得开自己加密的，每次密文都不同', () {
      expect(cipher.open(cipher.seal('登录状态')), '登录状态');
      for (var n = 0; n < 200; n++) {
        expect(cipher.open(cipher.seal('x' * n)), 'x' * n);
      }
      expect(cipher.seal('a'), isNot(cipher.seal('a')));
    });

    test('换了密钥、改过、截断的都打不开', () {
      final sealed = cipher.seal('登录状态');
      expect(SessionCipher(SessionCipher.randomBytes(32)).open(sealed), isNull);
      expect(cipher.open(Uint8List.fromList(sealed)..last ^= 1), isNull);
      for (var n = 0; n < sealed.length; n++) {
        expect(cipher.open(Uint8List.sublistView(sealed, 0, n)), isNull, reason: '截到 $n');
      }
    });
  });

  test('与标准的 ChaCha20-Poly1305 一致', () {
    // 用 Python 的 cryptography 库算出来的：密钥 0x80…0x9f，随机数 0…11。
    const sealed = '822f8015c922cfb32404cb9b2746b6c708c03c6893ab1425d8845cad6e5988879627c27f6e160003d541d5c9'
        '22a5cc9aff2c3548cc9f0a16873d9fab6d86a057f990260919726e9b31a97676accd41ab8bae487e1694b1fa'
        '2362879238830883d5fd385060c93935c02297ff9b0e7270';
    final bytes = [
      0x52, 0x47, 0x53, 0x01, //
      for (var i = 0; i < 12; i++) i,
      for (var i = 0; i < sealed.length; i += 2) int.parse(sealed.substring(i, i + 2), radix: 16),
    ];
    final known = SessionCipher(Uint8List.fromList(List.generate(32, (i) => 0x80 + i)));
    expect(known.open(Uint8List.fromList(bytes)), '登录状态' * 8);
  });

  group('密钥', () {
    test('第一次生成，之后一直是同一把', () async {
      final first = await SessionCipher.load();
      final again = await SessionCipher.load();
      expect(again!.open(first!.seal('x')), 'x');
    });

    test('同时第一次用到也只生成一把', () async {
      final all = await Future.wait([for (var i = 0; i < 4; i++) SessionCipher.load()]);
      final sealed = all.first!.seal('x');
      expect([for (final c in all) c!.open(sealed)], everyElement('x'));
      expect(await const FlutterSecureStorage().readAll(), hasLength(1));
    });
  });

  group('Cookie 罐', () {
    test('文件里看不到内容，重新打开读得出', () async {
      await _jar(dir, cipher).saveFromResponse(_site, _cookies('SECRET'));
      expect(_files(dir), isNotEmpty);
      expect(_leaks(dir, 'SECRET'), isFalse);
      expect(await _sent(_jar(dir, cipher)), {'SESSION': 'SECRET', 'WIDE': 'SECRET'});
    });

    test('以前版本的明文接着用，打开后全部换成密文', () async {
      final old = PersistCookieJar(persistSession: true, storage: FileStorage('${dir.path}/'));
      await old.saveFromResponse(_site, _cookies('SECRET'));
      await old.saveFromResponse(Uri.parse('https://lib.ruc.edu.cn/'), [Cookie('L', 'SECRET')]);
      expect(_leaks(dir, 'SECRET'), isTrue);
      expect(await _sent(_jar(dir, cipher)), {'SESSION': 'SECRET', 'WIDE': 'SECRET'});
      expect(_leaks(dir, 'SECRET'), isFalse);
      expect(_files(dir).map((f) => SessionCipher.isSealed(f.readAsBytesSync())), everyElement(isTrue));
    });

    test('密钥没了：旧文件丢弃，照常存新的', () async {
      await _jar(dir, cipher).saveFromResponse(_site, _cookies('OLD'));
      final other = SessionCipher(SessionCipher.randomBytes(32));
      final jar = _jar(dir, other);
      expect(await _sent(jar), isEmpty);
      await jar.saveFromResponse(_site, _cookies('NEW'));
      expect(await _sent(_jar(dir, other)), {'SESSION': 'NEW', 'WIDE': 'NEW'});
    });

    test('取不到密钥：只留在内存里，不写明文，也不动已有的文件', () async {
      await _jar(dir, cipher).saveFromResponse(_site, _cookies('OLD'));
      final jar = _jar(dir, null);
      await jar.saveFromResponse(_site, _cookies('SECRET'));
      expect(await _sent(jar), {'SESSION': 'SECRET', 'WIDE': 'SECRET'});
      expect(_leaks(dir, 'SECRET'), isFalse);
      expect(await _sent(_jar(dir, cipher)), {'SESSION': 'OLD', 'WIDE': 'OLD'});
    });

    test('退出登录时没有密钥也把文件删掉', () async {
      await _jar(dir, cipher).saveFromResponse(_site, _cookies('OLD'));
      await _jar(dir, null).deleteAll();
      expect(_files(dir), isEmpty);
    });

    test('同时第一次用到：刚写进去的不会被晚载入的盖掉', () async {
      await _jar(dir, cipher).saveFromResponse(_site, _cookies('OLD'));
      final jar = _jar(dir, cipher);
      await Future.wait([
        jar.saveFromResponse(_site, _cookies('NEW')),
        for (var i = 0; i < 5; i++) jar.loadForRequest(_site),
      ]);
      expect(await _sent(jar), {'SESSION': 'NEW', 'WIDE': 'NEW'});
      expect(await _sent(_jar(dir, cipher)), {'SESSION': 'NEW', 'WIDE': 'NEW'});
    });
  });

  group('教务凭据', () {
    test('以前版本的明文读得出，并换成密文', () async {
      final file = File('${dir.path}/t.json')..writeAsStringSync('{"undergraduate":"SECRET"}');
      final vault = FileTokenVault(file, cipher: () async => cipher);
      expect(await vault.read(SystemId.undergraduate), 'SECRET');
      expect(_leaks(dir, 'SECRET'), isFalse);
      expect(await vault.read(SystemId.undergraduate), 'SECRET');
    });

    test('取不到密钥：只留在内存里，清掉时文件也删', () async {
      final file = File('${dir.path}/t.json')..writeAsBytesSync(cipher.seal('{"undergraduate":"OLD"}'));
      final vault = FileTokenVault(file, cipher: () async => null);
      await vault.write(SystemId.undergraduate, 'SECRET');
      expect(await vault.read(SystemId.undergraduate), 'SECRET');
      expect(_leaks(dir, 'SECRET'), isFalse);
      await vault.clear();
      expect(await vault.read(SystemId.undergraduate), isNull);
      expect(file.existsSync(), isFalse);
    });
  });
}
