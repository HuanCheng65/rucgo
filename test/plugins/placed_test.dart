/// 开放的每一处都真的放在页面上：声明了、写进了 SDK，却没有哪个页面用它的，应用改了不会有任何变化。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/details.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/ui.dart';

void main() {
  /// 包装点的名字 → Dart 里的常量名。
  final declared = <String, String>{};
  for (final f in Directory('lib/plugins').listSync().whereType<File>()) {
    final source = f.readAsStringSync();
    for (final m in RegExp(r"const (\w+) = (?:Wrap|Slot|Item)Point<[^']*'([\w.-]+@\d+)'").allMatches(source)) {
      declared[m[2]!] = m[1]!;
    }
  }
  final pages = [
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.dart') && !f.path.startsWith('lib/plugins/')) f.readAsStringSync(),
  ].join('\n');

  test('每个包装点、空位都有页面在用', () {
    for (final p in openWrapPoints) {
      if (isPagePoint(p.name) || slotOwner(p.name) != p.name) continue;
      final name = declared[p.name];
      expect(name, isNotNull, reason: '${p.name} 没找到声明');
      expect(RegExp('\\b$name\\b').hasMatch(pages), isTrue, reason: '${p.name}（$name）没有哪个页面在用');
    }
  });

  test('列表项里都有空位，每种列表项的页面都画了它们', () {
    final source = [for (final f in Directory('lib/plugins').listSync().whereType<File>()) f.readAsStringSync()].join('\n');
    for (final p in openWrapPoints.whereType<ItemPoint<Object?>>()) {
      final name = declared[p.name]!;
      // 只在 PluginWrap.item 里用，空位才在；另写一个 PluginWrap 就漏了。
      expect(RegExp('PluginWrap\\(\\s*point: $name\\b').hasMatch(pages), isFalse, reason: '$name 要用 PluginWrap.item');
    }
    for (final m in RegExp(r'final (\w+Slots) = ItemSlots').allMatches(source)) {
      expect(pages, contains(m[1]!), reason: '${m[1]} 没有哪个页面在用');
    }
  });

  test('每个整页都有地方打开', () {
    final source = File('lib/plugins/points.dart').readAsStringSync();
    for (final p in AppPages.all) {
      final name = RegExp("static const (\\w+) = \\w+(?:<[^>]*>)?\\(\\s*'${RegExp.escape(p.name)}'").firstMatch(source)?[1];
      expect(name, isNotNull, reason: p.name);
      expect(pages, contains('AppPages.$name'), reason: '${p.name} 没有地方经过它打开');
    }
  });

  test('有详情的都有空位，空位都说明了在哪', () {
    for (final p in detailSlots) {
      expect(p, isA<SlotPoint<Object?>>());
      expect(p.name, contains('.detail@'));
      expect(detailSamples[p.name], isNotEmpty, reason: '${p.name} 没有样例数据，rucgo check 试不到');
    }
  });
}
