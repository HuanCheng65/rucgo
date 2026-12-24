/// 「此刻」开放给迷你应用：provide 说自己的几件，after 改或去掉别人给的。
library;

import 'package:flutter/material.dart' show BuildContext, Icons;

import '../capabilities/campus/common.dart' show local, ymd;
import '../miniapp/apps.dart' show miniAppByCaller, openMiniApp;
import '../state/today_settings.dart' show NowKind;
import '../ui/today/now_sources.dart';
import '../ui/today/tiles/tile_specs.dart' show TileRefresh;
import 'agenda_services.dart' show agendaTime;
import 'agent_services.dart' show ServiceType;
import 'js_list_codec.dart';
import 'js_plugin.dart' show JsHookCodec;

final todayNowJs = JsListCodec<NowRequest, NowItem>(
  method: todayNow,
  encodeArgs: (r) => {'day': ymd(r.day)},
  // 「8 分钟后」每分钟都变，不交给应用：它要的话看 at。
  // 只要了日程权限的应用，不能从这里看到余额、申请这些。
  encodeItem: (i) => {
    'kind': i.kind?.name ?? 'app',
    'label': i.label,
    if (_scheduleKinds.contains(i.kind)) 'title': i.title,
    'urgent': i.urgent,
    if (i.at != null) 'at': local(i.at!),
  },
  decodeItem: _item,
);

final nowServiceCodecs = <String, JsHookCodec>{todayNow.name: todayNowJs};

const _scheduleKinds = {NowKind.classes, NowKind.reservations, NowKind.exams, NowKind.evaluation};

String _text(Object? value, String name) {
  final text = value is String ? value.trim() : '';
  if (text.isEmpty) throw FormatException('$name 要写成一句短的话');
  return text;
}

NowItem _item(Map<String, Object?> json, NowItem? original, String app) {
  final label = _text(json['label'], 'label');
  final urgent = json['urgent'] == true;
  if (original != null) {
    return original.changed(
      label: label,
      title: json['title'] == null ? null : _text(json['title'], 'title'),
      urgent: urgent,
    );
  }
  final title = _text(json['title'], 'title');
  final id = json['id'];
  if ((id is! String || id.isEmpty) && id is! num) throw const FormatException('每一件都要有 id，同一件事每次给同一个');
  DateTime? time(String name) => json[name] == null ? null : agendaTime(json[name], name);
  return NowItem(
    key: '$app:$id',
    kind: null,
    app: app,
    icon: miniAppByCaller(app)?.icon ?? Icons.widgets_rounded,
    label: label,
    title: title,
    urgent: urgent,
    at: time('at'),
    from: time('from'),
    until: time('until'),
    open: (BuildContext context, _) async {
      if (miniAppByCaller(app) case final app?) await openMiniApp(context, app);
    },
    refresh: TileRefresh(const []),
  );
}

const _label = {'string': '是什么，两到四个字，如「上课」「取快递」'};
const _title = {'string': '主要内容，如「网络与通信 · 立德807」'};

const nowCardShape = {
  'id': 'string',
  'kind': {
    'oneOf': [
      'classes',
      'reservations',
      'exams',
      'evaluation',
      'applications',
      'money',
      'visitors',
      'repairs',
      'library',
      'hospital',
      'app',
    ],
  },
  'label': _label,
  'title': {
    'optional': {'string': '主要内容，如「网络与通信 · 立德807」；只有课、预约、考试、评教带着，写了就换掉原来的'},
  },
  'urgent': {'boolean': '紧急：整张反色，排在最前'},
  'at': {
    'optional': {'string': '什么时候的事，YYYY-MM-DDTHH:mm:ss'},
  },
};

const givenNowCardShape = {
  'id': {'string': '应用自己的编号，同一件事每次给同一个'},
  'label': _label,
  'title': _title,
  'urgent': {
    'optional': {'boolean': '紧急：整张反色，排在最前。只给马上要做的事'},
  },
  'at': {
    'optional': {'string': '什么时候的事，YYYY-MM-DDTHH:mm。写了就显示还有多久，并按它排先后'},
  },
  'from': {
    'optional': {'string': '从什么时候起出现，YYYY-MM-DDTHH:mm；不写就一直在'},
  },
  'until': {
    'optional': {'string': '到什么时候不再出现，YYYY-MM-DDTHH:mm；不写就一直在'},
  },
};

final nowServiceTypes = [
  ServiceType(
    todayNow.name,
    describe: '今天页最上面「此刻」里的几张卡：到点要做的事。只放有始有终、现在就该知道的，不放常驻的信息。'
        '自带的几类在今天页放了对应磁贴时不出现。先后由 App 排：紧急的在前，其余按时间。点开应用加的卡就打开应用。',
    args: const {
      'day': {'string': '今天，YYYY-MM-DD'},
    },
    result: const {
      'list': {'ref': 'NowCard'},
    },
    given: const {'ref': 'GivenNowCard'},
  ),
];
