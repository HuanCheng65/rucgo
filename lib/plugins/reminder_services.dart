/// 提醒：一类一个插件，发之前过一遍 [reminderList]。
///
/// 整类换掉用 `replace('reminders.classes')`：App 不再发这一类，由应用自己发通知。只改时刻、改字、少发几条的，
/// 用 `after('reminders.list@1')`。
library;

import '../capabilities/campus/common.dart' show local;
import '../reminders/reminder_plan.dart';
import '../reminders/reminder_scheduler.dart' show ReminderPlugins;
import 'agent_services.dart' show ServiceType;
import 'builtin/item_plugin.dart';
import 'data_items.dart';
import 'js_plugin.dart';
import 'kernel.dart';

/// 一类提醒的插件，编号是这个加上 [ReminderKind] 的名字。
const reminderPluginPrefix = 'reminders.';

/// 不交给迷你应用的：用户自己定的用量上限到了、点过「提醒我」的校医院放号，不能被改掉；Remi 主动说的话里有从邮件、日程、记忆里看来的内容。
const privateReminders = {ReminderKind.remi, ReminderKind.usage, ReminderKind.hospital};

String _kindId(ReminderKind kind) => kind.name;

/// App 现在发哪几类。
const reminderKinds = ListMethod<void, ReminderKind>(
  'reminders.kinds@1',
  id: _kindId,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 一类里要发的几条。
typedef ReminderBatch = ({ReminderKind kind, List<Reminder> items});

const reminderList = Method<ReminderBatch, List<Reminder>>(
  'reminders.list@1',
  policy: ServicePolicy(timeout: Duration(seconds: 3)),
);

const reminderItemShape = {
  'id': 'string',
  'at': {'date': '什么时候发'},
  'title': 'string',
  'body': 'string',
};

final _kindNames = [for (final k in ReminderKind.values) if (!privateReminders.contains(k)) k.name];

final reminderServiceTypes = [
  ServiceType(
    'reminders.list@1',
    describe: 'App 要发的一类提醒，发之前过一遍。能去掉、换时刻、改标题和正文，不能加新的。'
        'classes 上课、reservations 预约、activities 活动、exams 考试、events 自己添加的日程、todos 待办是排好的一串，'
        '改了数据会重新来一遍；balance 余额、power 电量、grades 新成绩、applications 申请、homework 作业、courseware 课件是正要发的一条。'
        '要整类换成自己的，用 replace(\'reminders.…\')。',
    args: {
      'kind': {'oneOf': _kindNames},
    },
    result: const {
      'list': {'ref': 'ReminderItem'},
    },
  ),
];

JsonItem _encode(Reminder r) => {'id': '${r.id}', 'at': local(r.at), 'title': r.title, 'body': r.body};

final reminderListJs = JsCodec<ReminderBatch, List<Reminder>>(
  method: reminderList,
  kept: true,
  encodeArgs: (b) => {'kind': b.kind.name},
  decodeArgs: (_, original) => original,
  encodeResult: (items) => [for (final r in items) _encode(r)],
  decodeResult: (json, inner) => changedItems(
    json,
    itemsById(inner, [for (final r in inner) _encode(r)]),
    (m, original) {
      if (original == null) throw const FormatException('不能加新的提醒；应用自己的提醒用 notify 发');
      final title = m['title'] as String;
      if (title.trim().isEmpty) throw const FormatException('提醒的 title 不能是空的');
      return original.changed(at: DateTime.parse(m['at'] as String), title: title, body: m['body'] as String);
    },
  ),
);

final reminderServiceCodecs = <String, JsHookCodec>{reminderList.name: reminderListJs};

List<Plugin> reminderPlugins() => [
  ...itemPlugins(
    reminderPluginPrefix,
    reminderKinds,
    // Remi 主动发来的那一类，由会主动说话的插件自己放进来。
    [for (final k in ReminderKind.values) if (k != ReminderKind.remi) k],
    open: (k) => !privateReminders.contains(k),
  ),
  _ReminderListPlugin(),
];

class _ReminderListPlugin extends Plugin {
  @override
  String get id => 'app.reminders';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.provide(reminderList, (b) => b.items);
}

/// 排程器问插件的那两件事。
class KernelReminders implements ReminderPlugins {
  const KernelReminders(this._kernel);

  final Kernel _kernel;

  @override
  bool sends(ReminderKind kind) => _kernel.get(reminderKinds, null).contains(kind);

  @override
  Future<List<Reminder>> revise(ReminderKind kind, List<Reminder> items) async =>
      items.isEmpty || privateReminders.contains(kind) ? items : _kernel.call(reminderList, (kind: kind, items: items));
}
