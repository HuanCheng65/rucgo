import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/citations.dart';
import 'package:rucgo/agent/views.dart';

import 'fake_data.dart';

CourseItem _course(String name, int hour) => CourseItem(CourseEntry(
      name: name,
      location: '公教二 2203',
      from: DateTime(2026, 12, 1, hour),
      to: DateTime(2026, 12, 1, hour + 1, 35),
      tint: null,
    ));

BookedItem _booked() => BookedItem(SpaceBooking(
      slot: BookedSlot(place: '图书馆 · B305', date: DateTime(2026, 12, 1), from: const Duration(hours: 16), to: const Duration(hours: 18)),
      record: null,
      data: FakeData(),
    ));

List<Object> _shape(List<AnswerSegment> segments) => [
      for (final s in segments)
        switch (s) {
          TextSegment(:final text) => text,
          TagSegment(:final tag) => (tag.layout, tag.title, tag.refs.join(' ')),
          OpenSegment(:final tag) => ('open', tag.refs.join(' '), tag.to, tag.week),
        },
    ];

void main() {
  group('拆标签', () {
    test('一整行是标签才算；与 Markdown 文字按先后排开', () {
      const text = '明天有 **2 节课**：\n<timeline title="12月1日 周二" refs="c_1 c_2  bk_3"/>\n另外两件事：\n- 作业周三截止';
      expect(_shape(splitAnswer(text)), [
        '明天有 **2 节课**：',
        (ViewLayout.timeline, '12月1日 周二', 'c_1 c_2 bk_3'),
        '另外两件事：\n- 作业周三截止',
      ]);
    });

    test('不认得的标签整行丢掉；行中间的尖括号是普通文字', () {
      expect(_shape(splitAnswer('<chart refs="g_1"/>\n人数 <3 人也能约\n<list refs="sp_1"/>')), [
        '人数 <3 人也能约',
        (ViewLayout.list, null, 'sp_1'),
      ]);
    });

    test('流式：最后一行是半截标签时先不给，写完了才出来', () {
      expect(_shape(splitAnswer('约好了。\n<', streaming: true)), ['约好了。']);
      expect(_shape(splitAnswer('约好了。\n<grou', streaming: true)), ['约好了。']);
      expect(_shape(splitAnswer('约好了。\n<group refs="bk_1"', streaming: true)), ['约好了。']);
      expect(_shape(splitAnswer('约好了。\n<group refs="bk_1"/>', streaming: true)), [
        '约好了。',
        (ViewLayout.group, null, 'bk_1'),
      ]);
    });

    test('流式：认出不是标签就照文字放出来，不一直压着', () {
      expect(_shape(splitAnswer('人数\n<3 人', streaming: true)), ['人数\n<3 人']);
      expect(_shape(splitAnswer('看\n<b>粗</b>', streaming: true)), ['看\n<b>粗</b>']);
      // 一整行是一个认不出的标签：不露出来。
      expect(_shape(splitAnswer('看\n<b>', streaming: true)), ['看']);
      // 换了行还没合上：上一行是文字。
      expect(_shape(splitAnswer('<list refs="a\n后面', streaming: true)), ['<list refs="a\n后面']);
    });
  });

  group('排版', () {
    test('按编号引用：查不到的编号丢掉，一个都查不到的标签整个丢掉', () {
      final c1 = _course('高级计算机网络', 8);
      final items = {'c_1': c1};
      final layout = layoutAnswer(
        '明天：\n<timeline title="12月1日 周二" refs="c_1 c_9"/>\n<list refs="g_7"/>',
        lookup: (id) => items[id],
        own: items.values.toList(),
      );
      expect(layout.fallback, false);
      final part = layout.parts[1] as ComponentPart;
      expect(part.items, [c1]);
      expect(layout.parts, hasLength(2));
    });

    test('一个组件都没认出来：回退到原来的结果卡', () {
      final layout = layoutAnswer('<list refs="x_1"/>\n查到了。', lookup: (_) => null, own: const []);
      expect(layout.fallback, true);
      final none = layoutAnswer('查到了。', lookup: (_) => null, own: const []);
      expect(none.fallback, true);
    });

    test('带操作的数据没摆进组件就接在最后；摆进去了就不再接', () {
      final c1 = _course('高级计算机网络', 8);
      final booked = _booked();
      final items = <String, ViewItem>{'c_1': c1, 'bk_1': booked};
      final missed = layoutAnswer('<timeline refs="c_1"/>', lookup: (id) => items[id], own: items.values.toList());
      expect(missed.trailing, [booked]);
      final placed = layoutAnswer('<timeline refs="c_1 bk_1"/>', lookup: (id) => items[id], own: items.values.toList());
      expect(placed.trailing, isEmpty);
      // 不写组件时由结果卡兜底，不另接。
      expect(layoutAnswer('约好了。', lookup: (id) => items[id], own: items.values.toList()).fallback, true);
    });

    test('<open> 里的网页与通知不排成入口，列进来源；App 里的页照常是入口', () {
      final page = PageItem(CampusPage(url: Uri.parse('http://info.ruc.edu.cn/a.htm'), title: '张延松'));
      final items = <String, ViewItem>{'l_4': page};
      final layout = layoutAnswer('完整简介见原文。\n<open refs="l_4" to="card"/>', lookup: (id) => items[id], own: const []);
      expect(layout.sources, ['l_4']);
      final links = layout.parts.whereType<LinksPart>().single.links;
      expect(links, [isA<CardLink>()]);
      final only = layoutAnswer('见原文。\n<open refs="l_4"/>', lookup: (id) => items[id], own: const []);
      expect(only.parts.whereType<LinksPart>(), isEmpty);
      final citations = Citations.of('见原文。', (id) => items[id], also: only.sources);
      expect(citations.number('l_4'), 1);
    });

    test('同一条数据在两个标签里只出现一次', () {
      final c1 = _course('高级计算机网络', 8);
      final layout = layoutAnswer('<list refs="c_1"/>\n<group refs="c_1"/>', lookup: (id) => {'c_1': c1}[id], own: [c1]);
      expect(layout.parts.whereType<ComponentPart>(), hasLength(1));
    });

    test('同一编号：带操作的不被后来不带操作的盖掉（约下后又查了这一天）', () {
      final booked = _booked();
      const listed = ReservationItem(place: '图书馆 · B305', status: '已预约');
      expect(mergeItems({'bk_1': booked}, {'bk_1': listed})['bk_1'], booked);
      expect(mergeItems({'bk_1': listed}, {'bk_1': booked})['bk_1'], booked);
    });

    test('默认写法', () {
      expect(viewLine(ViewLayout.timeline, ['c_1', 'bk_2'], title: dayTitle(DateTime(2026, 12, 1))),
          '<timeline title="12月1日 周二" refs="c_1 bk_2"/>');
    });
  });

  group('过程行里去掉组件标签', () {
    test('写完的标签去掉，标点前不留空格；不是组件的尖括号不动', () {
      expect(hideComponentTags('So I need to hand it to the user via <open refs="sp_1"/>. And tell them'),
          'So I need to hand it to the user via. And tell them');
      expect(hideComponentTags('放上 <group title="今天" refs="c_1"/> 就行'), '放上 就行');
      expect(hideComponentTags('人数 < 5 人，且 a<b'), '人数 < 5 人，且 a<b');
    });

    test('流式输出中没写完的标签尾巴也去掉', () {
      expect(hideComponentTags('用 <open refs="sp_'), '用 ');
      expect(hideComponentTags('用 <ope'), '用 ');
    });
  });
}
