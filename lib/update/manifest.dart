import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'release_notes.dart';
import 'version.dart';
import 'whats_new.dart';

/// 发布渠道（Cloudflare R2 的 rucgo-releases 桶）的公开地址，`latest.json`、`beta.json`
/// 与各个安装包都在它下面。是桶在 R2 里绑的自定义域名。0.1.0 及以前的版本用的是
/// `rucgo.huanchengfly.top`，那个域名要一直绑着，否则旧版收不到更新。
///
/// 打测试包时可以用 `--dart-define=RUCGO_UPDATE_BASE_URL=…` 换成本地的假渠道，在
/// 模拟器上走一遍检查、下载、校验失败；正式包不传，就是这个地址。
const updateBaseUrl = String.fromEnvironment(
  'RUCGO_UPDATE_BASE_URL',
  defaultValue: 'https://dl.rucgo.rion.moe',
);

/// 最新正式版的说明文件，`tool/publish_update.sh` 生成并上传。
Uri get latestManifestUrl => Uri.parse('$updateBaseUrl/latest.json');

/// 最新测试版的说明文件，格式与 `latest.json` 相同。没发过测试版时不存在。
Uri get betaManifestUrl => Uri.parse('$updateBaseUrl/beta.json');

/// `latest.json` 对不上约定的格式。发布出了错，照实报，不猜。
class UpdateManifestError implements Exception {
  UpdateManifestError(this.reason);

  final String reason;

  @override
  String toString() => 'UpdateManifestError($reason)';
}

/// 某一种 ABI 的安装包。
@immutable
class ApkAsset {
  const ApkAsset({required this.path, required this.size, required this.sha256});

  /// 相对 [updateBaseUrl] 的路径。
  final String path;

  /// 字节数。
  final int size;

  /// 小写十六进制的 SHA-256。
  final String sha256;

  Uri get url => Uri.parse('$updateBaseUrl/').resolve(path);
}

/// `latest.json` 说的那个版本。
///
/// 格式：
///
/// ```json
/// {
///   "versionName": "0.2.0-beta.1",
///   "versionCode": 20030,
///   "publishedAt": "2026-12-01T10:00:00+08:00",
///   "minSupported": "0.1.0-beta.1",
///   "notes": ["新增……", "修正……"],
///   "sections": [{"title": "Remi", "items": [{"title": "代办更多事项", "body": "……"}]}],
///   "apk": {
///     "arm64-v8a": {"path": "apk/0.2.0-beta.1/rucgo-0.2.0-beta.1-arm64-v8a.apk",
///                   "size": 20123456, "sha256": "…"}
///   }
/// }
/// ```
///
/// `minSupported` 可省；低于它的版本要强制提示更新。`apk` 按 ABI 给，每一种各有
/// 大小与摘要，至少要有 arm64-v8a。
///
/// `sections` 可省，是分组的更新说明（见 [ReleaseNoteSection]），有就按组显示；
/// `whatsNew` 可省，是图文版（见 [WhatsNew]），有就优先用它。
/// `notes` 是同一份说明的逐行简版，0.1.0-beta.3 以前的应用只认它，所以一直要给。
@immutable
class UpdateInfo {
  const UpdateInfo({
    required this.versionName,
    required this.versionCode,
    required this.publishedAt,
    required this.notes,
    required this.apks,
    this.minSupported,
    this.sections = const [],
    this.whatsNew,
  });

  final String versionName;
  final int versionCode;
  final DateTime publishedAt;

  /// 更新说明，一条一句。
  final List<String> notes;

  /// 分组的更新说明；没给或格式不对时为空，退回 [notes]。
  final List<ReleaseNoteSection> sections;

  /// 图文版的更新说明；没给或格式不对时为 null，退回 [sections]。
  final WhatsNew? whatsNew;

  /// ABI（如 `arm64-v8a`）→ 安装包。
  final Map<String, ApkAsset> apks;

  /// 最低仍可用的版本名。
  final String? minSupported;

  /// 低于它的版本要强制提示更新；没给时为 null。
  int? get minSupportedCode =>
      minSupported == null ? null : versionCodeOf(minSupported!);

  /// 按设备支持的 ABI（优先的在前）挑安装包。一种都对不上时为 null。
  ({String abi, ApkAsset apk})? apkFor(List<String> supportedAbis) {
    for (final abi in supportedAbis) {
      final apk = apks[abi];
      if (apk != null) return (abi: abi, apk: apk);
    }
    return null;
  }

  /// 解析 `latest.json` 的原文。格式不对时抛 [UpdateManifestError]，说清是哪一项。
  factory UpdateInfo.parse(String source) {
    final Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException catch (e) {
      throw UpdateManifestError('不是合法的 JSON：${e.message}');
    }
    if (decoded is! Map<String, Object?>) {
      throw UpdateManifestError('顶层不是对象');
    }
    final json = decoded;

    final versionName = _require<String>(json, 'versionName');
    final versionCode = _require<int>(json, 'versionCode');
    final int expected;
    try {
      expected = versionCodeOf(versionName);
    } on VersionNameError catch (e) {
      throw UpdateManifestError('versionName 不合规则：${e.reason}');
    }
    if (versionCode != expected) {
      throw UpdateManifestError(
          'versionCode 是 $versionCode，但 versionName「$versionName」算出的是 $expected');
    }

    final publishedRaw = _require<String>(json, 'publishedAt');
    final publishedAt = DateTime.tryParse(publishedRaw);
    if (publishedAt == null) {
      throw UpdateManifestError('publishedAt「$publishedRaw」不是 ISO 8601 时间');
    }

    final notesRaw = _require<List<Object?>>(json, 'notes');
    final notes = [
      for (final (i, note) in notesRaw.indexed)
        if (note is String)
          note
        else
          throw UpdateManifestError('notes 第 ${i + 1} 条不是字符串'),
    ];

    final minSupported = json['minSupported'];
    if (minSupported != null) {
      if (minSupported is! String) {
        throw UpdateManifestError('minSupported 不是字符串');
      }
      final int minCode;
      try {
        minCode = versionCodeOf(minSupported);
      } on VersionNameError catch (e) {
        throw UpdateManifestError('minSupported 不合规则：${e.reason}');
      }
      if (minCode > versionCode) {
        throw UpdateManifestError('minSupported「$minSupported」比这一版还新');
      }
    }

    final apkRaw = _require<Map<String, Object?>>(json, 'apk');
    final apks = {
      for (final MapEntry(key: abi, value: entry) in apkRaw.entries)
        abi: _parseApk(abi, entry),
    };
    if (!apks.containsKey('arm64-v8a')) {
      throw UpdateManifestError('apk 里没有 arm64-v8a');
    }

    return UpdateInfo(
      versionName: versionName,
      versionCode: versionCode,
      publishedAt: publishedAt,
      notes: notes,
      sections: ReleaseNoteSection.fromJson(json['sections']) ?? const [],
      whatsNew: WhatsNew.fromJson(json['whatsNew']),
      apks: apks,
      minSupported: minSupported as String?,
    );
  }
}

final _sha256 = RegExp(r'^[0-9a-f]{64}$');

ApkAsset _parseApk(String abi, Object? raw) {
  if (raw is! Map<String, Object?>) {
    throw UpdateManifestError('apk.$abi 不是对象');
  }
  final path = _require<String>(raw, 'path', 'apk.$abi.');
  // 只收相对路径：安装包必须和 latest.json 出自同一个发布渠道。
  final parsed = Uri.tryParse(path);
  if (parsed == null || parsed.hasScheme || parsed.hasAuthority || path.startsWith('/')) {
    throw UpdateManifestError('apk.$abi.path「$path」不是相对路径');
  }
  final size = _require<int>(raw, 'size', 'apk.$abi.');
  if (size <= 0) throw UpdateManifestError('apk.$abi.size 是 $size');
  final sha256 = _require<String>(raw, 'sha256', 'apk.$abi.');
  if (!_sha256.hasMatch(sha256)) {
    throw UpdateManifestError('apk.$abi.sha256 不是 64 位小写十六进制');
  }
  return ApkAsset(path: path, size: size, sha256: sha256);
}

T _require<T>(Map<String, Object?> json, String key, [String prefix = '']) {
  final value = json[key];
  if (value == null) throw UpdateManifestError('缺少 $prefix$key');
  if (value is T) return value as T;
  throw UpdateManifestError('$prefix$key 的类型是 ${value.runtimeType}，应为 $T');
}
