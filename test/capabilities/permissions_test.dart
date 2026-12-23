/// 每个能力归哪一项权限：读用户数据的不能漏。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/permissions.dart';

/// 不用问用户的：公开信息、应用自己的东西、写剪贴板。新加的能力要么归进权限，要么写在这里。
const _public = {
  // 学校公开的：通知、地点、教室、课程、校历、活动、场馆、办事指南、要填的表。
  'academic.courses.search', 'academic.rooms.free', 'calendar.terms.list', 'activities.list', 'hall.matters.search',
  'sports.crowd.get', 'canteen.crowd.get', 'evaluation.batches.list', 'repair.form.get', 'visitor.options.get',
  'spaces.rooms', 'spaces.slots', 'space.venues.list', 'space.types.list', 'space.dates.list', 'space.rooms.list',
  'space.form.get', 'notices.search', 'notices.get', 'places.search',
  // 应用自己的，或只是打开页面。
  'page.open', 'plugin.return', 'store.', 'files.', 'tile.', 'clock.', 'media.', 'app.publish', 'permission.', 'clipboard.', 'net.fetch',
};

void main() {
  test('读数据的能力都归了一项权限，或是公开的', () {
    final names = <String>{};
    for (final f in Directory('lib/capabilities').listSync(recursive: true).whereType<File>()) {
      for (final m in RegExp(r"name: '([a-zA-Z]+\.[a-zA-Z.]+)',\s*version: \d+,\s*consequence: Consequence\.(\w+)").allMatches(f.readAsStringSync())) {
        if (m[2] == 'read') names.add(m[1]!);
      }
    }
    expect(names.length, greaterThan(30));
    final loose = [
      for (final n in names)
        if (permissionOf(n) == null && !_public.any((p) => p.endsWith('.') ? n.startsWith(p) : n == p)) n,
    ];
    printOnFailure('$loose');
    expect(loose, isEmpty);
  });

  test('app.json 的声明：用途、后台用途、交给能力层核对的那一份', () {
    final d = DeclaredPermissions.of({
      'api': 2,
      'scopes': ['store', 'net:a.com'],
      'permissions': {
        'sms': {'use': '整理取件码', 'background': '有新快递时提醒'},
        'notify': '截止提醒',
        'card': '  ',
        'nothing': 'x',
      },
    });
    expect(d.api, 2);
    expect(d.purposes, {
      AppPermission.sms: (use: '整理取件码', background: '有新快递时提醒'),
      AppPermission.notify: (use: '截止提醒', background: null),
    });
    expect(d.granted, {'store', 'net:a.com', 'can:sms', 'can:notify', 'api:2'});
    expect(DeclaredPermissions.of(const {}).api, 1);
  });

  test('联网按主机要权限；从统一认证登录的算目标系统；匿名的不要', () {
    const scopes = {'school:lib.ruc.edu.cn', 'net:a.com'};
    PermissionNeed? need(String url) => permissionNeed('net.fetch', {'url': url}, scopes);
    expect(need('https://lib.ruc.edu.cn/x')?.key, 'school:lib.ruc.edu.cn');
    expect(need('https://cas.ruc.edu.cn/login?service=https%3A%2F%2Flib.ruc.edu.cn%2F')?.key, 'school:lib.ruc.edu.cn');
    expect(need('https://a.com/'), isNull);
  });
}
