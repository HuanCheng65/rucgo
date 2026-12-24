import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'release_notes.dart';

/// 图文版的更新说明：主要的几项功能一项一块磁贴，点开是大图和几条短说明，其余的归在
/// 「其他更新」。更新面板与关于页的「本次更新」都用它，见 `ui/update/whats_new_view.dart`。
///
/// 写在 `assets/whats_new/whats_new.json`，图放在同一个文件夹，只留当前要发的这一版：
///
/// ```json
/// {
///   "version": "0.4.0",
///   "features": [
///     {
///       "title": "日程",
///       "size": "tall",
///       "open": "timetable",
///       "light": {"color": "#EEECE8", "ink": "#161413", "tile": "calendar-tile.webp", "hero": "calendar-hero.webp"},
///       "dark": {"color": "#141312", "ink": "#F2EFEC", "tile": "calendar-tile-dark.webp", "hero": "calendar-hero-dark.webp"},
///       "items": [{"title": "考试安排", "body": "按日期列出开考时间、考场和座位"}]
///     }
///   ],
///   "more": [{"title": "修复", "items": [{"body": "滑动公告正文时卡顿"}]}]
/// }
/// ```
///
/// 发布时 `tool/publish_update.sh` 把图传到更新渠道，把这份内容（图换成渠道上的路径）写进
/// `latest.json` 的 `whatsNew`。更新面板由旧版应用画，画不出新界面，所以界面的样子一律
/// 做成图带过来。
@immutable
class WhatsNew {
  const WhatsNew({required this.features, required this.more});

  final List<WhatsNewFeature> features;

  /// 「其他更新」里的几组。可以没有。
  final List<ReleaseNoteSection> more;

  /// 「其他更新」一共几条。
  int get moreCount => more.fold(0, (n, s) => n + s.items.length);

  /// 磁贴怎么排：一行一个 wide；一个 tall 右边叠两个 small；或两个 small 并排。
  /// 排不满时为 null。
  static List<List<WhatsNewFeature>>? rowsOf(List<WhatsNewFeature> features) {
    final rows = <List<WhatsNewFeature>>[];
    for (var i = 0; i < features.length;) {
      final take = switch (features[i].size) {
        WhatsNewSize.wide => 1,
        WhatsNewSize.tall => 3,
        WhatsNewSize.small => 2,
      };
      if (i + take > features.length) return null;
      final row = features.sublist(i, i + take);
      if (row.skip(1).any((f) => f.size != WhatsNewSize.small)) return null;
      rows.add(row);
      i += take;
    }
    return rows;
  }

  List<List<WhatsNewFeature>> get rows => rowsOf(features)!;

  /// 读 `latest.json` 的 `whatsNew`。格式不对就当没有（返回 null），退回文字版：说明好不好看
  /// 不值得挡住更新。
  static WhatsNew? fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    final list = raw['features'];
    if (list is! List<Object?>) return null;
    final features = <WhatsNewFeature>[];
    for (final item in list) {
      final feature = WhatsNewFeature._fromJson(item);
      if (feature == null) return null;
      features.add(feature);
    }
    if (features.isEmpty || rowsOf(features) == null) return null;
    final more = raw['more'];
    final sections = more == null ? const <ReleaseNoteSection>[] : ReleaseNoteSection.fromJson(more);
    if (sections == null) return null;
    return WhatsNew(features: features, more: sections);
  }

  /// 读打进包里的那份。不是 [version] 这一版的（发版时没换）返回 null。
  static WhatsNew? parseBundled(String source, {required String version}) {
    final json = jsonDecode(source);
    if (json is! Map<String, Object?> || json['version'] != version.split('+').first) return null;
    return fromJson(json);
  }

  static const assetDir = 'assets/whats_new';
  static const asset = '$assetDir/whats_new.json';
}

/// 磁贴的大小。宽 350 的面板里：wide 350×116，tall 171×208，small 171×100，图照这个比例做。
enum WhatsNewSize { wide, tall, small }

@immutable
class WhatsNewFeature {
  const WhatsNewFeature({
    required this.title,
    required this.headline,
    required this.size,
    required this.titled,
    required this.light,
    required this.dark,
    required this.items,
    this.open,
  });

  /// 功能的名字，写在磁贴左上角。
  final String title;

  /// 大图下面的标题，不给就用 [title]。
  final String headline;
  final WhatsNewSize size;

  /// 磁贴上写不写 [title]。图里已经有名字（字标）时不写。
  final bool titled;
  final WhatsNewArt light;
  final WhatsNewArt dark;
  final List<ReleaseNoteItem> items;

  /// 更新后从关于页能直接去的地方：服务页上功能的名字，或 `remi`（Remi 的设置）。认不出的不给按钮。
  final String? open;

  static WhatsNewFeature? _fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    final size = WhatsNewSize.values.asNameMap()[raw['size']];
    final light = WhatsNewArt._fromJson(raw['light']);
    final dark = WhatsNewArt._fromJson(raw['dark']);
    // 名字与条目的写法和分组的说明一样。
    final section = ReleaseNoteSection.fromJson([raw])?.firstOrNull;
    final headline = raw['headline'];
    final titled = raw['titled'] ?? true;
    final open = raw['open'];
    if (size == null || light == null || dark == null || section == null) return null;
    if (headline is! String? || titled is! bool || open is! String?) return null;
    return WhatsNewFeature(
      title: section.title,
      headline: headline ?? section.title,
      size: size,
      titled: titled,
      light: light,
      dark: dark,
      items: section.items,
      open: open,
    );
  }
}

/// 一项功能在浅色或深色下的图与颜色。
@immutable
class WhatsNewArt {
  const WhatsNewArt({required this.color, required this.ink, required this.tile, required this.hero});

  /// 图的底色（0xAARRGGBB），图没取到时先铺它。
  final int color;

  /// 磁贴上名字的颜色。
  final int ink;

  /// 图的相对路径：打进包里的相对 [WhatsNew.assetDir]，`latest.json` 里的相对更新渠道。
  final String tile;
  final String hero;

  static final _hex = RegExp(r'^#[0-9A-Fa-f]{6}$');

  static int? _color(Object? raw) =>
      raw is String && _hex.hasMatch(raw) ? 0xFF000000 | int.parse(raw.substring(1), radix: 16) : null;

  /// 只收相对路径：图必须和 `latest.json` 出自同一个发布渠道。
  static String? _path(Object? raw) {
    if (raw is! String || raw.isEmpty || raw.startsWith('/')) return null;
    final uri = Uri.tryParse(raw);
    return uri == null || uri.hasScheme || uri.hasAuthority ? null : raw;
  }

  static WhatsNewArt? _fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    final color = _color(raw['color']);
    final ink = _color(raw['ink']);
    final tile = _path(raw['tile']);
    final hero = _path(raw['hero']);
    if (color == null || ink == null || tile == null || hero == null) return null;
    return WhatsNewArt(color: color, ink: ink, tile: tile, hero: hero);
  }
}
