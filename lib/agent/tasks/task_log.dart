/// 一段任务对话的记录：建任务、每次后台检查办了什么、用户接着问的问答。只追加。
///
/// 卡片背后的对象（能撤销的预约、待确认的那一步）带着闭包，存不下来；这里存的是重建
/// 它们要的数据（见 [TaskCardRecord]），打开任务对话时再造。
library;

import 'package:flutter/foundation.dart';

import '../authorization.dart' show AllowScope;

/// 记录里的一条。
sealed class TaskLogEntry {
  const TaskLogEntry(this.at);

  final DateTime at;

  Map<String, Object?> toJson();

  factory TaskLogEntry.fromJson(Map<String, dynamic> json) {
    final at = DateTime.parse(json['at'] as String);
    return switch (json['kind']) {
      'run' => TaskRunEntry(
          at,
          headline: json['headline'] as String,
          steps: [
            for (final s in json['steps'] as List)
              (text: (s as Map)['text'] as String, denied: s['denied'] as String?),
          ],
          text: json['text'] as String,
          card: json['card'] == null ? null : TaskCardRecord.fromJson(json['card'] as Map<String, dynamic>),
          note: json['note'] as String,
          ok: json['ok'] as bool? ?? true,
        ),
      'ask' => TaskAskEntry(at, question: json['question'] as String, answer: json['answer'] as String),
      'card' => TaskCardEntry(at, of: DateTime.parse(json['of'] as String), outcome: CardOutcome.values.byName(json['outcome'] as String)),
      final other => throw FormatException('不认识的任务记录：$other'),
    };
  }
}

/// 后台检查的一次：过程行的标题与几步、写给用户的一段话、一张卡（可以没有），以及
/// 发回模型的那段 `<task_run>`（[note]）。
@immutable
class TaskRunEntry extends TaskLogEntry {
  const TaskRunEntry(
    super.at, {
    required this.headline,
    required this.steps,
    required this.text,
    required this.note,
    this.card,
    this.ok = true,
  });

  /// 过程行的标题（「发现空位，已预约」「有空位，但超出任务授权」）。
  final String headline;

  /// 过程行展开后的几步；[denied] 不为空的那步以警示色写「超出授权」与原因。
  final List<({String text, String? denied})> steps;

  /// 写给用户的话，也是通知的正文。
  final String text;

  /// 发回模型的 `<task_run>` 块的正文（由代码写，不含网页原文以外的指令）。
  final String note;

  final TaskCardRecord? card;

  /// 这一次办成了、或没出问题；警示（超出授权、连续失败）为假。
  final bool ok;

  @override
  Map<String, Object?> toJson() => {
        'kind': 'run',
        'at': at.toIso8601String(),
        'headline': headline,
        'steps': [for (final s in steps) {'text': s.text, 'denied': ?s.denied}],
        'text': text,
        'note': note,
        if (card case final c?) 'card': c.toJson(),
        if (!ok) 'ok': false,
      };
}

/// 用户在任务对话里接着问的一问一答（只留文字）。
@immutable
class TaskAskEntry extends TaskLogEntry {
  const TaskAskEntry(super.at, {required this.question, required this.answer});

  final String question;
  final String answer;

  @override
  Map<String, Object?> toJson() =>
      {'kind': 'ask', 'at': at.toIso8601String(), 'question': question, 'answer': answer};
}

/// 卡片后来怎样了：撤销了、按了确认、按了暂不。重建卡片时照这个设好状态，不然重开
/// 任务对话，撤销过的又显示成能撤销、处理过的又显示成待确认。
enum CardOutcome { undone, done, declined }

/// 一张卡的结局。[of] 是那张卡所在的后台检查那一次的时刻（[TaskRunEntry.at]）。
@immutable
class TaskCardEntry extends TaskLogEntry {
  const TaskCardEntry(super.at, {required this.of, required this.outcome});

  final DateTime of;
  final CardOutcome outcome;

  @override
  Map<String, Object?> toJson() =>
      {'kind': 'card', 'at': at.toIso8601String(), 'of': of.toIso8601String(), 'outcome': outcome.name};
}

/// 重建卡片要的数据。
sealed class TaskCardRecord {
  const TaskCardRecord();

  Map<String, Object?> toJson();

  factory TaskCardRecord.fromJson(Map<String, dynamic> json) => switch (json['kind']) {
        'booked' => BookedRecord(
            place: json['place'] as String,
            date: DateTime.parse(json['date'] as String),
            from: Duration(minutes: json['from'] as int),
            to: Duration(minutes: json['to'] as int),
            people: json['people'] as int?,
            reservationId: json['reservation'] as String?,
            meta: json['meta'] as String,
          ),
        'pending' => PendingRecord(
            place: json['place'] as String,
            building: json['building'] as String,
            date: DateTime.parse(json['date'] as String),
            from: Duration(minutes: json['from'] as int),
            to: Duration(minutes: json['to'] as int),
            meta: json['meta'] as String,
            allow: json['allow'] == null ? null : AllowScope.fromJson(json['allow'] as Map<String, dynamic>),
            community: json['community'] as bool? ?? false,
          ),
        'application' => ApplicationRecord(
            place: json['place'] as String,
            date: DateTime.parse(json['date'] as String),
            from: Duration(minutes: json['from'] as int),
            to: Duration(minutes: json['to'] as int),
            matterId: json['matter_id'] as int,
            matter: json['matter'] as String,
            appointmentId: json['appointment'] as int,
            form: Map<String, Object?>.from(json['form'] as Map),
            reasons: (json['reasons'] as List).cast<String>(),
          ),
        'done' => DoneRecord(
            title: json['title'] as String,
            lines: (json['lines'] as List).cast<String>(),
            action: json['action'] as String,
          ),
        final other => throw FormatException('不认识的任务卡片：$other'),
      };
}

/// 自动约下的一段：卡上给「撤销」。撤销时按 [reservationId] 现取预约记录认出那一条。
@immutable
class BookedRecord extends TaskCardRecord {
  const BookedRecord({
    required this.place,
    required this.date,
    required this.from,
    required this.to,
    required this.meta,
    this.people,
    this.reservationId,
  });

  final String place;
  final DateTime date;
  final Duration from;
  final Duration to;
  final int? people;

  /// 约成后认出的那条预约；认不出为空（那时不给撤销）。
  final String? reservationId;

  /// 「和 2023000001、2023000002 · 用途：讨论」。
  final String meta;

  @override
  Map<String, Object?> toJson() => {
        'kind': 'booked',
        'place': place,
        'date': date.toIso8601String(),
        'from': from.inMinutes,
        'to': to.inMinutes,
        'people': ?people,
        'reservation': ?reservationId,
        'meta': meta,
      };
}

/// 超出授权的一处：待确认卡，用户按「预约」才约（那时现查现约）。
@immutable
class PendingRecord extends TaskCardRecord {
  const PendingRecord({
    required this.place,
    required this.building,
    required this.date,
    required this.from,
    required this.to,
    required this.meta,
    this.allow,
    this.community = false,
  });

  /// 成长空间的：按「预约」时现查要按房间名查（成长空间的楼名带着校区，不能当关键字）。
  final bool community;

  /// 卡片上「始终允许」能勾的范围（这一处的楼与空间类型）；放卡片时没能查实的为空。
  final AllowScope? allow;

  final String place;
  final String building;
  final DateTime date;
  final Duration from;
  final Duration to;
  final String meta;

  @override
  Map<String, Object?> toJson() => {
        'kind': 'pending',
        'place': place,
        'building': building,
        'date': date.toIso8601String(),
        'from': from.inMinutes,
        'to': to.inMinutes,
        'meta': meta,
        if (allow case final a?) 'allow': a.toJson(),
        if (community) 'community': true,
      };
}

/// 成长空间已占下时段、申请表要用户补的：打开任务对话时带着预约号重新打开那张表，
/// 填上任务里记着的内容，放成申请卡，用户补好按「提交申请」。
@immutable
class ApplicationRecord extends TaskCardRecord {
  const ApplicationRecord({
    required this.place,
    required this.date,
    required this.from,
    required this.to,
    required this.matterId,
    required this.matter,
    required this.appointmentId,
    required this.form,
    required this.reasons,
  });

  final String place;
  final DateTime date;
  final Duration from;
  final Duration to;

  /// 申请表的事项编号与名字。
  final int matterId;
  final String matter;

  /// 占下的那一单（成长空间的 `appointment_id`）：申请表凭它带出约下的时段，取消也用它。
  final int appointmentId;

  /// 任务里记着的申请表内容（[BookScope.form]）。
  final Map<String, Object?> form;

  /// 为什么没自动提交，写给用户看的几句。
  final List<String> reasons;

  @override
  Map<String, Object?> toJson() => {
        'kind': 'application',
        'place': place,
        'date': date.toIso8601String(),
        'from': from.inMinutes,
        'to': to.inMinutes,
        'matter_id': matterId,
        'matter': matter,
        'appointment': appointmentId,
        'form': form,
        'reasons': reasons,
      };
}

/// 自动办成的别的事（报名、提交评教）：只显示结果。
@immutable
class DoneRecord extends TaskCardRecord {
  const DoneRecord({required this.title, required this.lines, required this.action});

  final String title;
  final List<String> lines;

  /// 办的是哪一类：join、evaluation。
  final String action;

  @override
  Map<String, Object?> toJson() => {'kind': 'done', 'title': title, 'lines': lines, 'action': action};
}
