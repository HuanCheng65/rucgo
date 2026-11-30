/// 版本名与安卓版本号的换算，与 `android/app/build.gradle.kts` 的 `versionCodeOf`
/// 一一对应。规则见 docs/release.md。
///
/// 比较新旧只用这里算出的号码，不用安装包里的 versionCode：按 ABI 分包时 Flutter
/// 给每个包另加 ABI 的偏移（arm64 加 2000），装在手机上的号码与版本名算出的不是
/// 同一套数，混着比会把旧版当成新版。
library;

final _versionName =
    RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta|rc)\.(\d+))?$');

/// 版本名不合规则。是发布出了错（`latest.json` 写错、打包没按 docs/release.md），
/// 不是用户能处理的事。
class VersionNameError implements Exception {
  VersionNameError(this.name, this.reason);

  final String name;
  final String reason;

  @override
  String toString() => 'VersionNameError(「$name」$reason)';
}

/// 由版本名算出版本号：主 × 1000000 + 次 × 10000 + 修订 × 100 + 档位。
///
/// [name] 不带构建信息（`+3f2a1c9`）；带构建信息的先用 [stripBuildMetadata]。
int versionCodeOf(String name) {
  final m = _versionName.firstMatch(name);
  if (m == null) {
    throw VersionNameError(name, '不是「主.次.修订」或「主.次.修订-alpha|beta|rc.N」');
  }
  final major = int.parse(m[1]!);
  final minor = int.parse(m[2]!);
  final patch = int.parse(m[3]!);
  if (minor > 99 || patch > 99) {
    throw VersionNameError(name, '的次版本、修订号超过 99，版本号放不下');
  }
  final n = m[5] == null ? null : int.parse(m[5]!);
  final slot = switch (m[4]) {
    null => 99,
    'alpha' when n! >= 1 && n <= 29 => n,
    'beta' when n! >= 1 && n <= 40 => 29 + n,
    'rc' when n! >= 1 && n <= 20 => 69 + n,
    _ => throw VersionNameError(name, '的预发布序号超出档位（alpha 1–29、beta 1–40、rc 1–20）'),
  };
  return major * 1000000 + minor * 10000 + patch * 100 + slot;
}

/// 去掉语义化版本的构建信息：`0.1.0-alpha.3+3f2a1c9` → `0.1.0-alpha.3`。
///
/// release 包的版本名带提交号，debug 包带 `+dev`，见 docs/release.md。
String stripBuildMetadata(String name) {
  final plus = name.indexOf('+');
  return plus < 0 ? name : name.substring(0, plus);
}
