// 巡检资讯订阅的官网来源：按目录把每个栏目的第一页取一遍，看还读不读得出。
//
// 学院官网改版不会通知谁，读不出时用户那边看到的是「某某栏目加载失败」。隔一段
// 时间跑一次，或者往目录里加了学院之后跑一次：
//
//     dart run tool/news_check.dart
//
// 读不出的栏目会列出原因；有一个读不出，退出码就不是 0。
import 'dart:convert';
import 'dart:io';

import 'package:rucgo/systems/news/news.dart';
import 'package:rucgo/systems/news/site_catalog.dart';
import 'package:rucgo/systems/news/site_list.dart';

Future<void> main() async {
  final catalog = SiteCatalog.fromJson(
      jsonDecode(File('assets/news/sites.json').readAsStringSync()) as Map<String, dynamic>);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  var failed = 0;

  for (final channel in catalog.channels) {
    final label = '${channel.unitName} · ${channel.name}（${channel.id}）';
    try {
      final (body, landed) = await _get(client, channel.first);
      final page = parseSiteList(body, channel, page: 1, pageUrl: landed);
      final newest = page.items.map((i) => i.date).reduce((a, b) => a.isAfter(b) ? a : b);
      stdout.writeln('好   $label：${page.items.length} 条，最新 ${_day(newest)}'
          '${page.hasMore ? '' : '，只有一页'}');
    } on NewsFormatError catch (e) {
      failed++;
      stdout.writeln('坏   $label：${e.message}');
    } on Object catch (e) {
      failed++;
      stdout.writeln('不通 $label：$e');
    }
  }
  client.close();
  stdout.writeln('\n共 ${catalog.channels.length} 个栏目，$failed 个有问题');
  exitCode = failed == 0 ? 0 : 1;
}

/// 取一页，跟随跳转，返回正文与最终地址（相对链接要按它解析）。
Future<(String, Uri)> _get(HttpClient client, Uri url) async {
  final request = await client.getUrl(url);
  final response = await request.close();
  if (response.statusCode != 200) {
    await response.drain<void>();
    throw HttpException('HTTP ${response.statusCode}', uri: url);
  }
  final landed = response.redirects.isEmpty ? url : response.redirects.last.location;
  return (await response.transform(utf8.decoder).join(), url.resolveUri(landed));
}

String _day(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
