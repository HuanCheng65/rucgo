import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/notice.dart';

/// 真实响应，2026-09-01 从浏览器里的门户抓下来的。
///
/// 用真样本而不是手写的假样本：这套接口的字段是厂商定的，手写样本只能证明代码
/// 与我对它的想象一致。
Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

void main() {
  group('列表', () {
    test('按真实响应解析', () {
      final page = parseNotices(_fixture('notices'));

      expect(page.items, hasLength(6));
      expect(page.total, greaterThan(6), reason: '总条数用于翻页，必须是全量而非本页');

      final first = page.items.first;
      expect(first.id, 143756);
      expect(first.title, '关于2026-2027学年学生缴纳学（宿）费的通知');
      expect(first.org, '财务处');
      expect(first.publishedAt, DateTime(2026, 8, 10, 18, 7, 49));
      expect(first.pinned, isTrue);
      expect(first.read, isFalse);
      expect(first.external, isNull, reason: 'url 为空表示正文在门户自己这里');
    });

    test('标题的前导空格被去掉', () {
      // 实测「 审计处关于……」带一个前导空格，直接显示会让列表左边缘参差不齐。
      expect(parseNotices(_fixture('notices')).items[1].title, startsWith('审计处'));
    });

    test('缺少 _p 参数时的空结果必须报错，不能当成没有通知', () {
      // 这是服务端在请求少了 `_p` 时的真实回复：HTTP 200，看上去毫无问题。
      // 放行它，界面上就是「暂时没有通知」，而真正的原因是请求写错了。
      final silentEmpty =
          jsonDecode('{"errorMsg":"","result":null,"resultCode":1}')
              as Map<String, dynamic>;
      expect(() => parseNotices(silentEmpty), throwsFormatException);
    });

    test('resultCode 正常但 data 不是数组时报错', () {
      final broken = jsonDecode(
              '{"errorMsg":"","result":{"data":{},"total":0},"resultCode":0}')
          as Map<String, dynamic>;
      expect(() => parseNotices(broken), throwsFormatException);
    });

    test('缺少 total 时报错：没有它就无法判断还有没有下一页', () {
      final broken =
          jsonDecode('{"errorMsg":"","result":{"data":[]},"resultCode":0}')
              as Map<String, dynamic>;
      expect(() => parseNotices(broken), throwsFormatException);
    });
  });

  group('详情', () {
    test('按真实响应解析', () {
      final detail = parseNoticeDetail(_fixture('notice_detail'));

      expect(detail.id, 142600);
      expect(detail.title, '中国人民大学关于2026年下半年放假安排的通知');
      expect(detail.org, '党政办公室');
      expect(detail.publishedAt, DateTime(2026, 5, 26, 9, 6, 8));
      expect(detail.categories, ['公告']);
      expect(detail.visitCount, greaterThan(0));
      expect(detail.contentHtml, contains('<p'));
    });

    test('标记已读用的是 articleId，不是详情地址里的 siteArticleId', () {
      // 取错的话 POST 会打在别的文章上，而且不会报错——只是这条永远不变成已读。
      final detail = parseNoticeDetail(_fixture('notice_detail'));
      expect(detail.articleId, isNot(detail.id));
      expect(detail.articleId, 71300);
    });

    test('附件用 visitUrl 而不是 url，并补成绝对地址', () {
      final files = parseNoticeDetail(_fixture('notice_detail')).attachments;

      expect(files, hasLength(4));
      expect(files.first.name, '附件1：2026年暑假值班表.docx');
      expect(files.first.extension, '.docx');
      expect(files.first.url.host, 'my.ruc.edu.cn');
      expect(files.first.url.path, '/mnews/_wp3services/downLoadResource',
          reason: 'visitUrl 是带签名的下载入口，url 只是文件在服务器上的路径');
      expect(files.first.url.queryParameters['sign'], isNotEmpty);
    });

    test('正文带着写死的字体与照页宽算的缩进，都要在显示时压过去', () {
      // 这两条断言是给渲染那一侧立的据：样式表里的 `font-family: inherit`
      // 与那段收拾缩进的脚本都不是多余的。哪天样本里不再有它们，这条会失败，
      // 提醒去核对而不是默默放着。
      final html = parseNoticeDetail(_fixture('notice_detail')).contentHtml;
      expect(html, contains('font-family'));
      expect(html, contains('text-indent: 205.45pt'));
    });

    test('详情的 result.data 不是对象时报错', () {
      final broken =
          jsonDecode('{"errorMsg":"","result":{"data":[]},"resultCode":0}')
              as Map<String, dynamic>;
      expect(() => parseNoticeDetail(broken), throwsFormatException);
    });
  });

  group('筛选', () {
    test('分类与部门清单来自同一个 baseinfo 接口', () {
      final filters = parseNoticeFilters(_fixture('notice_baseinfo'));

      expect(filters.categories.map((c) => c.name),
          ['公告', '学术', '交流', '文体', '任免']);
      expect(filters.categories.first.id, 11);
      expect(filters.orgs, hasLength(146));
      expect(filters.orgs.first.name, '党政办公室');
      expect(filters.orgs.first.id, 89, reason: '部门用 orgId，不是 orgCode');
    });

    test('三个参数名是实测出来的，空条件一律不发', () {
      const category = NoticeCategory(id: 12, name: '学术');
      const org = NoticeOrg(id: 89, name: '党政办公室');

      expect(const NoticeQuery().params, isEmpty);
      expect(const NoticeQuery().isEmpty, isTrue);

      final full = const NoticeQuery()
          .withCategory(category)
          .withOrg(org)
          .withKeyword('放假');
      expect(full.params,
          {'categoryIds': '12', 'createOrgId': '89', 'keyword': '放假'});

      // 逐项清除时其余条件必须留着。
      expect(full.withCategory(null).params,
          {'createOrgId': '89', 'keyword': '放假'});
      expect(full.withOrg(null).params,
          {'categoryIds': '12', 'keyword': '放假'});
      expect(full.withKeyword('').params,
          {'categoryIds': '12', 'createOrgId': '89'});
    });
  });

  test('响应体不是 JSON 对象时报错', () {
    // 会话失效而请求被重定向到登录页时，拿回来的是 HTML。
    expect(() => asJsonObject('<html>...</html>'), throwsFormatException);
    expect(() => asJsonObject(42), throwsFormatException);
  });
}
