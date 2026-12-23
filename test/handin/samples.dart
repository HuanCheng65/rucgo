import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/mail/mail_account.dart';

const HandinMe zhang = (code: '2024200001', name: '张宇');

final paper = Handin(
  id: 'hd_1',
  title: '期末论文',
  course: const AgendaLink(to: 'course:传播学概论01', title: '传播学概论'),
  due: TodoDue.at(DateTime(2026, 12, 31, 22)),
  need: const HandinNeed(
    to: [MailPerson('homework@example.edu.cn')],
    slots: [HandinSlot(name: '论文', formats: ['PDF'], rename: '{班级}-{学号}-{姓名}-{题目}')],
    subject: '{班级}-{学号}-{姓名}-{题目}',
  ),
  origin: const TodoOrigin(
    kind: 'text',
    quote: '【传播学概论】期末论文请于 12月31日 22:00 前发到 homework@example.edu.cn，PDF 格式，邮件主题和文件名统一为「班级-学号-姓名-题目」。',
  ),
);

final ppt = Handin(
  id: 'hd_2',
  title: '小组汇报材料',
  course: const AgendaLink(to: 'course:社会调查方法01', title: '社会调查方法'),
  due: TodoDue.at(DateTime(2026, 12, 25, 18)),
  need: const HandinNeed(
    to: [MailPerson('zhao@example.edu.cn'), MailPerson('sun@example.edu.cn')],
    cc: [MailPerson('wang@example.edu.cn'), MailPerson('chen@example.edu.cn')],
    slots: [
      HandinSlot(name: 'PPT', formats: ['PPTX'], rename: '第{组号}组-{选题}'),
      HandinSlot(name: '讲稿', formats: ['DOCX', 'PDF'], rename: '第{组号}组-讲稿'),
    ],
    subject: '社会调查方法 第{组号}组 汇报材料',
    body: '赵老师、孙老师好：\n\n附件是第 {组号} 组的汇报 PPT 和讲稿，请查收。\n\n组员：{组员}',
  ),
  origin: const TodoOrigin(
    kind: 'text',
    quote: '各组组长注意，汇报 PPT 和讲稿周五下午六点前发给赵老师（zhao@example.edu.cn）和孙老师（sun@example.edu.cn），'
        '抄送本组同学。PPT 命名「第X组-选题」，讲稿命名「第X组-讲稿」，主题写清课程和组号，正文列出组员。',
  ),
);

final form = Handin(
  id: 'hd_3',
  title: '创新项目报名',
  due: TodoDue.day(DateTime(2026, 12, 28)),
  need: const HandinNeed(
    to: [MailPerson('project@example.edu.cn')],
    slots: [HandinSlot(name: '报名表', formats: ['DOCX', 'PDF']), HandinSlot(name: '成绩单')],
    asks: ['手机号'],
  ),
  origin: const TodoOrigin(
    kind: 'text',
    quote: '创新项目开始报名，请填写报名表，连同成绩单于 12月28日 前发送至 project@example.edu.cn，邮件中请留下联系电话。',
  ),
);
