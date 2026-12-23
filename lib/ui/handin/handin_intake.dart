/// 要交的材料怎么从原文里认出来，见 `ui/intake/intake_kind.dart`。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../design/sheet.dart';
import '../../handin/handin.dart';
import '../../intake/intake.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../reminders/reminder_plan.dart';
import '../../state/handin.dart';
import '../agenda/agenda_format.dart';
import '../agenda/intake_kinds.dart' show DueOption, dueFields, dueOnCourse, readDue;
import '../intake/intake_kind.dart';

class HandinIntake extends IntakeKind {
  const HandinIntake();

  @override
  IntakeSpec get spec => const IntakeSpec(
        id: 'handin',
        describe: '要把文件交上去的事，如作业、论文、汇报材料、报名表：发到邮箱的，或没说交到哪里的。'
            '在网站、课程平台、问卷里提交的，交纸质的，不用交文件的，都不算，归 todo。',
        fields: [
          ...dueFields,
          IntakeField('to', '发到哪些邮箱，对象数组 [{"address":"","name":""}]。地址照抄，name 是原文对那个人的称呼，没有写 null。'),
          IntakeField('cc', '要求抄送的，写法同 to。'),
          IntakeField(
            'files',
            '要交的每个文件，对象数组 [{"name":"论文","formats":["PDF"],"rename":"{班级}-{学号}-{姓名}-{题目}"}]。'
                'name 两三个字说是什么；formats 是要求的扩展名，大写，Word 写 DOCX 和 DOC，PPT 写 PPTX 和 PPT，没要求写空数组；'
                'rename 是要求的文件名，不带扩展名，每人不同的部分写成花括号里的名目，其余照抄，没要求写 null。',
          ),
          IntakeField(
            'subject',
            '要求的邮件主题，写法同 rename，没要求写 null。同一样东西在 rename、subject、body 里用同一个名目，学号、姓名就写 {学号}、{姓名}。',
          ),
          IntakeField('body', '原文对邮件正文有要求（如列出组员）时，写一份符合要求的正文，写法同 rename，换行用 \\n；没要求写 null。'),
          IntakeField('info', '原文要求在邮件里留下的信息的名目，如 ["手机号"]，已经写进 body 的不用写。'),
        ],
      );

  @override
  String label(L10n l10n) => l10n.handinKind;

  @override
  ReminderTarget get view => const OpenTodos();

  @override
  IntakeDraft read(IntakeItem item, IntakeValues values, IntakeContext context) => _HandinDraft(
        due: readDue(values, item.course, context),
        need: readNeed(values, quote: item.quote),
      );
}

/// 把模型给的字段读成要求。
///
/// 地址不完整、原文 [quote] 里找不到的都不要，由用户在提交页填：模型可能编出一个地址，发错人
/// 收不回来。
@visibleForTesting
HandinNeed readNeed(IntakeValues values, {required String? quote}) {
  final said = (quote ?? '').toLowerCase();
  List<MailPerson> people(String name) {
    final all = <MailPerson>[];
    for (final p in values.items(name)) {
      for (final a in parseMailPeople(p.text('address') ?? '', const []) ?? const <MailPerson>[]) {
        if (said.contains(a.address.toLowerCase()) && !all.any((x) => x.same(a.address))) all.add(MailPerson(a.address, p.text('name') ?? ''));
      }
    }
    return all;
  }

  final slots = [
    for (final f in values.items('files'))
      if (f.text('name') case final name?)
        () {
          final formats = {for (final x in f.texts('formats')) ..._formats(x)}.toList();
          return HandinSlot(name: name, formats: formats, rename: _bare(f.text('rename'), formats));
        }(),
  ];
  return HandinNeed(
    to: people('to'),
    cc: people('cc'),
    // 归到这一种就一定有文件要交，没认出是什么也留一个位置。
    slots: slots.isEmpty ? const [HandinSlot(name: '文件')] : slots,
    subject: values.text('subject'),
    body: values.text('body'),
    asks: values.texts('info'),
  );
}

Iterable<String> _formats(String text) => switch (text.replaceAll('.', '').trim().toUpperCase()) {
      'WORD' => const ['DOCX', 'DOC'],
      'PPT' || 'POWERPOINT' => const ['PPTX', 'PPT'],
      'EXCEL' => const ['XLSX', 'XLS'],
      final x when RegExp(r'^[A-Z0-9]{1,5}$').hasMatch(x) => [x],
      _ => const [],
    };

/// 扩展名由选的文件决定，要求里写了的去掉。
String? _bare(String? rename, List<String> formats) {
  if (rename == null) return null;
  final ext = extensionOf(rename);
  return ext.isNotEmpty && (formats.contains(ext.toUpperCase()) || _known.contains(ext))
      ? rename.substring(0, rename.length - ext.length - 1)
      : rename;
}

const _known = {'pdf', 'doc', 'docx', 'ppt', 'pptx', 'xls', 'xlsx', 'zip', 'rar'};

class _HandinDraft extends IntakeDraft {
  const _HandinDraft({required this.due, required this.need});

  final TodoDue? due;
  final HandinNeed need;

  @override
  String? summary(L10n l10n, DateTime now) => dueText(l10n, due, now);

  @override
  List<Widget> rows(BuildContext context, IntakeItem item, ValueChanged<IntakeDraft> onChanged) {
    final l10n = L10n.of(context);
    String people(List<MailPerson> all) => all.map((p) => p.address).join('\n');
    final names = {for (final s in need.slots) ?s.rename};
    return [
      DueOption(due: due, course: item.course, onChanged: (due) => onChanged(_HandinDraft(due: due, need: need))),
      // 收件人与文件在提交页都能改，这里只供核对。
      RucSheetFact(
        label: l10n.handinFiles,
        value: [
          for (final s in need.slots)
            s.formats.isEmpty ? s.name : l10n.handinSlotFormats(s.name, s.formats.join(l10n.handinOr)),
        ].join('\n'),
      ),
      if (names.isNotEmpty)
        RucSheetFact(label: l10n.handinNaming, value: names.map((n) => n.replaceAll(RegExp('[{}]'), '')).join('\n')),
      RucSheetFact(label: l10n.mailTo, value: need.to.isEmpty ? l10n.handinNotSaid : people(need.to)),
      if (need.cc.isNotEmpty) RucSheetFact(label: l10n.mailCc, value: people(need.cc)),
    ];
  }

  @override
  IntakeDraft onCourse(IntakeItem item, IntakeContext context) =>
      _HandinDraft(due: dueOnCourse(due, item.course, context), need: need);

  @override
  Future<IntakeUndo> save(ProviderContainer container, IntakeItem item, IntakeOrigin origin) async {
    final book = container.read(handinBookProvider.notifier);
    final id = await book.add((id) => Handin(
          id: id,
          title: item.title,
          course: item.course,
          due: due,
          need: need,
          origin: TodoOrigin(kind: origin.kind, id: origin.id, from: origin.from, quote: item.quote),
        ));
    return () => book.remove(id);
  }
}
