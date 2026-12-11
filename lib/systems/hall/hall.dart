/// 网上办事大厅（service.ruc.edu.cn）的办事流程：事项目录、我的申请、处理记录、
/// 通知消息。
///
/// 与同一站点上的预约模块（`site/reservation/*`，见 systems/reserve）共用信封
/// `{e, m, d}` 与会话，别的都不相干。
library;

import '../watch.dart';
import 'form.dart';

/// 事项目录里的一项。
///
/// 目录里混着三种东西，打开的方式各不相同，所以分成三个变体，不用一堆可空字段
/// 拼一个大类：
///
/// - [HallFormMatter]：在办事大厅里填表办理（`type` 1、2）；
/// - [HallLinkMatter]：指向别的系统（`type` 4：v.ruc 的表单、workflux、离校平台……）；
/// - [HallReserveMatter]：预约大厅（行上没有 `type`、带 `source_type`）。它的 `id`
///   是**预约大厅的标识**，与事项标识是两套编号，可能撞号，不能混在一起认。
sealed class HallMatter {
  const HallMatter({
    required this.id,
    required this.name,
    required this.departments,
    required this.views,
    required this.guide,
  });

  final int id;
  final String name;

  /// 主管部门。服务端给的是「;」隔开的一串，有的事项归两个部门。
  final List<String> departments;

  /// 全校累计访问量，目录按它排。
  final int views;

  /// 办事指南，一段 HTML，见 parseGuide；没有写指南的是空串。
  final String guide;

  /// 在网页里办理它的地址。没有线上入口（只在指南里放了小程序码）的为 null。
  Uri? get entry;

  /// 解析目录里的一行。
  ///
  /// 认不出的 `type` 直接报错：目录里每一项都要知道怎么打开，猜一个打开方式等于
  /// 给用户一个点了没反应或进错页的入口。
  factory HallMatter.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as int;
    final name = (json['name'] as String).trim();
    final departments = [
      for (final part in '${json['departName'] ?? ''}'.split(';'))
        if (part.trim().isNotEmpty) part.trim(),
    ];
    final views = json['views'] as int;
    final guide = '${json['explain'] ?? ''}';

    if (json['source_type'] != null) {
      return HallReserveMatter(
        id: id,
        name: name,
        departments: departments,
        views: views,
        guide: guide,
        sourceType: json['source_type'] as int,
        listed: json['status'] == 1,
      );
    }

    return switch (json['type']) {
      1 || 2 => HallFormMatter(
          id: id,
          name: name,
          departments: departments,
          views: views,
            guide: guide,
          pcOnly: json['mobile_limit'] == 1,
        ),
      4 => HallLinkMatter(
          id: id,
          name: name,
          departments: departments,
          views: views,
            guide: guide,
          url: _linkOf(json),
        ),
      final type => throw FormatException('事项 $id（$name）的 type 是 $type，不认识'),
    };
  }

  /// 外链事项的地址：网页手机端的跳转顺序是 `url_mobile`、`url`、`url_pc`。
  ///
  /// 三个都空的（实测「人大深圳场地预约系统」）是只在说明里放了小程序码的事项，
  /// 返回 null，由界面只给办事指南。
  static Uri? _linkOf(Map<String, dynamic> json) {
    for (final key in ['url_mobile', 'url', 'url_pc']) {
      final text = '${json[key] ?? ''}'.trim();
      if (text.isNotEmpty) return Uri.parse(text);
    }
    return null;
  }

  /// 本应用自己记下的写法（对话记录），与 [HallMatter.fromJson] 解析的目录回包不是一回事。
  Map<String, Object?> toRecord() => {
        'id': id,
        'name': name,
        'departments': departments,
        'views': views,
        'guide': guide,
        ..._variantRecord(),
      };

  Map<String, Object?> _variantRecord();

  static HallMatter fromRecord(Map<String, dynamic> j) {
    final id = j['id'] as int;
    final name = j['name'] as String;
    final departments = (j['departments'] as List).cast<String>();
    final views = j['views'] as int;
    final guide = j['guide'] as String;
    return switch (j['kind']) {
      'link' => HallLinkMatter(
          id: id,
          name: name,
          departments: departments,
          views: views,
          guide: guide,
          url: switch (j['url']) {
            final String url => Uri.parse(url),
            _ => null,
          },
        ),
      'reserve' => HallReserveMatter(
          id: id,
          name: name,
          departments: departments,
          views: views,
          guide: guide,
          sourceType: j['sourceType'] as int,
          listed: j['listed'] as bool,
        ),
      _ => HallFormMatter(id: id, name: name, departments: departments, views: views, guide: guide, pcOnly: j['pcOnly'] as bool? ?? false),
    };
  }
}

/// 在办事大厅里填表办理的事项。
class HallFormMatter extends HallMatter {
  const HallFormMatter({
    required super.id,
    required super.name,
    required super.departments,
    required super.views,
    required super.guide,
    required this.pcOnly,
  });

  /// 只能在电脑上发起（`mobile_limit` 为 1；网页手机端此时提示「请前往pc端发起」）。
  /// 为 2 的是只能在手机上发起，对本应用没有限制。
  final bool pcOnly;

  /// 网页手机端的发起页。
  ///
  /// 网页对首节点分步骤的事项走 `m_startStep`，那要先多问一次流程信息才知道。这
  /// 一页只是表单原生化之前的过渡，分步骤的事项到表单原生化时一并处理。
  @override
  Uri get entry =>
      Uri.parse('https://service.ruc.edu.cn/v2/matter/m_start?id=$id');

  @override
  Map<String, Object?> _variantRecord() => {'kind': 'form', 'pcOnly': pcOnly};
}

/// 指向别的系统的事项。
class HallLinkMatter extends HallMatter {
  const HallLinkMatter({
    required super.id,
    required super.name,
    required super.departments,
    required super.views,
    required super.guide,
    required this.url,
  });

  /// 打开它的地址；没有可打开的地址时为 null。
  final Uri? url;

  @override
  Uri? get entry => url;

  /// 只能在校园网里打开：微人大（v.ruc.edu.cn，已改为仅限校内访问）与内网地址。
  /// 微人大上的表单多已迁到数智人大的表单中心，但迁移后常改了名，按名字对不上，
  /// 不自动替换。
  bool get campusOnly {
    final host = url?.host;
    if (host == null) return false;
    return host == 'v.ruc.edu.cn' || RegExp(r'^10\.\d+\.\d+\.\d+$').hasMatch(host);
  }

  /// 指向本站预约大厅（`/v2/reserve/hallView?id=` 或手机端 `m_hallView`）时，大厅
  /// 标识；本应用原生打开。如「中关村校区学生社区成长空间预约」就是这样一条链接。
  int? get reserveHallId => _sitePage(const {'hallView', 'm_hallView'});

  /// 指向本站专题（`/v2/reserve/special_info?id=`，手机端 `m_special`）时，专题标识；
  /// 本应用原生打开。如「证明类业务办理」。
  int? get topicId => _sitePage(const {'special_info', 'm_special'});

  int? _sitePage(Set<String> pages) {
    final u = url;
    if (u == null || u.host != 'service.ruc.edu.cn') return null;
    final segments = u.pathSegments;
    if (segments.length < 2 || segments[segments.length - 2] != 'reserve' || !pages.contains(segments.last)) {
      return null;
    }
    return int.tryParse(u.queryParameters['id'] ?? '');
  }

  @override
  Map<String, Object?> _variantRecord() => {'kind': 'link', 'url': ?url?.toString()};
}

/// 预约大厅。
class HallReserveMatter extends HallMatter {
  const HallReserveMatter({
    required super.id,
    required super.name,
    required super.departments,
    required super.views,
    required super.guide,
    required this.sourceType,
    required this.listed,
  });

  /// 网页的跳转规则：1 是预约大厅，其余是单项预约。
  final int sourceType;

  /// 在用（`status` 为 1）。为 2 的网页不列出（如学生社区成长空间的大厅本身，网页
  /// 改由一条链接事项指向它），这里也不列。
  final bool listed;

  @override
  Uri get entry => sourceType == 1
      ? Uri.parse('https://service.ruc.edu.cn/v2/reserve/m_hallView?id=$id')
      : Uri.parse('https://service.ruc.edu.cn/v2/reserve/m_reserveDetail?id=$id');

  @override
  Map<String, Object?> _variantRecord() => {'kind': 'reserve', 'sourceType': sourceType, 'listed': listed};
}

/// 我的一条申请。
///
/// 清单里混着两种行：办事大厅自己的流程，与「新服务」平台转过来的第三方事项
/// （`thirdparty_id` 不为 0）。后者没有流程标识、没有当前节点，名字在
/// `thirdparty_name` 里，处理记录接口也不认它（回「流程实例不存在」），只能打开
/// 它自己的网页查看。
class HallApplication implements Watched {
  const HallApplication({
    required this.instId,
    required this.appId,
    required this.name,
    required this.status,
    required this.statusText,
    required this.node,
    required this.created,
    required this.finished,
    required this.viewPage,
    required this.thirdParty,
    this.revocable = false,
  });

  /// 流程实例标识，各接口都用它认一条申请。
  final int instId;

  final int appId;
  final String name;

  /// 服务端的状态码。实测网页各标签页对应的码：进行中 0、7，已完成 2，已驳回 4，
  /// 已撤销 1。**界面只显示 [statusText]**，码只用来判断是否还在办。
  final int status;

  /// 服务端给的状态文字，如「已完成」。
  final String statusText;

  /// 当前（或最后）所在的节点，如「审批人」；第三方事项没有。
  final String? node;

  final DateTime created;

  /// 办结时间；还在办时为 null。
  final DateTime? finished;

  /// 网页上查看这条申请（含表单内容）的地址。
  final Uri viewPage;

  final bool thirdParty;

  /// 申请人能撤回（网页在行上给「撤销申请」）：服务端的 `allow_revoke` 为 1。
  final bool revocable;

  bool get ongoing => status == 0 || status == 7;

  @override
  String get watchKey => '$instId';

  /// 状态与当前节点：审批走到下一步、办结、被驳回，都会改变其中之一。
  @override
  String get watchContent => '$status|${node ?? ''}';

  factory HallApplication.fromJson(Map<String, dynamic> json) {
    final instId = json['inst_id'] as int;
    final appId = json['app_id'] as int;
    final thirdParty = (json['thirdparty_id'] as int) != 0;
    final name = thirdParty
        ? (json['thirdparty_name'] as String).trim()
        : (json['app_name'] as String).trim();
    final node = thirdParty ? null : (json['task_node_name'] as String).trim();
    final finished = '${json['finished'] ?? ''}'.trim();
    return HallApplication(
      instId: instId,
      appId: appId,
      name: name,
      status: json['status'] as int,
      statusText: (json['inst_status'] as String).trim(),
      node: node == null || node.isEmpty ? null : node,
      created: hallTime(json['created'] as String),
      finished: finished.isEmpty ? null : hallTime(finished),
      viewPage: thirdParty
          ? Uri.parse(json['thirdparty_form_mobile_url_view'] as String)
          : Uri.parse('https://service.ruc.edu.cn/v2/matter/m_examine'
              '?type=launch&inst_id=$instId&app_id=$appId'),
      thirdParty: thirdParty,
      // 网页只按真假判断（`r.allow_revoke ? 撤销申请 : 无`），实测取值是 0 与 1。
      revocable: json['allow_revoke'] == 1,
    );
  }

  /// 本应用自己记下的写法（对话记录），与 [HallApplication.fromJson] 解析的回包不是一回事。
  Map<String, Object?> toRecord() => {
        'instId': instId,
        'appId': appId,
        'name': name,
        'status': status,
        'statusText': statusText,
        'node': ?node,
        'created': created.toIso8601String(),
        'finished': ?finished?.toIso8601String(),
        'viewPage': viewPage.toString(),
        'thirdParty': thirdParty,
        'revocable': revocable,
      };

  factory HallApplication.fromRecord(Map<String, dynamic> j) => HallApplication(
        instId: j['instId'] as int,
        appId: j['appId'] as int,
        name: j['name'] as String,
        status: j['status'] as int,
        statusText: j['statusText'] as String,
        node: j['node'] as String?,
        created: DateTime.parse(j['created'] as String),
        finished: switch (j['finished']) {
          final String at => DateTime.parse(at),
          _ => null,
        },
        viewPage: Uri.parse(j['viewPage'] as String),
        thirdParty: j['thirdParty'] as bool,
        revocable: j['revocable'] as bool? ?? false,
      );
}

/// 处理记录里的一步：谁、在哪个节点、做了什么、留了什么意见。
class HallLogEntry {
  const HallLogEntry({
    required this.node,
    required this.action,
    required this.person,
    required this.department,
    required this.comment,
    required this.at,
  });

  /// 节点名，如「发起者」「审批」「已完成」。
  final String node;

  /// 操作，如「提交」「同意」「已完成」。
  final String action;

  /// 经办人；「已完成」这类系统步骤没有人，为 null。
  final String? person;
  final String? department;

  /// 审批意见；没写为 null。
  final String? comment;

  final DateTime at;

  factory HallLogEntry.fromJson(Map<String, dynamic> json) {
    String? text(String key) {
      final value = '${json[key] ?? ''}'.trim();
      return value.isEmpty ? null : value;
    }

    return HallLogEntry(
      node: (json['nodeName'] as String).trim(),
      action: (json['operation_desc'] as String).trim(),
      person: text('userName'),
      department: text('userDepartment'),
      comment: text('comment'),
      at: hallTime(json['created'] as String),
    );
  }
}

/// 一条通知消息。
class HallMessage {
  const HallMessage({
    required this.id,
    required this.read,
    required this.kind,
    required this.text,
    required this.at,
    required this.link,
    required this.instId,
  });

  /// 标记已读时用的标识。**不会是 0**：`id=0` 在服务端表示「全部标为已读」。
  final int id;

  final bool read;

  /// 服务端给的类型名，如「申请」「明文消息」「服务通知」。
  final String kind;

  final String text;
  final DateTime at;

  /// 消息指向的页面；手机端地址优先。没有为 null。
  final Uri? link;

  /// 消息说的是哪一条申请（`dataid`）；与申请无关的消息（评价邀请、第三方事项的
  /// 通知）为 null。
  final int? instId;

  HallMessage markedRead() =>
      HallMessage(id: id, read: true, kind: kind, text: text, at: at, link: link, instId: instId);

  factory HallMessage.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as int;
    if (id == 0) throw const FormatException('消息的 id 是 0，那是「全部」的意思');
    final content = json['content'] as Map<String, dynamic>;
    final args = content['args'];
    Uri? link;
    if (args is Map) {
      for (final key in ['addr_m', 'addr']) {
        final text = '${args[key] ?? ''}'.trim();
        if (text.isNotEmpty) {
          link = Uri.parse(text);
          break;
        }
      }
    }
    return HallMessage(
      id: id,
      read: json['isread'] != 0,
      kind: (json['typeName'] as String).trim(),
      text: (content['content'] as String).trim(),
      at: hallTime(json['created'] as String),
      link: link,
      instId: switch (json['dataid'] as int) { 0 => null, final id => id },
    );
  }
}

/// 一页消息与总条数。
class HallMessagePage {
  const HallMessagePage({required this.messages, required this.total});

  final List<HallMessage> messages;
  final int total;
}

/// 两个计数：未读消息、待办。
class HallCounts {
  const HallCounts({required this.unreadMessages, required this.todo});

  final int unreadMessages;
  final int todo;
}

/// 服务端的时间写法「2026-11-11 17:49:01」，按本地时间理解。
DateTime hallTime(String text) {
  final value = DateTime.tryParse(text.trim());
  if (value == null) throw FormatException('时间写法不认识：$text');
  return value;
}

/// 发起一个事项要的东西：流程信息、各张表（解析结果加预填值）、发起人所在部门。
class HallLaunch {
  const HallLaunch({
    required this.appId,
    required this.name,
    required this.forms,
    required this.submitText,
    required this.successText,
    required this.departId,
    required this.entry,
    this.stepNames = const [],
    this.step = 0,
    this.reserveId,
  });

  /// 从预约进来的：预约号（网页网址里的 `reserve_id`）。表单里的数据源凭它取回
  /// 约好的资源与时段，提交时也带上它；单独发起的为 null。
  final int? reserveId;

  /// 网页上的发起页，原生办不了时去那里。
  final Uri entry;

  final int appId;
  final String name;
  final List<HallLaunchForm> forms;

  /// 提交按钮上的字，如「正式提交」；空串时用本应用自己的。
  final String submitText;

  /// 提交成功后的提示，如「发起成功」或一段提醒。
  final String successText;

  /// 发起人所在的部门（学院），提交时作 `starter_depart_id`。
  final int departId;

  /// 分步骤的事项（在学证明等）各步的名称，如「填写申请表」「预览证明文件」；不分
  /// 步骤的为空。只有一步的也照样列出。
  ///
  /// 步骤由服务端推进：当前这一步照常提交，服务端记下进度、按所填选出下一步的表，
  /// 重取发起数据就是下一步（见 [HallRepository.submit]）。
  final List<String> stepNames;

  /// 当前是第几步，从 0 起（发起数据的 `currstep`）。
  final int step;

  /// 这一步提交后就办完了，不再有下一步。
  bool get lastStep => step >= stepNames.length - 1;
}

/// 提交一步的结果。
enum HallSubmitOutcome {
  /// 办完了，申请已发起。
  done,

  /// 服务端记下了这一步，进入下一步。
  nextStep,
}

class HallLaunchForm {
  const HallLaunchForm({required this.form, required this.prefill});

  final HallFormParse form;

  /// 服务端预填的值（发起人姓名、学号这类用户信息）。
  final Map<String, dynamic> prefill;
}

/// 提交被服务端按栏拒绝（`e` 为 10049）。
///
/// [details] 是服务端给的原样（表单号 → 错误），形状还没见过，不解析，只把其中
/// 的文字摘出来给人看。
class HallFieldErrors implements Exception {
  const HallFieldErrors(this.details, this.message);

  final Object? details;
  final String message;

  /// 被拒是因为流水号已被别人用了（网页 `serialIsUsed`：某张表的错误里有
  /// `type` 为 `serial` 的一项）。重取发起数据就有新的号。
  bool get serialUsed => switch (details) {
        final Map m => m.values.any((errors) => errors is List && errors.any((e) => e is Map && e['type'] == 'serial')),
        _ => false,
      };

  /// 错误里所有的文字。
  List<String> get texts {
    final out = <String>[];
    void walk(Object? v) {
      switch (v) {
        case final String s when s.trim().isNotEmpty:
          out.add(s.trim());
        case final Map m:
          m.values.forEach(walk);
        case final List l:
          l.forEach(walk);
      }
    }

    walk(details);
    return out;
  }

  @override
  String toString() => [message, ...texts].where((t) => t.isNotEmpty).join('\n');
}

/// 首页各栏引用的一项事项：预约大厅、单项预约与表单、链接事项各有一套标识，会重号
/// （如标识 3 既是一项预约，也可能是一项事项），所以带上是哪一类。
typedef HallMatterRef = ({bool reserve, int id});

extension HallMatterRefOf on HallMatter {
  HallMatterRef get ref => (reserve: this is HallReserveMatter, id: id);
}

/// 一个专题（网页「专题服务」，`app-special-topic/details`）：一段说明，下面分组列出
/// 事项，如「证明类业务办理」分「毕业生证明类业务办理」「学生证明类业务办理」两组。
///
/// 照网页手机端 `m_special`：说明用的是 `desc_pc_content`（不看 `desc_mobile_*`），
/// 组名总是显示（不看 `show_name`），组说明在 `desc_set` 为 1 时显示。
class HallTopic {
  const HallTopic({required this.id, required this.name, required this.description, required this.groups});

  final int id;
  final String name;

  /// 说明（HTML，与办事指南同一种写法）；没有为空串。
  final String description;
  final List<HallTopicGroup> groups;

  factory HallTopic.fromJson(Map<String, dynamic> json) {
    // 只有一组时是数组，多组时是以序号为键的对象（如专题 3 的键是 "0"、"2"）。
    final groups = switch (json['groups']) {
      final Map m => m.values.toList(),
      final List l => l,
      final other => throw FormatException('专题 ${json['id']} 的 groups 是 ${other.runtimeType}'),
    };
    return HallTopic(
      id: json['id'] as int,
      name: '${json['name']}'.trim(),
      description: '${json['desc_pc_content'] ?? ''}',
      groups: [for (final g in groups) HallTopicGroup.fromJson((g as Map).cast<String, dynamic>())],
    );
  }
}

class HallTopicGroup {
  const HallTopicGroup({required this.name, required this.description, required this.items});

  final String name;

  /// 组说明（HTML）；不显示的为空串。
  final String description;
  final List<HallTopicItem> items;

  factory HallTopicGroup.fromJson(Map<String, dynamic> json) => HallTopicGroup(
        name: '${json['name']}'.trim(),
        description: '${json['desc_set']}' == '1' ? '${json['desc_content'] ?? ''}' : '',
        items: [for (final a in (json['app'] as List)) HallTopicItem.fromJson((a as Map).cast<String, dynamic>())],
      );
}

/// 专题里的一项：关联目录里的事项（`type` 为 1，显示专题里给的名字，可能与目录里的
/// 不同，如「在读证明」就是「在学证明」），或一条自填的链接。
sealed class HallTopicItem {
  const HallTopicItem(this.name);

  final String name;

  factory HallTopicItem.fromJson(Map<String, dynamic> json) {
    final name = '${json['name']}'.trim();
    if (json['type'] == 1) return HallTopicMatter(name, json['app_id'] as int);
    final url = Uri.tryParse('${json['url'] ?? ''}'.trim());
    if (url == null || !url.hasScheme) throw FormatException('专题项「$name」的链接是 ${json['url']}');
    return HallTopicLink(name, url);
  }
}

class HallTopicMatter extends HallTopicItem {
  const HallTopicMatter(super.name, this.id);

  /// 事项标识（专题只关联表单与链接事项，不关联预约）。
  final int id;

  HallMatterRef get ref => (reserve: false, id: id);
}

class HallTopicLink extends HallTopicItem {
  const HallTopicLink(super.name, this.url);

  final Uri url;
}

/// 一个分类（「生活服务」「IT服务」……）与其中的事项。
class HallTag {
  const HallTag({required this.id, required this.name, required this.matters});

  final int id;
  final String name;
  final List<HallMatterRef> matters;
}
