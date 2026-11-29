import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/news/feed.dart';
import 'package:rucgo/systems/news/news.dart';
import 'package:rucgo/systems/news/portal_feeds.dart';
import 'package:rucgo/systems/news/site_catalog.dart';
import 'package:rucgo/systems/news/site_list.dart';

/// 列表页样本是 2026-11-29 从各学院官网原样存下来的。用真页面而不是手写的
/// 片段：模板是各学院自己的，手写只能证明代码与我对它的想象一致。
String _page(String name) => File('test/fixtures/news/$name.html').readAsStringSync();

Map<String, dynamic> _json(String name) =>
    asJsonObject(File('test/fixtures/news/$name.json').readAsStringSync());

final _catalog = SiteCatalog.fromJson(
    jsonDecode(File('assets/news/sites.json').readAsStringSync()) as Map<String, dynamic>);

NewsPage _parse(String id) {
  final channel = _catalog.channel(id)!;
  return parseSiteList(_page(id), channel, page: 1, pageUrl: channel.first);
}

void main() {
  group('来源目录', () {
    test('随应用打包的目录能读，每个栏目都有样本', () {
      final ids = _catalog.channels.map((c) => c.id).toSet();
      final fixtures = Directory('test/fixtures/news')
          .listSync()
          .map((f) => f.uri.pathSegments.last)
          .where((n) => n.endsWith('.html'))
          .map((n) => n.substring(0, n.length - '.html'.length))
          .toSet();
      expect(ids, fixtures, reason: '目录里每加一个栏目，都要存一份它的列表页做样本');
    });

    test('Gpowersoft 的下一页是同目录的 index1.htm', () {
      expect('${_parse('info.xygg').next}', 'https://info.ruc.edu.cn/xwgg/xygg/index1.htm');
    });

    test('博达的页号倒着编，照「下页」链接走', () {
      expect('${_parse('xsc.tzgg').next}', 'http://xsc.ruc.edu.cn/index/tzgg/111.htm');
    });

    test('写错系统名直接报错', () {
      expect(
        () => SiteCatalog.fromJson({
          'version': 1,
          'units': [
            {
              'id': 'x',
              'name': 'X',
              'system': 'wordpress',
              'base': 'https://x.ruc.edu.cn/',
              'template': {'item': 'li', 'title': 'a', 'date': ['span']},
              'channels': <Object>[],
            }
          ],
        }),
        throwsFormatException,
      );
    });
  });

  group('官网列表', () {
    test('每个栏目的样本都能读出带日期的条目', () {
      for (final channel in _catalog.channels) {
        final page = _parse(channel.id);
        expect(page.items, isNotEmpty, reason: channel.id);
        for (final item in page.items) {
          expect(item.title, isNotEmpty, reason: channel.id);
          expect(item.date.year, inInclusiveRange(2010, 2026), reason: '${channel.id} ${item.title}');
          expect(item.url.hasScheme, isTrue, reason: '${channel.id} 的链接要解析成绝对地址');
        }
      }
    });

    test('信息学院学院公告：标题、日期、转引别的栏目的链接', () {
      final page = _parse('info.xygg');
      final first = page.items.first;
      expect(first.title, '中国人民大学信息学院2027年电子信息博士专业学位研究生招生简章');
      expect(first.date, DateTime(2026, 11, 17));
      expect('${first.url}', 'https://info.ruc.edu.cn/xwgg/xygg/ebf1afff44084ee4850894f8260e0798.htm');
      expect('${page.items[2].url}',
          'https://info.ruc.edu.cn/rcpy/gcss/zsxx2/0dcea509372746efa0508153bc5ffb1a.htm');
      expect(page.hasMore, isTrue);
    });

    test('公管学院把日与年月分开放，拼起来认', () {
      final first = _parse('spap.xwgg').items.first;
      expect(first.date.year, 2026);
      expect(first.date.month, 8);
      expect(first.date.day, 14);
    });

    test('文学院把日期括在标题末尾：认出日期，标题里去掉', () {
      final first = _parse('wenxueyuan.gg').items[1];
      expect(first.title, '2026-2027学年第一学期文学院博士生答辩公示（二）');
      expect(first.date, DateTime(2026, 11, 18));
    });

    test('信息资源管理学院的日期用点分隔', () {
      expect(_parse('irm.tzgg').items.first.date, DateTime(2026, 11, 20));
    });

    test('经济学院转引研招网的整串地址', () {
      final urls = _parse('econ.tzgg').items.map((i) => '${i.url}');
      expect(urls, contains('https://pgs.ruc.edu.cn/info/1062/3639.htm'));
    });

    test('模板对不上时报错，不当成没有通知', () {
      final channel = _catalog.channel('info.xygg')!;
      expect(
        () => parseSiteList('<html><body>环境异常</body></html>', channel,
            page: 1, pageUrl: channel.first),
        throwsA(isA<NewsFormatError>()),
      );
    });

    test('认不出的日期报错', () {
      expect(parseLooseDate('2026-02-30'), isNull);
      expect(parseLooseDate('发布于 2026年7月20日'), DateTime(2026, 7, 20));
      expect(parseLooseDate('7月20日'), isNull);
    });
  });

  group('门户', () {
    test('公众号列表', () {
      final accounts = parseWechatAccounts(_json('wechat_accounts'));
      expect(accounts, hasLength(3));
      expect(accounts.first.key, 'wechat:36');
      expect(accounts.first.label, '中国人民大学', reason: '单位与栏目同名时只写一次');
      expect(accounts.first.avatar?.scheme, 'http');
    });

    test('推文：按账号名对回来源，占位封面当作没有', () {
      final page = parseWechatArticles(_json('wechat_articles'),
          sourceByName: {'温馨人大': 'wechat:40'}, page: 1);
      expect(page.items, hasLength(3));
      expect(page.items.first.source, 'wechat:40');
      expect(page.items.first.date, DateTime(2026, 11, 28));
      // 样本里第二条的封面换成了门户前端认作「没有封面」的占位，其余是原样。
      expect(page.items[1].cover, isNull);
      expect(page.hasMore, isTrue);
    });

    test('推文来自没问的账号时报错', () {
      expect(
        () => parseWechatArticles(_json('wechat_articles'),
            sourceByName: {'人大数智': 'wechat:3'}, page: 1),
        throwsFormatException,
      );
    });

    test('新闻栏目清单与一页文章', () {
      final columns = parsePortalColumns(_json('portal_columns'));
      expect(columns.map((c) => c.key), contains('column:18-91'));
      final page = parsePortalColumnArticles(_json('portal_column_articles'),
          source: 'column:18-91', offset: 0);
      expect(page.items, hasLength(2));
      expect(page.hasMore, isTrue, reason: '栏目共 179 条');
      // 地址里多出来的斜杠不影响去重。
      expect(page.items.first.key,
          'jiaowu.ruc.edu.cn/gnsz/sylb/tzggconfig/62214866754c4f5b8d0aa34aa48a63d5.htm');
    });
  });

  group('合并信息流', () {
    NewsItem item(String source, String path, int day) => NewsItem(
          source: source,
          title: path,
          url: Uri.parse('https://x.ruc.edu.cn/$path.htm'),
          date: DateTime(2026, 11, day),
        );

    test('只显示每一路都取全了的日子', () {
      final view = mergeFeed({
        'a': FeedLane(items: [item('a', 'a1', 28), item('a', 'a2', 20)], pages: 1, hasMore: true),
        'b': FeedLane(items: [item('b', 'b1', 27), item('b', 'b2', 25)], pages: 1, hasMore: true),
      });
      // 水位线是 b 取到的最早一天（25 日）：比它新的才显示，a2（20 日）先不出。
      expect(view.items.map((i) => i.title), ['a1', 'b1']);
      expect(view.next, ['b']);
      expect(view.complete, isFalse);
    });

    test('取完的路不压水位线，都取完就全部显示', () {
      final view = mergeFeed({
        'a': FeedLane(items: [item('a', 'a1', 28), item('a', 'a2', 20)], pages: 2, hasMore: false),
        'b': FeedLane(items: [item('b', 'b1', 27)], pages: 1, hasMore: false),
      });
      expect(view.items.map((i) => i.title), ['a1', 'b1', 'a2']);
      expect(view.complete, isTrue);
    });

    test('还没取过的路要先等它的第一页', () {
      final view = mergeFeed({
        'a': FeedLane(items: [item('a', 'a1', 28)], pages: 1, hasMore: true),
        'b': const FeedLane.empty(),
      });
      expect(view.items, isEmpty);
      expect(view.next, containsAll(['b']));
    });

    test('失败的路不卡住别的路', () {
      final view = mergeFeed({
        'a': FeedLane(items: [item('a', 'a1', 28)], pages: 1, hasMore: false),
        'b': const FeedLane.empty(),
      }, failed: {'b'});
      expect(view.items.map((i) => i.title), ['a1']);
    });

    test('同一篇在两路里只出现一次', () {
      final view = mergeFeed({
        'a': FeedLane(items: [item('a', 'same', 28)], pages: 1, hasMore: false),
        'b': FeedLane(items: [item('b', 'same', 28)], pages: 1, hasMore: false),
      });
      expect(view.items, hasLength(1));
    });
  });
}
