import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/handin/handin_book.dart';
import 'package:rucgo/mail/mail_account.dart';

import 'samples.dart';

void main() {
  group('照要求拟文件名与邮件', () {
    test('填好班级学号姓名，扩展名照原来的', () {
      final d = HandinDraft(
        paper.copyWith(
          fill: const HandinFill(
            values: {'班级': '1班', '题目': '短视频/社区认同'},
            files: {0: HandinFile(path: '/a', name: '论文终稿3.PDF', size: 1)},
          ),
        ),
        me: zhang,
      );
      expect(d.blanks, ['班级', '题目'], reason: '学号姓名不用问');
      expect(d.files.single.name, '1班-2024200001-张宇-短视频-社区认同.pdf');
      expect(d.subject, '1班-2024200001-张宇-短视频/社区认同');
      expect(d.complete, isTrue);
      expect(d.formatsOk, isTrue);
    });

    test('没填的写它的名字，算在还差的里', () {
      final d = HandinDraft(paper, me: zhang);
      expect(d.subject, '班级-2024200001-张宇-题目');
      expect(d.missingValues, ['班级', '题目']);
      expect(d.missingFiles.single.name, '论文');
      expect(d.complete, isFalse);
    });

    test('取不到身份时学号姓名由用户填', () {
      expect(HandinDraft(paper, me: null).blanks, ['班级', '学号', '姓名', '题目']);
    });

    test('原文没说主题正文时拟一份，要写明的信息排在正文里', () {
      final d = HandinDraft(form.copyWith(fill: const HandinFill(values: {'手机号': '13800000000'})), me: zhang);
      expect(d.blanks, ['手机号']);
      expect(d.subject, '创新项目报名 张宇');
      expect(d.body, '老师好：\n\n创新项目报名的材料见附件，请查收。\n\n手机号：13800000000\n\n张宇');
      final p = HandinDraft(paper, me: zhang);
      expect(p.body, '老师好：\n\n附件是我的《传播学概论》期末论文，请查收。\n\n张宇');
    });

    test('自己改过主题正文的，里面的空不再算差的', () {
      final d = HandinDraft(form.copyWith(fill: const HandinFill(body: '见附件')), me: zhang);
      expect(d.missingValues, isEmpty);
      expect(d.body, '见附件');
    });

    test('自己改过的文件名照用，格式按原文件算', () {
      final d = HandinDraft(
        paper.copyWith(
          fill: const HandinFill(files: {0: HandinFile(path: '/a', name: 'a.docx', size: 1, rename: '我的.docx')}),
        ),
        me: zhang,
      );
      expect(d.files.single.name, '我的.docx');
      expect(d.formatsOk, isFalse);
    });
  });

  test('班级各处记得，组号只在同一门课里记得，题目不记', () {
    const old = AgendaLink(to: 'course:传播学概论01', title: '传播学概论');
    const filled = Handin(
      id: 'hd_9',
      title: '汇报',
      course: old,
      need: HandinNeed(),
      fill: HandinFill(values: {'班级': '1班', '组号': '3', '题目': '旧题'}),
    );
    expect(rememberedFor(paper, [paper, filled]), {'班级': '1班', '组号': '3'});
    expect(rememberedFor(form, [filled]), {'班级': '1班'});
  });

  test('存成 JSON 再读回来一样', () {
    final full = ppt.copyWith(
      fill: const HandinFill(
        values: {'组号': '3'},
        files: {1: HandinFile(path: '/b', name: '讲稿.docx', size: 2, rename: 'x.docx')},
        extra: [HandinFile(path: '/c', name: 'c.zip', size: 3)],
        cc: [],
        subject: '主题',
        account: 'ruc',
      ),
      records: [
        HandinRecord(
          at: DateTime(2026, 12, 22, 13, 42),
          account: 'ruc',
          to: const [MailPerson('zhao@example.edu.cn')],
          subject: '主题',
          files: const [(name: 'a.pptx', size: 5)],
        ),
      ],
    );
    final book = const HandinBook().add((_) => paper).put(full).put(form);
    final json = jsonEncode(encodeHandins(book));
    final back = decodeHandins(jsonDecode(json));
    expect(jsonEncode(encodeHandins(back)), json);
    final h = back.handins[full.id]!;
    expect(h.fill.cc, isEmpty, reason: '清空过抄送，不能又照要求加回来');
    expect(h.fill.to, isNull);
    expect(h.need.slots.first.formats, ['PPTX']);
    expect(h.due!.at, ppt.due!.at);
    expect(h.records.single.files.single.name, 'a.pptx');
    expect(back.nextId, 2);
    expect(() => decodeHandins({'v': 9}), throwsFormatException);
  });

  test('地址不完整读不出，多个地址各种分隔都认', () {
    expect(parseMailPeople('a@b.cn\nc@d.cn，a@b.cn', const []), const [MailPerson('a@b.cn'), MailPerson('c@d.cn')]);
    expect(parseMailPeople('a@b', const []), isNull);
  });
}
