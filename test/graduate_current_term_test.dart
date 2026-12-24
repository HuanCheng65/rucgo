import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/graduate_repository.dart';
import 'package:rucgo/systems/json.dart';

const _terms = {
  'code': '0',
  'datas': {
    'kfdxnxqcx': {
      'rows': [
        {'XNXQDM': '20262', 'XNXQDM_DISPLAY': '2026-2027学年 第二学期'},
        {'XNXQDM': '20261', 'XNXQDM_DISPLAY': '2026-2027学年 第一学期'},
      ],
    },
  },
};

/// 第二学期已经开放，还一门课都没有。
class _Sessions implements SessionManager {
  final asked = <String>[];

  @override
  Future<Response<dynamic>> postForm(RemoteSystem system, Uri url, Map<String, String> fields) async {
    final Object body;
    if (url.pathSegments.last == 'kfdxnxqcx.do') {
      body = _terms;
    } else {
      asked.add(fields['XNXQDM']!);
      final full = asJsonObject(File('test/fixtures/timetable.json').readAsStringSync());
      body = fields['XNXQDM'] == '20261' ? full : _emptied(full);
    }
    return Response(requestOptions: RequestOptions(path: '$url'), data: body, statusCode: 200);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

Map<String, dynamic> _emptied(Map<String, dynamic> body) => {
  for (final MapEntry(:key, :value) in body.entries)
    key: key == 'rwList' || key == 'jgList' ? const <Object>[] : value is Map<String, dynamic> ? _emptied(value) : value,
};

class _Cache implements JsonCache {
  final _stored = <String, Object?>{};

  @override
  Future<Cached<Object?>?> read(String key) async =>
      _stored.containsKey(key) ? Cached(value: _stored[key], fetchedAt: DateTime(2026, 12, 24)) : null;

  @override
  Future<void> write(String key, Object? body, {DateTime? at}) async => _stored[key] = body;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

void main() {
  // 2026-12-24 真机：第十六周打开日程页，停在一门课都没有的第二学期。
  test('下学期提前开放、还没排课时，默认仍是已经开学的那个学期', () async {
    final sessions = _Sessions(), cache = _Cache();
    final repo = GraduateRepository(sessions, cache, tintSlots: 8);
    final terms = await repo.terms();
    expect(terms.map((t) => t.code), ['20262', '20261']);
    expect(repo.defaultTerm(terms).code, '20261');
    expect((await repo.timetable(terms.first)).timetable.courses, isEmpty);

    // 下次打开，还没联网时也认得。
    final again = GraduateRepository(_Sessions(), cache, tintSlots: 8);
    final stored = (await again.cachedTerms())!.value;
    expect(again.defaultTerm(stored).code, '20261');

    // 开学日存着的不再为认学期多取一次。
    sessions.asked.clear();
    await repo.terms();
    expect(sessions.asked, ['20262']);
  });
}
