/// 工具除了发回模型的 JSON，还交给界面的东西：过程行上的摘要、结果卡、入口。
///
/// 这里只放数据与标识，不放文字：界面上的话一律由界面层按 l10n 拼出来。
library;

import 'cards.dart';
import 'opening.dart';
import 'dart:typed_data';

import '../systems/booking/booking.dart';
import 'actions.dart';
import 'places/amap_route.dart' show TravelMode;
import 'views.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/notice.dart';

export 'cards.dart';

/// 工具取的一类数据。过程行上的计数与「缺了哪一类」都用它说。
enum DataKind {
  courses,
  calendar,
  events,
  exams,
  reservations,
  communityReservations,
  grades,
  notices,

  /// 学校各网站上的网页（全站搜索的结果）。
  pages,
  balance,
  trades,
  power,
  spaces,
  communitySpaces,
  classrooms,
  matters,
  applications,
  messages,

  /// 学分进度里的课程类别。
  creditRows,

  /// 课程的作业。
  homework,

  /// 全校课程查询查到的开课（教学班）。
  offerings,
  fees,
  payouts,

  /// 食堂或体育场地，人流用。
  crowdPlaces,

  /// 学务中心的活动与积分记录。
  activities,

  /// 访客预约。
  visitorBookings,

  /// 评教的课程。
  evaluationCourses,

  /// 找到的地点。
  places,

  /// 邮箱里的邮件。
  mails,

  /// 待办。
  todos,
}

/// 一步在查什么，界面据此写「正在……」与完成后的那句话。
sealed class StepTopic {
  const StepTopic();

  /// 记进对话记录的写法（见 `state/reply_archive.dart`），[StepTopic.fromJson] 读回。
  Map<String, Object?> toJson();

  /// 读回 [toJson] 写的。认不出的当作 [UnknownTopic]。
  factory StepTopic.fromJson(Map<String, dynamic> j) {
    String? s(String key) => j[key] as String?;
    bool b(String key) => j[key] as bool? ?? false;
    DateTime? d(String key) => switch (j[key]) {
          final String v => DateTime.parse(v),
          _ => null,
        };
    return switch (j['k']) {
      'day' => DayTopic(d('from')!, d('to')!),
      'exams' => ExamsTopic(d('from'), d('to')),
      'todos' => const TodosTopic(),
      'agendaChange' => AgendaChangeTopic(ActionKind.values.byName(s('kind')!), s('title')),
      'grades' => const GradesTopic(),
      'campusSearch' => CampusSearchTopic(s('query'), site: s('site')),
      'campusRead' => CampusReadTopic(s('title'), download: b('download')),
      'webSearch' => WebSearchTopic(s('query'), papers: b('papers')),
      'campusImage' => CampusImageTopic(s('title')),
      'card' => CardTopic(month: d('month')),
      'credit' => const CreditProgressTopic(),
      'courseWork' => CourseWorkTopic(s('course')),
      'courseSearch' => CourseSearchTopic(s('query')),
      'finance' => const FinanceTopic(),
      'crowd' => const CrowdTopic(),
      'code' => CodeTopic(s('title')),
      'findTools' => FindToolsTopic(s('query')),
      'external' => ExternalTopic(s('service')!, s('tool')!),
      'app' => AppTopic(s('app')!, s('what')!, action: b('action')),
      'place' => PlaceSearchTopic(s('query')),
      'route' => RouteTopic(s('to'), TravelMode.values.byName(s('mode')!)),
      'weather' => WeatherTopic(s('where')),
      'placeSave' => PlaceSaveTopic(s('label')),
      'spawn' => SpawnTopic(s('what')!),
      'passOn' => const PassOnTopic(),
      'stopAgent' => const StopTopic(),
      'tellMain' => const TellMainTopic(),
      'steps' => const StepsTopic(),
      'speech' => const SpeechTopic(),
      'buildApp' => BuildAppTopic(s('name'), edit: b('edit')),
      'file' => FileTopic(FileAction.values.byName(s('action')!), s('what')),
      'spaces' => SpacesTopic(d('date')),
      'classrooms' => ClassroomsTopic(d('date'), building: s('building'), period: j['period'] as int?),
      'hallSearch' => HallSearchTopic(s('query')!),
      'hallStatus' => const HallStatusTopic(),
      'spaceBook' => SpaceBookTopic(s('place')),
      'bookingCancel' => BookingCancelTopic(listing: b('listing')),
      'hallFill' => HallFillTopic(s('matter')),
      'hallSubmit' => HallSubmitTopic(s('matter')),
      'memorySave' => MemorySaveTopic(s('text')),
      'memorySearch' => MemorySearchTopic(s('query')),
      'memoryDelete' => const MemoryDeleteTopic(),
      'conversationSearch' => ConversationSearchTopic(s('query')),
      'ask' => const AskTopic(),
      'activitySearch' => ActivitySearchTopic(scope: s('scope')!, query: s('query')),
      'activityDetail' => ActivityDetailTopic(s('name')),
      'activityJoin' => ActivityJoinTopic(s('name')),
      'visitorBook' => VisitorBookTopic(listing: b('listing')),
      'cardLoss' => CardLossTopic(unloss: b('unloss')),
      'evaluationFill' => EvaluationFillTopic(listing: b('listing')),
      'evaluationSubmit' => const EvaluationSubmitTopic(),
      'taskCreate' => TaskCreateTopic(s('name')),
      'taskNote' => const TaskNoteTopic(),
      'taskUpdate' => const TaskUpdateTopic(),
      'taskNext' => const TaskNextTopic(),
      'taskDone' => const TaskDoneTopic(),
      'taskCancel' => TaskCancelTopic(listing: b('listing')),
      'mailSearch' => MailSearchTopic(s('query')),
      'mailRead' => MailReadTopic((j['subjects'] as List).cast<String>()),
      'mailDraft' => MailDraftTopic(reply: b('reply'), revise: b('revise')),
      'archived' => ArchivedTopic(s('text')),
      _ => const UnknownTopic(),
    };
  }
}

class DayTopic extends StepTopic {
  const DayTopic(this.from, this.to);

  final DateTime from;
  final DateTime to;

  @override
  Map<String, Object?> toJson() => {'k': 'day', 'from': from.toIso8601String(), 'to': to.toIso8601String()};
}

/// 只查考试。[from]、[to] 都为空是全部考试。
class ExamsTopic extends StepTopic {
  const ExamsTopic(this.from, this.to);

  final DateTime? from;
  final DateTime? to;

  @override
  Map<String, Object?> toJson() => {'k': 'exams', 'from': ?from?.toIso8601String(), 'to': ?to?.toIso8601String()};
}

/// 查全部待办。
class TodosTopic extends StepTopic {
  const TodosTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'todos'};
}

/// 改待办与日程。[title] 是只改一条时它的标题，几条一起改时为空。
class AgendaChangeTopic extends StepTopic {
  const AgendaChangeTopic(this.kind, this.title);

  final ActionKind kind;
  final String? title;

  @override
  Map<String, Object?> toJson() => {'k': 'agendaChange', 'kind': kind.name, 'title': ?title};
}

class GradesTopic extends StepTopic {
  const GradesTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'grades'};
}

/// 搜学校各网站与门户通知。[site] 是只搜某个单位时它的名称。
class CampusSearchTopic extends StepTopic {
  const CampusSearchTopic(this.query, {this.site});

  final String? query;
  final String? site;

  @override
  Map<String, Object?> toJson() => {'k': 'campusSearch', 'query': ?query, 'site': ?site};
}

/// 搜索互联网。[papers] 是搜学术论文。
class WebSearchTopic extends StepTopic {
  const WebSearchTopic(this.query, {this.papers = false});

  final String? query;
  final bool papers;

  @override
  Map<String, Object?> toJson() => {'k': 'webSearch', 'query': ?query, if (papers) 'papers': true};
}

/// 读一个网页或目录里的一个单位，[download] 时是下载一个附件。[title] 取不到（编号不对）时为空。
class CampusReadTopic extends StepTopic {
  const CampusReadTopic(this.title, {this.download = false});

  final String? title;
  final bool download;

  @override
  Map<String, Object?> toJson() => {'k': 'campusRead', 'title': ?title, if (download) 'download': true};
}

/// 下载网页里的一张图。[title] 是图的说明或所在页面的标题，取不到（编号不对）时为空。
class CampusImageTopic extends StepTopic {
  const CampusImageTopic(this.title);

  final String? title;

  @override
  Map<String, Object?> toJson() => {'k': 'campusImage', 'title': ?title};
}

/// 查校园卡。[month] 是查某个月的流水时那个月的头一天，查本月为空。
class CardTopic extends StepTopic {
  const CardTopic({this.month});

  final DateTime? month;

  @override
  Map<String, Object?> toJson() => {'k': 'card', 'month': ?month?.toIso8601String()};
}

/// 作业与课件。没写 [course] 是各门课的。
class CourseWorkTopic extends StepTopic {
  const CourseWorkTopic([this.course]);

  final String? course;

  @override
  Map<String, Object?> toJson() => {'k': 'courseWork', 'course': ?course};
}

class CreditProgressTopic extends StepTopic {
  const CreditProgressTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'credit'};
}

/// 查全校开课，[query] 是关键字。
class CourseSearchTopic extends StepTopic {
  const CourseSearchTopic(this.query);

  final String? query;

  @override
  Map<String, Object?> toJson() => {'k': 'courseSearch', 'query': ?query};
}

class FinanceTopic extends StepTopic {
  const FinanceTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'finance'};
}

class CrowdTopic extends StepTopic {
  const CrowdTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'crowd'};
}

/// run_code：模型写的一段代码，[title] 是它自己写的一句「在做什么」。
class CodeTopic extends StepTopic {
  const CodeTopic(this.title);

  final String? title;

  @override
  Map<String, Object?> toJson() => {'k': 'code', 'title': ?title};
}

/// find_tools：查不在列表里的工具。
class FindToolsTopic extends StepTopic {
  const FindToolsTopic(this.query);

  final String? query;

  @override
  Map<String, Object?> toJson() => {'k': 'findTools', 'query': ?query};
}

/// 调用户接进来的外部服务（MCP）的一个工具。
class ExternalTopic extends StepTopic {
  const ExternalTopic(this.service, this.tool);

  final String service;
  final String tool;

  @override
  Map<String, Object?> toJson() => {'k': 'external', 'service': service, 'tool': tool};
}

/// 读迷你应用公开的数据，或调它公开的动作（[action]）。
class AppTopic extends StepTopic {
  const AppTopic(this.app, this.what, {this.action = false});

  final String app;
  final String what;
  final bool action;

  @override
  Map<String, Object?> toJson() => {'k': 'app', 'app': app, 'what': what, if (action) 'action': true};
}

/// 找地方，[query] 是地点名或一类地方。
class PlaceSearchTopic extends StepTopic {
  const PlaceSearchTopic(this.query);

  final String? query;

  @override
  Map<String, Object?> toJson() => {'k': 'place', 'query': ?query};
}

class RouteTopic extends StepTopic {
  const RouteTopic(this.to, this.mode);

  final String? to;
  final TravelMode mode;

  @override
  Map<String, Object?> toJson() => {'k': 'route', 'to': ?to, 'mode': mode.name};
}

class WeatherTopic extends StepTopic {
  const WeatherTopic(this.where);

  /// 查哪里；没说（学校所在的区）为空。
  final String? where;

  @override
  Map<String, Object?> toJson() => {'k': 'weather', 'where': ?where};
}

/// 交给写应用的模型做一个应用。
class BuildAppTopic extends StepTopic {
  const BuildAppTopic(this.name, {this.edit = false});

  final String? name;

  /// 改已装的应用，而不是做新的。
  final bool edit;

  @override
  Map<String, Object?> toJson() => {'k': 'buildApp', 'name': ?name, if (edit) 'edit': true};
}

/// 启动一个 Agent 单独办 [what]。
class SpawnTopic extends StepTopic {
  const SpawnTopic(this.what);

  final String what;

  @override
  Map<String, Object?> toJson() => {'k': 'spawn', 'what': what};
}

/// 把用户的话转给单独在办的一件事（自动任务、做应用）。
class PassOnTopic extends StepTopic {
  const PassOnTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'passOn'};
}

/// 停止单独在办的一件事。
class StopTopic extends StepTopic {
  const StopTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'stopAgent'};
}

/// 单独在办的事给主对话发一条消息。
class TellMainTopic extends StepTopic {
  const TellMainTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'tellMain'};
}

/// 工作区里的文件：读、写、改，或跑一条命令。
enum FileAction { read, write, edit, bash }

class FileTopic extends StepTopic {
  const FileTopic(this.action, this.what);

  final FileAction action;

  /// 读写的路径，或命令的说明（没写说明时是命令本身）。
  final String? what;

  @override
  Map<String, Object?> toJson() => {'k': 'file', 'action': action.name, 'what': ?what};
}

/// 存一项常用地点。
class PlaceSaveTopic extends StepTopic {
  const PlaceSaveTopic(this.label);

  final String? label;

  @override
  Map<String, Object?> toJson() => {'k': 'placeSave', 'label': ?label};
}

class SpacesTopic extends StepTopic {
  const SpacesTopic(this.date);

  final DateTime? date;

  @override
  Map<String, Object?> toJson() => {'k': 'spaces', 'date': ?date?.toIso8601String()};
}

class ClassroomsTopic extends StepTopic {
  const ClassroomsTopic(this.date, {this.building, this.period});

  final DateTime? date;

  /// 只查一栋楼时写的名字。
  final String? building;

  /// 只查一个大节时是第几个，从 1 起。
  final int? period;

  @override
  Map<String, Object?> toJson() => {
        'k': 'classrooms',
        'date': ?date?.toIso8601String(),
        'building': ?building,
        'period': ?period,
      };
}

class HallSearchTopic extends StepTopic {
  const HallSearchTopic(this.query);

  final String query;

  @override
  Map<String, Object?> toJson() => {'k': 'hallSearch', 'query': query};
}

class HallStatusTopic extends StepTopic {
  const HallStatusTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'hallStatus'};
}

/// 预约一处空间。[place] 取不到（编号不对）时为空。
class SpaceBookTopic extends StepTopic {
  const SpaceBookTopic(this.place);

  final String? place;

  @override
  Map<String, Object?> toJson() => {'k': 'spaceBook', 'place': ?place};
}

/// 列出能取消的预约，或把一条放进待取消的卡片。
class BookingCancelTopic extends StepTopic {
  const BookingCancelTopic({required this.listing});

  final bool listing;

  @override
  Map<String, Object?> toJson() => {'k': 'bookingCancel', 'listing': listing};
}

class HallFillTopic extends StepTopic {
  const HallFillTopic(this.matter);

  final String? matter;

  @override
  Map<String, Object?> toJson() => {'k': 'hallFill', 'matter': ?matter};
}

class HallSubmitTopic extends StepTopic {
  const HallSubmitTopic(this.matter);

  final String? matter;

  @override
  Map<String, Object?> toJson() => {'k': 'hallSubmit', 'matter': ?matter};
}

/// 记下（或改写）一条记忆，[text] 是记下的内容。
class MemorySaveTopic extends StepTopic {
  const MemorySaveTopic(this.text);

  final String? text;

  @override
  Map<String, Object?> toJson() => {'k': 'memorySave', 'text': ?text};
}

class MemorySearchTopic extends StepTopic {
  const MemorySearchTopic(this.query);

  final String? query;

  @override
  Map<String, Object?> toJson() => {'k': 'memorySearch', 'query': ?query};
}

class MemoryDeleteTopic extends StepTopic {
  const MemoryDeleteTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'memoryDelete'};
}

class ConversationSearchTopic extends StepTopic {
  const ConversationSearchTopic(this.query);

  final String? query;

  @override
  Map<String, Object?> toJson() => {'k': 'conversationSearch', 'query': ?query};
}

/// 问用户一个问题。正常情况下不成为一步（见 `AskUserTool`），只在它和别的工具同一
/// 轮调用、报错时出现。
class AskTopic extends StepTopic {
  const AskTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'ask'};
}

/// 查活动：[scope] 是 upcoming、joined、scores 之一。
class ActivitySearchTopic extends StepTopic {
  const ActivitySearchTopic({required this.scope, this.query});

  final String scope;
  final String? query;

  @override
  Map<String, Object?> toJson() => {'k': 'activitySearch', 'scope': scope, 'query': ?query};
}

/// 看一个活动的简介。[name] 取不到（编号不对）时为空。
class ActivityDetailTopic extends StepTopic {
  const ActivityDetailTopic(this.name);

  final String? name;

  @override
  Map<String, Object?> toJson() => {'k': 'activityDetail', 'name': ?name};
}

/// 报名一个活动。[name] 取不到（编号不对）时为空。
class ActivityJoinTopic extends StepTopic {
  const ActivityJoinTopic(this.name);

  final String? name;

  @override
  Map<String, Object?> toJson() => {'k': 'activityJoin', 'name': ?name};
}

/// 访客预约：只是查往期访客与规则时 [listing] 为真。
class VisitorBookTopic extends StepTopic {
  const VisitorBookTopic({required this.listing});

  final bool listing;

  @override
  Map<String, Object?> toJson() => {'k': 'visitorBook', 'listing': listing};
}

/// 校园卡挂失或解挂；[unloss] 为真是解挂。
class CardLossTopic extends StepTopic {
  const CardLossTopic({required this.unloss});

  final bool unloss;

  @override
  Map<String, Object?> toJson() => {'k': 'cardLoss', 'unloss': unloss};
}

/// 评教：列出待评的课，或按用户的话保存。
class EvaluationFillTopic extends StepTopic {
  const EvaluationFillTopic({required this.listing});

  final bool listing;

  @override
  Map<String, Object?> toJson() => {'k': 'evaluationFill', 'listing': listing};
}

class EvaluationSubmitTopic extends StepTopic {
  const EvaluationSubmitTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'evaluationSubmit'};
}

/// 建一个自动任务。
class TaskCreateTopic extends StepTopic {
  const TaskCreateTopic(this.name);

  final String? name;

  @override
  Map<String, Object?> toJson() => {'k': 'taskCreate', 'name': ?name};
}

/// 修改了一个任务的时间或要求。
class TaskUpdateTopic extends StepTopic {
  const TaskUpdateTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'taskUpdate'};
}

/// 任务自己的对话里，Remi 定下一次什么时候接着办。
class TaskNextTopic extends StepTopic {
  const TaskNextTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'taskNext'};
}

/// 自动任务的对话里，Remi 给下一次的自己记一句。只有以前的记录里有。
class TaskNoteTopic extends StepTopic {
  const TaskNoteTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'taskNote'};
}

/// 自动任务的对话里，Remi 结束这个任务。
class TaskDoneTopic extends StepTopic {
  const TaskDoneTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'taskDone'};
}

class TaskCancelTopic extends StepTopic {
  const TaskCancelTopic({required this.listing});

  final bool listing;

  @override
  Map<String, Object?> toJson() => {'k': 'taskCancel', 'listing': listing};
}

/// 搜邮件；没给关键词是看最近的。
class MailSearchTopic extends StepTopic {
  const MailSearchTopic(this.query);

  final String? query;

  @override
  Map<String, Object?> toJson() => {'k': 'mailSearch', 'query': ?query};
}

/// 读几封邮件，[subjects] 是它们的标题（编号不对的不在里面）。
class MailReadTopic extends StepTopic {
  const MailReadTopic(this.subjects);

  final List<String> subjects;

  @override
  Map<String, Object?> toJson() => {'k': 'mailRead', 'subjects': subjects};
}

/// 起草邮件：回复一封（[reply]）、写新的，或改已有的草稿（[revise]）。
class MailDraftTopic extends StepTopic {
  const MailDraftTopic({this.reply = false, this.revise = false});

  final bool reply;
  final bool revise;

  @override
  Map<String, Object?> toJson() => {'k': 'mailDraft', if (reply) 'reply': true, if (revise) 'revise': true};
}

/// 更新步骤清单（见 `tools/todo.dart`）：清单另外显示，过程里不列。
class StepsTopic extends StepTopic {
  const StepsTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'steps'};
}

/// 对用户说话（见 `speech.dart`）：过程里不列。
class SpeechTopic extends StepTopic {
  const SpeechTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'speech'};
}

/// 模型要了一个不存在的工具。
class UnknownTopic extends StepTopic {
  const UnknownTopic();

  @override
  Map<String, Object?> toJson() => {'k': 'unknown'};
}

/// 以前的对话记录里的一步：只存了界面上那一句话（[text]），不知道查的是什么。
class ArchivedTopic extends StepTopic {
  const ArchivedTopic(this.text);

  final String? text;

  @override
  Map<String, Object?> toJson() => {'k': 'archived', 'text': ?text};
}

/// 一次工具调用交给界面的全部东西。
/// 过程里一步下面列的一行结果：查的是哪一项、有几个、是哪几个。
class Finding {
  const Finding(this.label, {this.note, this.kind, this.count, this.details = const []});

  /// 「第四大节」。
  final String label;

  /// 接在名字后面的时段。
  final String? note;

  /// [count] 数的是哪一类，界面据此写单位。
  final DataKind? kind;
  final int? count;

  /// 点开以后列出的名字。
  final List<String> details;

  Map<String, Object?> toJson() => {
        'label': label,
        'note': ?note,
        'kind': ?kind?.name,
        'count': ?count,
        if (details.isNotEmpty) 'details': details,
      };

  factory Finding.fromJson(Map<String, dynamic> j) => Finding(
        j['label'] as String,
        note: j['note'] as String?,
        kind: switch (j['kind']) {
          final String name => DataKind.values.byName(name),
          _ => null,
        },
        count: j['count'] as int?,
        details: (j['details'] as List?)?.cast<String>() ?? const [],
      );
}

class ToolOutput {
  const ToolOutput({
    required this.data,
    this.counts = const {},
    this.missing = const {},
    this.found = const [],
    this.cards = const [],
    this.items = const {},
    this.images = const [],
    this.location,
    this.told = const {},
    this.after = AfterStep.read,
  });

  /// 发回模型的那份，会编成 JSON。
  final Object? data;

  /// 查到了几条，过程行的摘要用。
  final Map<DataKind, int> counts;

  /// 取数失败、这一次缺了的那几类。
  final Set<DataKind> missing;

  /// 过程里逐行列出的结果。为空时只写 [counts] 的摘要。
  final List<Finding> found;

  final List<AssistantCard> cards;

  /// 这次给了编号的数据，回答里的组件标签按编号引用（见 views.dart）。
  final Map<String, ViewItem> items;

  /// 要给模型看的图。工具结果只能是文字，图由对话循环附在结果后面的一条消息里（见
  /// `AgentLoop`）。
  final List<ToolImage> images;

  /// 这一步用了用户的位置：过程行上写出来。
  final LocationUse? location;

  /// 这一步改了对话开头资料（见 opening.dart）里的哪几项：标签与键对新的内容，删掉的为空。模型自己改的，
  /// 已经知道，不再当成变化告诉它。
  final Map<(String tag, String key), OpeningFact?> told;

  final AfterStep after;
}

/// 做完一步以后，这一问还要不要往下走。
enum AfterStep {
  /// 结果要给模型看，再请求一次。
  read,

  /// 办妥了，结果看不看都行：由同一轮里别的几步定。
  settled,

  /// 要说的都说完了：同一轮里别的几步也都不用看结果时，这一问到此结束。
  stop,

  /// 事情办完了（写应用的 finish 通过）：不管别的几步，这一问到此结束。
  end;

  /// 同一轮里的几步都做完了，这一问是不是到此结束。结果照样记进历史。
  static bool over(Iterable<AfterStep> steps) =>
      steps.contains(end) || (steps.contains(stop) && !steps.contains(read));
}

/// 一步怎么用的位置。
enum LocationUse {
  /// 按用户当前的位置排了远近。
  here,

  /// 没有位置权限，按今天上一节课的教室推测的。
  guessed,

  /// 用户说「我」，从当前位置出发（路线、周边）。
  from,
}

/// 工具读到、要附给模型看的一张图。
class ToolImage {
  const ToolImage({required this.id, required String this.source, required this.jpeg, this.piece});

  /// 工作区里一个文件的图：图片本身，或 PDF 的一页。
  const ToolImage.file({required String path, required this.jpeg, this.piece})
      : id = path,
        source = null;

  /// 图的编号（img_ 开头）；工作区里的是文件路径。
  final String id;

  /// 图从哪来：所在网页的标题。工作区里的为空。
  final String? source;

  /// 缩过、转成 JPEG 的图。
  final Uint8List jpeg;

  /// 长图切成几段时，这是第几段（如「第 1/3 段」）；PDF 是第几页；整张为空。
  final String? piece;
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------

/// 回答里 `<open>` 组件的一行入口，点了才打开，不自动跳转。
sealed class AppLink {
  const AppLink();

  /// 记进对话记录的写法，[AppLink.fromJson] 读回。
  Map<String, Object?> toJson();

  /// 读回 [toJson] 写的。认不出的为空。
  static AppLink? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    return switch (json['kind']) {
      'feature' => FeatureLink(json['feature'] as String),
      'timetable' => TimetableLink(json['week'] as int?),
      'card' => const CardLink(),
      'payCode' => const PayCodeLink(),
      'notice' => NoticeLink(Notice.fromRecord(json['notice'] as Map<String, dynamic>)),
      'matter' => MatterLink(HallMatter.fromRecord(json['matter'] as Map<String, dynamic>)),
      'community' => CommunityLink(json['resourceId'] as int, json['name'] as String, category: json['category'] as String?),
      'web' => WebLink(Uri.parse(json['url'] as String), json['title'] as String),
      _ => null,
    };
  }
}

/// 服务页登记过的一项原生功能，见 `features`。
class FeatureLink extends AppLink {
  const FeatureLink(this.feature);

  final String feature;

  @override
  Map<String, Object?> toJson() => {'kind': 'feature', 'feature': feature};
}

/// 课表标签页，可以指定第几周。
class TimetableLink extends AppLink {
  const TimetableLink(this.week);

  final int? week;

  @override
  Map<String, Object?> toJson() => {'kind': 'timetable', 'week': ?week};
}

class CardLink extends AppLink {
  const CardLink();

  @override
  Map<String, Object?> toJson() => {'kind': 'card'};
}

class PayCodeLink extends AppLink {
  const PayCodeLink();

  @override
  Map<String, Object?> toJson() => {'kind': 'payCode'};
}

class NoticeLink extends AppLink {
  const NoticeLink(this.notice);

  final Notice notice;

  @override
  Map<String, Object?> toJson() => {'kind': 'notice', 'notice': notice.toRecord()};
}

class MatterLink extends AppLink {
  const MatterLink(this.matter);

  final HallMatter matter;

  @override
  Map<String, Object?> toJson() => {'kind': 'matter', 'matter': matter.toRecord()};
}

/// 一处空闲的研讨间，打开它的预约页，由用户自己约。
class RoomLink extends AppLink {
  const RoomLink(this.room, this.date);

  final Room room;
  final DateTime date;

  /// 房间带着一整套场馆、规则与当天的时段，记不下，记下了也早已过时：记成服务页的
  /// 「空间预约」。
  @override
  Map<String, Object?> toJson() => {'kind': 'feature', 'feature': 'booking'};
}

/// 一处成长空间，打开它的时段页。
class CommunityLink extends AppLink {
  const CommunityLink(this.resourceId, this.name, {this.category});

  final int resourceId;
  final String name;

  /// 资源清单里的类别（小型研讨室、大型活动室、党建活动室）；没给为空。
  final String? category;

  @override
  Map<String, Object?> toJson() => {'kind': 'community', 'resourceId': resourceId, 'name': name, 'category': ?category};
}

class WebLink extends AppLink {
  const WebLink(this.url, this.title);

  final Uri url;
  final String title;

  @override
  Map<String, Object?> toJson() => {'kind': 'web', 'url': url.toString(), 'title': title};
}
