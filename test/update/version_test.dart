import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/update/version.dart';

void main() {
  test('与 docs/release.md 的表一致', () {
    expect(versionCodeOf('0.1.0-alpha.1'), 10001);
    expect(versionCodeOf('0.1.0-beta.1'), 10030);
    expect(versionCodeOf('0.1.0-rc.1'), 10070);
    expect(versionCodeOf('0.1.0'), 10099);
    expect(versionCodeOf('1.0.0'), 1000099);
  });

  test('先后与语义化版本一致', () {
    final ordered = [
      '0.1.0-alpha.3',
      '0.1.0-alpha.29',
      '0.1.0-beta.1',
      '0.1.0-beta.40',
      '0.1.0-rc.1',
      '0.1.0-rc.20',
      '0.1.0',
      '0.1.1-alpha.1',
      '0.2.0-beta.1',
      '1.0.0',
    ].map(versionCodeOf).toList();
    for (var i = 1; i < ordered.length; i++) {
      expect(ordered[i], greaterThan(ordered[i - 1]));
    }
  });

  test('超出档位、格式不对的直接报错', () {
    for (final bad in [
      '0.1.0-alpha.0',
      '0.1.0-alpha.30',
      '0.1.0-beta.41',
      '0.1.0-rc.21',
      '0.100.0',
      '0.1.100',
      '0.1',
      '0.1.0-dev.1',
      '0.1.0+3f2a1c9',
    ]) {
      expect(() => versionCodeOf(bad), throwsA(isA<VersionNameError>()), reason: bad);
    }
  });

  test('比较前去掉构建信息', () {
    expect(stripBuildMetadata('0.1.0-alpha.3+3f2a1c9'), '0.1.0-alpha.3');
    expect(stripBuildMetadata('0.1.0-alpha.3+dev'), '0.1.0-alpha.3');
    expect(stripBuildMetadata('0.1.0'), '0.1.0');
  });
}
