/// 待处理：从新来的邮件里认出要用户去办的事，几封说的是同一件就合在一起。
///
/// 只负责问与记：认哪几种、怎么办由界面登记（`ui/mail/mail_task_kinds.dart`）。新邮件的内容会发给
/// 用户设置的模型，用户开启以后才做；每封只问一次，结果存在本机。
///
/// 几封放在一次请求里问，连同已经记下的事：说明只发一遍，重复的当场认出来。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/model_usage.dart';
import '../intake/intake.dart';
import '../intake/recognize.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mail_text.dart';
import 'assistant.dart' show assistantClockProvider;
import 'assistant_config.dart';
import 'mail.dart';
import 'mailbox.dart';
import 'portal.dart' show scheduleCoursesProvider;

/// 一封信里说到这件事的地方。
typedef MailMention = ({MailSummary mail, IntakeFound found});

/// 已经记在待办、日程或材料里的一件，给模型比对用。
class MailKnown {
  const MailKnown({required this.id, required this.found, this.handin = false});

  /// 它在待办、日程、材料里的编号。
  final String id;
  final IntakeFound found;

  /// 是要交的材料，编号记在 [MailTask.saved]。
  final bool handin;
}

/// 一件要办的事。几封信说的是同一件时，[mentions] 有几条。
@immutable
class MailTask {
  MailTask({
    required this.id,
    required this.number,
    this.base,
    required List<MailMention> mentions,
    this.done = false,
    this.added,
    this.saved,
    this.changed = false,
  }) : mentions = [...mentions]..sort((a, b) => a.mail.date.compareTo(b.mail.date));

  factory MailTask.fromJson(Map<String, dynamic> json) => MailTask(
        id: json['id'] as String,
        number: json['number'] as int,
        base: json['base'] == null ? null : _foundOf((json['base'] as Map).cast<String, dynamic>()),
        mentions: [
          for (final m in (json['mentions'] as List).cast<Map<dynamic, dynamic>>())
            (
              mail: MailSummary.fromJson((m['mail'] as Map).cast<String, dynamic>()),
              found: _foundOf(m.cast<String, dynamic>()),
            ),
        ],
        done: json['done'] as bool? ?? false,
        added: json['added'] as String?,
        saved: json['saved'] as String?,
        changed: json['changed'] as bool? ?? false,
      );

  static IntakeFound _foundOf(Map<String, dynamic> json) => IntakeFound(
        kind: json['kind'] as String,
        title: json['title'] as String,
        course: json['course'] as String?,
        quote: json['quote'] as String?,
        values: IntakeValues((json['values'] as Map).cast<String, Object?>()),
      );

  static Map<String, dynamic> _json(IntakeFound found) => {
        'kind': found.kind,
        'title': found.title,
        'course': ?found.course,
        'quote': ?found.quote,
        'values': found.values.json,
      };

  final String id;

  /// 问模型时用的编号，给了就不变：前面那段一样，服务商才认得缓存。
  final int number;

  /// 不是从信里认出来的那一份：信来之前用户已经记下了。
  final IntakeFound? base;

  /// 旧的在前。
  final List<MailMention> mentions;

  /// 办了，或用户移出了待处理。
  final bool done;

  /// 加进了待办或日程，这是它的编号。
  final String? added;

  /// 已经存成要交的材料，这是它的编号：再点还是那一份。
  final String? saved;

  /// 记下以后，后来的信改了时间或地点，用户还没有更新。
  final bool changed;

  /// 最新的一封。
  MailSummary get mail => mentions.last.mail;

  /// 说到它的几封，旧的在前。
  late final List<MailSummary> mails = [
    ...{for (final m in mentions) m.mail.key: m.mail}.values,
  ];

  /// 几封合起来是什么：名字按第一次说的，别的后面的盖过前面的。
  late final IntakeFound found = _merge([?base, for (final m in mentions) m.found]);

  static IntakeFound _merge(List<IntakeFound> all) => all.skip(1).fold(
        all.first,
        (a, b) => IntakeFound(
          kind: a.kind,
          title: a.title,
          course: a.course ?? b.course,
          quote: {?a.quote, ?b.quote}.isEmpty ? null : {?a.quote, ?b.quote}.join('\n'),
          values: IntakeValues(_over(a.values.json, b.values.json)),
        ),
      );

  static Map<String, Object?> _over(Map<String, Object?> old, Map<String, Object?> now) {
    final said = {
      for (final MapEntry(:key, :value) in now.entries)
        if (value != null && value != '' && !(value is List && value.isEmpty)) key: value,
    };
    // 什么都没改时，是非题答的「否」只是没提到。
    if (said.values.every((v) => v == false)) return old;
    return {...old, ...said};
  }

  /// 按信分成几件，第一件还是原来那件。
  List<MailTask> split() => [
        copyWith(mentions: [mentions.first], changed: false),
        for (var i = 1; i < mentions.length; i++)
          MailTask(id: '$id/$i', number: number, mentions: [
            (
              mail: mentions[i].mail,
              found: IntakeFound(
                kind: found.kind,
                title: mentions[i].found.title,
                course: found.course,
                quote: mentions[i].found.quote ?? found.quote,
                // 与前面一样的当时没有再写。
                values: _merge([?base, for (final m in mentions.take(i + 1)) m.found]).values,
              ),
            ),
          ]),
      ];

  MailTask copyWith({
    int? number,
    List<MailMention>? mentions,
    bool? done,
    String? Function()? added,
    String? saved,
    bool? changed,
  }) =>
      MailTask(
        id: id,
        number: number ?? this.number,
        base: base,
        mentions: mentions ?? this.mentions,
        done: done ?? this.done,
        added: added == null ? this.added : added(),
        saved: saved ?? this.saved,
        changed: changed ?? this.changed,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'number': number,
        if (base case final base?) 'base': _json(base),
        'mentions': [for (final m in mentions) {'mail': m.mail.toJson(), ..._json(m.found)}],
        if (done) 'done': true,
        'added': ?added,
        'saved': ?saved,
        if (changed) 'changed': true,
      };
}

/// 时间或地点不一样了。一处只说了哪天、一处还说了几点，同一天就不算改。
bool _moved(IntakeValues old, IntakeValues now) {
  for (final name in const ['due', 'start', 'end']) {
    final a = old.moment(name), b = now.moment(name);
    if (b == null || a == b) continue;
    if (a == null) return true;
    if (a.timed && b.timed) return true;
    if (a.at.year != b.at.year || a.at.month != b.at.month || a.at.day != b.at.day) return true;
  }
  return now.text('place') != null && old.text('place') != now.text('place');
}

@immutable
class MailTasks {
  const MailTasks({this.tasks = const [], this.seen = const {}, this.error, this.working = false});

  final List<MailTask> tasks;

  /// 问过的邮件与它的日期，太久的不再记。
  final Map<String, DateTime> seen;
  final Object? error;
  final bool working;

  MailTasks copyWith({List<MailTask>? tasks, Map<String, DateTime>? seen, Object? Function()? error, bool? working}) =>
      MailTasks(
        tasks: tasks ?? this.tasks,
        seen: seen ?? this.seen,
        error: error == null ? this.error : error(),
        working: working ?? this.working,
      );
}

final mailTasksProvider = AsyncNotifierProvider<MailTasksNotifier, MailTasks>(MailTasksNotifier.new, name: 'mailTasks');

class MailTasksNotifier extends AsyncNotifier<MailTasks> {
  /// 只看这几天来的，更早的多半已经过去了。
  static const days = 14;

  /// 一次最多看几封。
  static const batch = 20;

  /// 一次请求放几封、多少字。放得太多容易漏看、弄混。
  static const _together = 8;
  static const _togetherText = 12000;

  /// 拿来比对的，超过这么久没有再提起的不带。
  static const _remember = 30;
  static const _file = 'tasks';

  @override
  Future<MailTasks> build() async {
    ref.listen(mailAccountsProvider, (old, now) {
      final ids = {for (final a in now.value ?? const <MailAccount>[]) a.id};
      final value = state.value;
      if (value == null || value.tasks.every((t) => ids.contains(t.mail.account)) || now.value == null) return;
      unawaited(_set(value.copyWith(tasks: [for (final t in value.tasks) if (ids.contains(t.mail.account)) t])));
    });
    final json = await ref.watch(mailStoreProvider).read(_file);
    if (json is! Map) return const MailTasks();
    final seen = {
      for (final e in (json['seen'] as Map).entries) e.key as String: DateTime.fromMillisecondsSinceEpoch(e.value as int),
    };
    final tasks = <MailTask>[];
    for (final (i, t) in (json['tasks'] as List).cast<Map<dynamic, dynamic>>().indexed) {
      if (t['mentions'] != null) {
        tasks.add(MailTask.fromJson(t.cast<String, dynamic>()));
        continue;
      }
      // 以前一封一封认的，同一件事可能有几张：还没处理的重新认一遍。
      final mail = (t['mail'] as Map).cast<String, dynamic>();
      final key = MailSummary.fromJson(mail).key;
      if (t['done'] != true && t['saved'] == null && seen.remove(key) != null) continue;
      tasks.add(MailTask.fromJson({
        ...t.cast<String, dynamic>(),
        'number': i + 1,
        'mentions': [t],
      }));
    }
    return MailTasks(tasks: tasks, seen: seen);
  }

  Future<void> _set(MailTasks next) async {
    if (!ref.mounted) return;
    state = AsyncData(next);
    await ref.read(mailStoreProvider).write(_file, {
      'tasks': [for (final t in next.tasks) t.toJson()],
      'seen': {for (final e in next.seen.entries) e.key: e.value.millisecondsSinceEpoch},
    });
  }

  /// 看 [mails] 里没问过的。[kinds] 是认哪几种，[known] 交回用户已经记下的事。
  Future<void> scan(Iterable<MailSummary> mails, List<IntakeSpec> kinds, {Future<List<MailKnown>> Function()? known}) async {
    final prefs = ref.read(mailPrefsProvider);
    if (prefs.todo != true) return;
    final config = await ref.read(assistantConfigProvider.future);
    if (!config.llm.complete) return;
    await future;
    if (!ref.mounted || state.requireValue.working) return;
    final accounts = ref.read(mailAccountsProvider).value ?? const <MailAccount>[];
    final now = ref.read(assistantClockProvider)();
    final from = now.subtract(const Duration(days: days));
    final fresh = [
      for (final m in mails)
        if (!prefs.subscribed(m) &&
            m.date.isAfter(from) &&
            !state.requireValue.seen.containsKey(m.key) &&
            !accounts.any((a) => m.from.same(a.address)))
          m,
    ]..sort((a, b) => b.date.compareTo(a.date));
    if (fresh.isEmpty) return;
    state = AsyncData(state.requireValue.copyWith(working: true, error: () => null));
    Object? failed;
    try {
      final courses = await ref.read(scheduleCoursesProvider.future).then(
            (all) => {for (final c in all.values) c.course}.toList(),
            onError: (Object _) => const <String>[],
          );
      final model = ref.read(chatModelFactoryProvider)(config.llm.forUse(ModelUseKind.mail));
      // 旧的先问：后来的才认得出是在说前面那件。
      final queue = fresh.take(batch).toList().reversed.toList();
      final letters = <String, IntakeLetter>{};
      Future<void> read(Iterable<MailSummary> some) async {
        for (final mail in some) {
          try {
            letters[mail.key] = await _letter(mail);
          } on Object catch (error) {
            // 没读到的不记，下次再问。
            failed = error;
          }
          if (!ref.mounted) return;
        }
      }

      await Future.wait([
        for (var i = 0; i < 3; i++) read([for (final (n, m) in queue.indexed) if (n % 3 == i) m]),
      ]);
      final groups = [
        for (final group in _grouped([for (final m in queue) if (letters[m.key] case final l?) (mail: m, letter: l)])) group,
      ];
      while (groups.isNotEmpty && ref.mounted) {
        final group = groups.removeAt(0);
        final mine = [...await known?.call() ?? const <MailKnown>[]];
        if (!ref.mounted) return;
        final value = state.requireValue;
        // 已经在待处理里的不再说一遍。
        final here = {for (final t in value.tasks) ...[?t.added, ?t.saved]};
        mine.removeWhere((k) => here.contains(k.id));
        final List<LetterFound> found;
        try {
          found = await recognizeLetters(
            model,
            kinds: kinds,
            letters: [for (final g in group) g.letter],
            known: [
              for (final t in value.tasks)
                if (_recalled(t, now)) (id: 'm${t.number}', line: _line(t.found, t.mail.from.label)),
              for (final k in mine) (id: k.id, line: _line(k.found, null)),
            ],
            courses: courses,
            cancelled: Completer<void>().future,
          );
        } on UnreadableReply {
          if (group.length == 1) rethrow;
          // 一次放得多，回复写坏了：分开再问。
          groups.insertAll(0, [for (final g in group) [g]]);
          continue;
        }
        if (!ref.mounted) return;
        await _take([for (final g in group) g.mail], found, mine, from);
      }
    } on Object catch (error) {
      // 没问成的不记，下次再问。
      failed = error;
    }
    if (ref.mounted) state = AsyncData(state.requireValue.copyWith(working: false, error: () => failed));
  }

  Future<IntakeLetter> _letter(MailSummary mail) async {
    final message = await ref.read(mailDeskProvider).own(mail.account, (a, client) => client.read(a, mail));
    // 引用的那封就在邮箱里，它自己会被看到，不必再看一遍。
    final here = {
      for (final box in ref.read(mailboxProvider).boxes.values)
        for (final m in box.mails)
          if (m.account == mail.account) ?m.messageId,
    };
    return (
      date: mail.date,
      from: '${mail.from}',
      subject: mail.subject,
      text: mail.references.any(here.contains) ? splitQuoted(message.text).text : message.text,
    );
  }

  static List<List<({MailSummary mail, IntakeLetter letter})>> _grouped(List<({MailSummary mail, IntakeLetter letter})> all) {
    final out = <List<({MailSummary mail, IntakeLetter letter})>>[];
    var length = 0;
    for (final one in all) {
      if (out.isEmpty || out.last.length == _together || length + one.letter.text.length > _togetherText) {
        out.add([]);
        length = 0;
      }
      out.last.add(one);
      length += one.letter.text.length;
    }
    return out;
  }

  static bool _recalled(MailTask task, DateTime now) =>
      task.mail.date.isAfter(now.subtract(const Duration(days: _remember))) ||
      [for (final name in const ['due', 'start']) ?task.found.values.moment(name)].any((m) => m.at.isAfter(now));

  /// 给模型比对的一行。
  static String _line(IntakeFound f, String? from) => [
        f.kind,
        f.title,
        if (f.values.text('due') case final due?) '截止 $due',
        if (f.values.text('start') case final start?) '$start 开始',
        ?f.values.text('place'),
        ?f.course,
        if (from != null) '来自 $from',
        if (f.quote case final quote?) '原文：${quote.length > 120 ? '${quote.substring(0, 120)}…' : quote}',
      ].join('｜');

  /// 记下从 [mails] 里认出来的。
  Future<void> _take(List<MailSummary> mails, List<LetterFound> all, List<MailKnown> known, DateTime from) async {
    final value = state.requireValue;
    final tasks = [...value.tasks];
    var number = tasks.fold(0, (n, t) => t.number > n ? t.number : n);
    final numbered = {for (final t in tasks) 'm${t.number}': t.id};
    // 这次认出的各项归到了哪一件。
    final placed = <String, String>{};
    for (final (i, f) in all.indexed) {
      final mention = (mail: mails[f.letter], found: f.found);
      final id = '${mention.mail.key}#$i';
      final target = placed[f.same] ?? numbered[f.same];
      final at = target == null ? -1 : tasks.indexWhere((t) => t.id == target);
      if (at >= 0) {
        final old = tasks[at];
        final next = old.copyWith(mentions: [...old.mentions, mention]);
        tasks[at] = next.copyWith(
          changed: old.changed || (old.added ?? old.saved) != null && _moved(old.found.values, next.found.values),
        );
      } else if (known.where((k) => k.id == f.same).firstOrNull case final k?) {
        final next = MailTask(
          id: id,
          number: ++number,
          base: k.found,
          mentions: [mention],
          done: !k.handin,
          added: k.handin ? null : k.id,
          saved: k.handin ? k.id : null,
        );
        tasks.add(next.copyWith(changed: _moved(k.found.values, next.found.values)));
        numbered[k.id] = id;
      } else {
        tasks.add(MailTask(id: id, number: ++number, mentions: [mention]));
      }
      if (f.id.isNotEmpty) placed[f.id] = at >= 0 ? tasks[at].id : id;
    }
    await _set(value.copyWith(
      tasks: tasks,
      seen: {
        for (final e in value.seen.entries)
          if (e.value.isAfter(from)) e.key: e.value,
        for (final m in mails) m.key: m.date,
      },
    ));
  }

  /// 合错了：按信分开。
  Future<void> split(String id) async {
    final value = await future;
    var number = value.tasks.fold(0, (n, t) => t.number > n ? t.number : n);
    await _set(value.copyWith(tasks: [
      for (final t in value.tasks)
        if (t.id != id)
          t
        else
          for (final (i, one) in t.split().indexed) i == 0 ? one : one.copyWith(number: ++number),
    ]));
  }

  Future<void> change(String id, MailTask Function(MailTask task) edit) async {
    final value = await future;
    await _set(value.copyWith(tasks: [for (final t in value.tasks) t.id == id ? edit(t) : t]));
  }

  /// 关掉时，认出来的一并删掉。
  Future<void> forget() async {
    await future;
    await _set(const MailTasks());
  }
}
