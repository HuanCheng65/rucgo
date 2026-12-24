import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/update/manifest.dart';
import 'package:rucgo/update/whats_new.dart';

import '../support/update.dart';

const _art = {'color': '#EEECE8', 'ink': '#161413', 'tile': 'a.webp', 'hero': 'b.webp'};

Map<String, Object?> _feature(String size, {Map<String, Object?> light = _art}) => {
      'title': '日程',
      'size': size,
      'light': light,
      'dark': _art,
      'items': [
        {'title': '考试安排', 'body': '按日期列出开考时间、考场和座位'}
      ],
    };

WhatsNew? _parse(List<Map<String, Object?>> features, [Object? more]) =>
    WhatsNew.fromJson(jsonDecode(jsonEncode({'features': features, 'more': ?more})));

void main() {
  test('仓库里的这份读得出来，用到的图都在', () {
    final source = File(WhatsNew.asset).readAsStringSync();
    final version = (jsonDecode(source) as Map<String, Object?>)['version']! as String;
    final content = WhatsNew.parseBundled(source, version: '$version+abcdef0');
    expect(content, isNotNull, reason: '格式不对，或磁贴排不满一行');
    final used = {
      for (final f in content!.features)
        for (final art in [f.light, f.dark]) ...[art.tile, art.hero],
    };
    final files = {
      for (final f in Directory(WhatsNew.assetDir).listSync())
        if (f.path.endsWith('.webp')) f.uri.pathSegments.last,
    };
    expect(files, used, reason: '缺图，或留着旧版的图');
  });

  test('打进包里的不是这一版的，不显示', () {
    final source = jsonEncode({
      'version': '0.3.0',
      'features': [_feature('wide')]
    });
    expect(WhatsNew.parseBundled(source, version: '0.3.0+abcdef0'), isNotNull);
    expect(WhatsNew.parseBundled(source, version: '0.3.1+abcdef0'), isNull);
  });

  test('磁贴按大小成行，排不满的不要', () {
    final content = _parse([for (final s in ['wide', 'tall', 'small', 'small', 'small', 'small']) _feature(s)])!;
    expect(content.rows.map((r) => r.length), [1, 3, 2]);
    expect(_parse([_feature('small')]), isNull);
    expect(_parse([_feature('tall'), _feature('small')]), isNull);
    expect(_parse([_feature('small'), _feature('wide')]), isNull);
    expect(_parse([]), isNull);
  });

  test('写错的当没有，图只收相对路径', () {
    expect(_parse([_feature('huge')]), isNull);
    expect(_parse([_feature('wide', light: {..._art, 'color': 'red'})]), isNull);
    for (final path in ['https://example.com/a.webp', '//example.com/a.webp', '/a.webp', '']) {
      expect(_parse([_feature('wide', light: {..._art, 'tile': path})]), isNull, reason: path);
    }
  });

  test('「其他更新」数各组一共几条', () {
    final content = _parse([_feature('wide')], [
      {'title': '更新', 'items': [{'title': '活动', 'body': '标明名额'}, {'body': '甲'}]},
      {'title': '修复', 'items': [{'body': '乙'}]},
    ])!;
    expect(content.moreCount, 3);
    expect(content.more.last.title, '修复');
  });

  test('latest.json 带图文版就读出来，写错了退回文字版', () {
    UpdateInfo parse(String? whatsNew) => UpdateInfo.parse(fakeManifest(whatsNew: whatsNew));
    expect(parse(null).whatsNew, isNull);
    expect(parse(jsonEncode({'features': [_feature('wide')]})).whatsNew!.features.single.title, '日程');
    expect(parse('{"features":[{}]}').whatsNew, isNull);
    expect(parse('"x"').notes, isNotEmpty);
  });
}
