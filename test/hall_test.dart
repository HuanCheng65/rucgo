import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/hall/guide.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

/// 2026-11-28 从已登录的网上办事大厅抓的响应，人名、学号、实例编号、房间已换成
/// 合成值；目录只留了八项，覆盖每一种打开方式。
Map<String, dynamic> _data(String name) => reserveObject(
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync()));

List<Map<String, dynamic>> _rows(String name, String key) =>
    (_data(name)[key] as List).cast<Map<String, dynamic>>();

void main() {
  group('事项目录', () {
    final matters = [for (final row in _rows('hall_apps', 'list')) HallMatter.fromJson(row)];
    T byId<T extends HallMatter>(int id) => matters.whereType<T>().firstWhere((m) => m.id == id);

    test('三种事项各归各类', () {
      expect(matters.whereType<HallFormMatter>().map((m) => m.name),
          containsAll(['在学证明', '学生教学活动请假', '电子签章验伪']));
      expect(matters.whereType<HallLinkMatter>().map((m) => m.name),
          containsAll(['学生离校服务平台', '出国（境）业务办理']));
      expect(byId<HallReserveMatter>(3).name, '中关村校区学生社区成长空间预约');
    });

    test('外链先取手机端地址，三个都空的没有地址', () {
      expect(byId<HallLinkMatter>(555).url, Uri.parse('https://xueshenglixiao.ruc.edu.cn/h5/student'));
      expect(byId<HallLinkMatter>(629).url,
          Uri.parse('https://service.ruc.edu.cn/v2/reserve/special_info?id=6'));
      expect(byId<HallLinkMatter>(653).url, isNull);
      expect(byId<HallLinkMatter>(555).campusOnly, isFalse);
      final weiRenDa = HallMatter.fromJson({..._rows('hall_apps', 'list').firstWhere((r) => r['id'] == 555),
        'url_mobile': 'https://v.ruc.edu.cn/servcenter/front/form/draw/1'}) as HallLinkMatter;
      expect(weiRenDa.campusOnly, isTrue);
    });

    test('图标的相对路径拼到图床上，不是办事大厅自己的域名', () {
      for (final m in matters) {
        if (m.logo case final Uri logo) expect(logo.host, 'imgservice.ruc.edu.cn', reason: m.name);
      }
      expect(matters.where((m) => m.logo != null), isNotEmpty);
    });

    test('指向本站专题与预约大厅的链接认得出来，其余的不认', () {
      expect(byId<HallLinkMatter>(629).topicId, 6);
      expect(byId<HallLinkMatter>(629).reserveHallId, isNull);
      expect(byId<HallLinkMatter>(660).reserveHallId, 3);
      expect(byId<HallLinkMatter>(660).topicId, isNull);
      expect(byId<HallLinkMatter>(555).topicId, isNull);
      expect(byId<HallLinkMatter>(555).reserveHallId, isNull);
      expect(byId<HallReserveMatter>(3).listed, isFalse);
    });

    test('专题：多组时 groups 是对象，逐组取出；关联事项与链接分开', () {
      final topic = HallTopic.fromJson(_data('hall_topic'));
      expect(topic.name, '证明类业务办理');
      expect(topic.description, isEmpty);
      expect([for (final g in topic.groups) g.name], ['毕业生证明类业务办理', '学生证明类业务办理']);
      final first = topic.groups[1].items.first as HallTopicMatter;
      expect((first.name, first.ref), ('在读证明', (reserve: false, id: 377)));
      final link = HallTopicItem.fromJson({'name': ' 外链 ', 'type': 2, 'url': 'https://example.edu.cn/a'});
      expect(link, isA<HallTopicLink>().having((l) => l.url.host, 'host', 'example.edu.cn'));
      expect(() => HallTopicItem.fromJson({'name': '坏链接', 'type': 2, 'url': ''}), throwsFormatException);
    });

    test('表单事项带指南，主管部门按分号拆开', () {
      final leave = byId<HallFormMatter>(545);
      expect(leave.guide, isNotEmpty);
      expect(leave.departments, ['本科生院', '研究生院']);
      expect(leave.entry, Uri.parse('https://service.ruc.edu.cn/v2/matter/m_start?id=545'));
    });

    test('认不出的 type 直接报错', () {
      final row = Map<String, dynamic>.of(_rows('hall_apps', 'list').first)
        ..remove('source_type')
        ..['type'] = 9;
      expect(() => HallMatter.fromJson(row), throwsFormatException);
    });
  });

  group('我的申请', () {
    final apps = [for (final row in _rows('hall_inst_list', 'list')) HallApplication.fromJson(row)];

    test('本站流程：名字、状态文字、节点、时间', () {
      final first = apps.first;
      expect(first.thirdParty, isFalse);
      expect(first.name, '“一站式”学生社区空间预约申请表-大型研讨室（中关村校区）（审批制）');
      expect(first.statusText, '已完成');
      expect(first.ongoing, isFalse);
      expect(first.node, '审批人');
      expect(first.created, DateTime(2026, 11, 11, 17, 49, 1));
      expect(first.finished, DateTime(2026, 11, 11, 18, 20, 32));
      expect(first.viewPage.queryParameters['inst_id'], '90000001');
    });

    test('第三方事项：名字取 thirdparty_name，查看页用它自己的', () {
      final third = apps[1];
      expect(third.thirdParty, isTrue);
      expect(third.name, '新生入学登记表-某学院-某某');
      expect(third.node, isNull);
      expect(third.viewPage.host, 'service.ruc.edu.cn');
      expect(third.viewPage.path, '/newservice/fe/taskCenter/matterApproval');
    });

    test('进行中是 0 与 7；状态或节点变了，指纹跟着变', () {
      final row = Map<String, dynamic>.of(_rows('hall_inst_list', 'list').first);
      final before = HallApplication.fromJson({...row, 'status': 0, 'finished': ''});
      expect(before.ongoing, isTrue);
      expect(before.finished, isNull);
      expect(HallApplication.fromJson({...row, 'status': 7}).ongoing, isTrue);
      final after = HallApplication.fromJson({...row, 'status': 0, 'task_node_name': '复核'});
      expect(after.watchKey, before.watchKey);
      expect(after.watchContent, isNot(before.watchContent));
    });
  });

  test('处理记录：提交、审批、完成三步，系统步骤没有经办人', () {
    final log = [for (final row in _rows('hall_log', 'lists')) HallLogEntry.fromJson(row)];
    expect(log.map((e) => (e.node, e.action)), [
      ('发起者', '提交'),
      ('审批', '同意'),
      ('已完成', '已完成'),
    ]);
    expect(log[1].person, '审批老师');
    expect(log[1].comment, isNull);
    expect(log.last.person, isNull);
  });

  group('通知消息', () {
    final messages = [for (final row in _rows('hall_messages', 'data')) HallMessage.fromJson(row)];

    test('类型名、正文、未读，手机端地址优先', () {
      expect(messages, hasLength(6));
      expect(messages.every((m) => !m.read), isTrue);
      expect(messages[2].kind, '申请');
      expect(messages[2].link, Uri.parse('https://service.ruc.edu.cn/api/s/xxxxx'));
      expect(messages[0].link?.path, '/newservice/fe/site/matterEvaluation');
    });

    test('与申请有关的带实例标识，评价邀请没有', () {
      expect(messages[2].instId, 90000001);
      expect(messages[0].instId, isNull);
    });

    test('id 为 0 的消息拒收：拿它标已读会清空全部未读', () {
      final row = {..._rows('hall_messages', 'data').first, 'id': 0};
      expect(() => HallMessage.fromJson(row), throwsFormatException);
    });
  });

  group('办事指南', () {
    final base = Uri.parse('https://service.ruc.edu.cn/');

    test('样式丢掉，段落、加粗、链接、图片留下；顶缩进的空格去掉', () {
      final blocks = parseGuide(
        '<p><span style="font-family: 仿宋">&nbsp; &nbsp;</span><span>请使用<strong>谷歌浏览器</strong>申请。</span></p>'
        '<p>&nbsp;</p>'
        '<p>咨询：<a href="https://example.edu.cn/q">问答</a><br/>电话 6251</p>'
        '<p><img src="/image/1/a.png"/></p>',
        base: base,
      );
      expect(blocks, hasLength(3));
      final first = blocks[0] as GuideParagraph;
      expect(first.text, '请使用谷歌浏览器申请。');
      expect(first.runs.where((r) => r.bold).single.text, '谷歌浏览器');
      final second = blocks[1] as GuideParagraph;
      expect(second.text, '咨询：问答\n电话 6251');
      expect(second.runs.firstWhere((r) => r.text == '问答').link, Uri.parse('https://example.edu.cn/q'));
      expect((blocks[2] as GuideImage).url, Uri.parse('https://service.ruc.edu.cn/image/1/a.png'));
    });

    test('认不出的标签报错，不当成文字吞掉', () {
      expect(() => parseGuide('<table><tr><td>材料</td></tr></table>', base: base), throwsFormatException);
    });

    test('目录里各事项的指南都解析得了', () {
      for (final row in _rows('hall_apps', 'list')) {
        parseGuide(HallMatter.fromJson(row).guide, base: base);
      }
    });
  });
}
