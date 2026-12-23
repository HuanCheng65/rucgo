/// 待处理：从新来的邮件里认出要用户去办的事。
///
/// 只负责问与记：认哪几种、怎么办由界面登记（`ui/mail/mail_task_kinds.dart`）。新邮件的内容会发给
/// 用户设置的模型，用户开启以后才做；每封只问一次，结果存在本机。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/model_usage.dart';
import '../intake/intake.dart';
import '../intake/recognize.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import 'assistant.dart' show assistantClockProvider;
import 'assistant_config.dart';
import 'mail.dart';
import 'mailbox.dart';
import 'portal.dart' show scheduleCoursesProvider;

/// 一件要办的事。
@immutable
class MailTask {
  const MailTask({required this.id, required this.mail, required this.found, this.done = false, this.saved});

  factory MailTask.fromJson(Map<String, dynamic> json) => MailTask(
        id: json['id'] as String,
        mail: MailSummary.fromJson((json['mail'] as Map).cast<String, dynamic>()),
        found: IntakeFound(
          kind: json['kind'] as String,
          title: json['title'] as String,
          course: json['course'] as String?,
          quote: json['quote'] as String?,
          values: IntakeValues((json['values'] as Map).cast<String, Object?>()),
        ),
        done: json['done'] as bool? ?? false,
        saved: json['saved'] as String?,
      );

  final String id;
  final MailSummary mail;
  final IntakeFound found;

  /// 办了，或用户说不再显示。
  final bool done;

  /// 已经存成要交的材料，这是它的编号：再点还是那一份。
  final String? saved;

  MailTask copyWith({bool? done, String? saved}) =>
      MailTask(id: id, mail: mail, found: found, done: done ?? this.done, saved: saved ?? this.saved);

  Map<String, dynamic> toJson() => {
        'id': id,
        'mail': mail.toJson(),
        'kind': found.kind,
        'title': found.title,
        'course': ?found.course,
        'quote': ?found.quote,
        'values': found.values.json,
        if (done) 'done': true,
        'saved': ?saved,
      };
}

@immutable
class MailTasks {
  const MailTasks({this.tasks = const [], this.seen = const {}, this.error, this.working = false});

  final List<MailTask> tasks;

  /// 问过的邮件与它的日期，太久的不再记。
  final Map<String, DateTime> seen;
  final Object? error;
  final bool working;

  List<MailTask> of(MailSummary mail) => [for (final t in tasks) if (t.mail.key == mail.key) t];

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

  /// 一次最多问几封。
  static const batch = 20;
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
    return MailTasks(
      tasks: [for (final t in json['tasks'] as List) MailTask.fromJson((t as Map).cast<String, dynamic>())],
      seen: {
        for (final e in (json['seen'] as Map).entries) e.key as String: DateTime.fromMillisecondsSinceEpoch(e.value as int),
      },
    );
  }

  Future<void> _set(MailTasks next) async {
    if (!ref.mounted) return;
    state = AsyncData(next);
    await ref.read(mailStoreProvider).write(_file, {
      'tasks': [for (final t in next.tasks) t.toJson()],
      'seen': {for (final e in next.seen.entries) e.key: e.value.millisecondsSinceEpoch},
    });
  }

  /// 看 [mails] 里没问过的。[kinds] 是认哪几种。
  Future<void> scan(Iterable<MailSummary> mails, List<IntakeSpec> kinds) async {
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
    final courses = await ref.read(scheduleCoursesProvider.future).then(
          (all) => {for (final c in all.values) c.course}.toList(),
          onError: (Object _) => const <String>[],
        );
    final model = ref.read(chatModelFactoryProvider)(config.llm.forUse(ModelUseKind.mail));
    final queue = fresh.take(batch).toList();
    Object? failed;
    Future<void> worker() async {
      while (queue.isNotEmpty && failed == null && ref.mounted) {
        final mail = queue.removeAt(0);
        try {
          final message = await ref.read(mailDeskProvider).own(mail.account, (a, client) => client.read(a, mail));
          final found = await recognize(
            model,
            kinds: kinds,
            text: '发件人：${mail.from}\n主题：${mail.subject}\n\n${message.text}',
            courses: courses,
            // 信里的「明天」从来信那天算起。
            now: mail.date,
            cancelled: Completer<void>().future,
          );
          if (!ref.mounted) return;
          final value = state.requireValue;
          await _set(value.copyWith(
            tasks: [
              ...value.tasks,
              for (final (i, f) in found.indexed) MailTask(id: '${mail.key}#$i', mail: mail, found: f),
            ],
            seen: {
              for (final e in value.seen.entries)
                if (e.value.isAfter(from)) e.key: e.value,
              mail.key: mail.date,
            },
          ));
        } on Object catch (error) {
          // 没问成的不记，下次再问。
          failed = error;
        }
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    if (ref.mounted) state = AsyncData(state.requireValue.copyWith(working: false, error: () => failed));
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
