import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/cache.dart';

void main() {
  late Directory dir;
  late JsonCache cache;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('rucgo-cache');
    cache = JsonCache(dir);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('存进去的原样读得出来，并带着取回的时间', () async {
    final at = DateTime(2026, 9, 5, 1, 38);
    await cache.write('timetable-20261', {'code': 1, 'rwList': <dynamic>[]}, at: at);

    final read = await cache.read('timetable-20261');

    expect(read!.fetchedAt, at);
    expect(read.value, {'code': 1, 'rwList': <dynamic>[]});
  });

  test('没存过就是 null，不是空对象', () async {
    // 「没有缓存」与「缓存里是一份空课表」是两回事：后者该照样画出来。
    expect(await cache.read('timetable-20252'), isNull);
  });

  test('按键分开存，旧学期的不会被新学期挤掉', () async {
    // 跨学期留着是有意的：占几十 KB，而没网时想翻上学期的课表，那是唯一一份。
    await cache.write('timetable-20261', {'code': 1});
    await cache.write('timetable-20252', {'code': 2});

    expect((await cache.read('timetable-20261'))!.value, {'code': 1});
    expect((await cache.read('timetable-20252'))!.value, {'code': 2});
  });

  test('重写同一个键是覆盖', () async {
    await cache.write('terms', {'v': 1}, at: DateTime(2026, 9, 1));
    await cache.write('terms', {'v': 2}, at: DateTime(2026, 9, 5));

    final read = await cache.read('terms');

    expect(read!.value, {'v': 2});
    expect(read.fetchedAt, DateTime(2026, 9, 5));
  });

  test('缓存坏了就抛，不当成没有缓存', () async {
    // 当成「没缓存」的话，症状是缓存莫名其妙不生效，查起来毫无头绪。
    File('${dir.path}/terms.json').writeAsStringSync('{"body": {}}');

    expect(cache.read('terms'), throwsA(isA<FormatException>()),
        reason: '少了取回时间');

    File('${dir.path}/terms.json').writeAsStringSync('[1, 2]');

    expect(cache.read('terms'), throwsA(isA<FormatException>()),
        reason: '顶层不是信封');
  });

  test('写到一半留下的临时文件不会被当成缓存', () async {
    // 先写临时文件再改名，为的就是这个：写一半被杀掉，留下的是完整的旧份。
    await cache.write('terms', {'v': 1});
    expect(dir.listSync().map((e) => e.path.split('/').last), ['terms.json']);
  });

  test('取回时间用的是 ISO 8601，换个版本读还是同一个时刻', () async {
    await cache.write('terms', const <String, Object?>{}, at: DateTime(2026, 9, 5, 1, 38));

    final envelope =
        jsonDecode(File('${dir.path}/terms.json').readAsStringSync()) as Map;

    expect(envelope['fetchedAt'], '2026-09-05T01:38:00.000');
  });

  test('同一个键并发写不会互相覆盖临时文件或留下残片', () async {
    await Future.wait([
      for (var i = 0; i < 16; i++) cache.write('terms', {'v': i}, at: DateTime(2026, 9, 5, 1, i)),
    ]);

    final read = await cache.read('terms');
    expect(read!.value, {'v': 15});
    expect(dir.listSync().map((e) => e.path.split('/').last), ['terms.json']);
  });
}
