import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/update/manifest.dart';

/// tool/publish_update.sh 实际生成的一份（试运行），脚本与解析器对得上。
final _fixture = File('test/fixtures/update_latest.json').readAsStringSync();

Map<String, Object?> _json() => jsonDecode(_fixture) as Map<String, Object?>;

Matcher _error(String fragment) =>
    throwsA(isA<UpdateManifestError>().having((e) => e.reason, 'reason', contains(fragment)));

void main() {
  test('解析脚本生成的 latest.json', () {
    final info = UpdateInfo.parse(_fixture);
    final raw = _json();
    expect(info.versionName, raw['versionName']);
    expect(info.versionCode, raw['versionCode']);
    expect(info.notes, isNotEmpty);
    final arm64 = info.apks['arm64-v8a']!;
    expect(arm64.size, greaterThan(0));
    expect(arm64.sha256, hasLength(64));
    expect(arm64.url.toString(), '$updateBaseUrl/${arm64.path}');
    expect(info.minSupported, isNull);
  });

  test('可选的 minSupported', () {
    final raw = _json()..['minSupported'] = '0.1.0-alpha.1';
    final info = UpdateInfo.parse(jsonEncode(raw));
    expect(info.minSupportedCode, 10001);
  });

  test('按设备 ABI 挑包，优先的在前', () {
    final info = UpdateInfo.parse(_fixture);
    expect(info.apkFor(['x86', 'arm64-v8a', 'armeabi-v7a'])!.abi, 'arm64-v8a');
    expect(info.apkFor(['mips']), isNull);
  });

  test('坏 JSON', () {
    expect(() => UpdateInfo.parse('{"versionName": '), _error('不是合法的 JSON'));
    expect(() => UpdateInfo.parse('[]'), _error('顶层不是对象'));
  });

  test('缺字段，说出缺哪一项', () {
    for (final key in ['versionName', 'versionCode', 'publishedAt', 'notes', 'apk']) {
      final raw = _json()..remove(key);
      expect(() => UpdateInfo.parse(jsonEncode(raw)), _error('缺少 $key'), reason: key);
    }
    final raw = _json();
    ((raw['apk'] as Map)['arm64-v8a'] as Map).remove('sha256');
    expect(() => UpdateInfo.parse(jsonEncode(raw)), _error('缺少 apk.arm64-v8a.sha256'));
  });

  test('字段类型不对', () {
    final raw = _json()..['versionCode'] = '10003';
    expect(() => UpdateInfo.parse(jsonEncode(raw)), _error('versionCode 的类型'));
    final notes = _json()..['notes'] = ['一条', 2];
    expect(() => UpdateInfo.parse(jsonEncode(notes)), _error('notes 第 2 条'));
  });

  test('版本号与版本名对不上', () {
    final raw = _json()..['versionCode'] = (_json()['versionCode'] as int) + 2000;
    expect(() => UpdateInfo.parse(jsonEncode(raw)), _error('算出的是'));
  });

  test('minSupported 比这一版还新', () {
    final raw = _json()..['minSupported'] = '9.0.0';
    expect(() => UpdateInfo.parse(jsonEncode(raw)), _error('比这一版还新'));
  });

  test('安装包必须是相对路径、要有 arm64、摘要格式对', () {
    Map<String, Object?> withApk(void Function(Map<String, Object?> arm64) edit) {
      final raw = _json();
      edit((raw['apk'] as Map)['arm64-v8a'] as Map<String, Object?>);
      return raw;
    }

    expect(
        () => UpdateInfo.parse(
            jsonEncode(withApk((a) => a['path'] = 'https://evil.example/a.apk'))),
        _error('不是相对路径'));
    expect(() => UpdateInfo.parse(jsonEncode(withApk((a) => a['path'] = '/a.apk'))),
        _error('不是相对路径'));
    expect(() => UpdateInfo.parse(jsonEncode(withApk((a) => a['sha256'] = 'ABC'))),
        _error('64 位小写十六进制'));

    final noArm64 = _json();
    final apk = noArm64['apk'] as Map<String, Object?>;
    apk['x86_64'] = apk.remove('arm64-v8a');
    expect(() => UpdateInfo.parse(jsonEncode(noArm64)), _error('没有 arm64-v8a'));
  });
}
