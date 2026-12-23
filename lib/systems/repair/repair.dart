/// 报修：学校表单中心 easyform3 上的三张表。
///
/// 表单不写死：栏目、选项、必填、提示都从表单定义（`PAGE_JSON`）现取。本应用只认
/// 这三张表实际用到的几种控件；遇到别的控件，整张表交给网页，不做半套。
library;

import 'dart:convert';

import '../watch.dart';

/// 本应用原生办理的三张表，按「线上报修」三格的顺序。
enum RepairKind {
  network(281),
  card(250),
  billing(280);

  const RepairKind(this.formId);

  /// 表单中心里这张表的号（`activityId`）。
  final int formId;

  static RepairKind? ofFormId(int id) =>
      values.where((k) => k.formId == id).firstOrNull;

  /// 门户与清单里这张表的网页地址。
  Uri get webUrl => Uri.parse('https://my.ruc.edu.cn/easyform3/api/page/static/$formId');

  /// 门户条目的地址若是这三张表之一，返回是哪一张。
  static RepairKind? ofUrl(Uri url) {
    if (url.host != 'my.ruc.edu.cn') return null;
    final match = RegExp(r'^/easyform3/api/page/static/(\d+)/?$').firstMatch(url.path);
    return match == null ? null : ofFormId(int.parse(match[1]!));
  }
}

/// 表单里有本应用不认识的控件，整张表交给网页。
class UnsupportedRepairForm implements Exception {
  const UnsupportedRepairForm(this.reason);

  final String reason;

  @override
  String toString() => 'UnsupportedRepairForm($reason)';
}

/// 学校系统拒绝了这次请求，[message] 是它的原话。
class RepairRejected implements Exception {
  const RepairRejected(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 取出 easyform3 信封 `{code, msg, result: {data}}` 里的 `data`。
///
/// 成功时 `code` 是 `success`（网页的判法：不分大小写含 success，或者是 200）。
Object? unwrapEasyform(Map<String, dynamic> body) {
  checkEasyformCode(body);
  final result = body['result'];
  if (result is! Map<String, dynamic>) {
    throw FormatException('表单中心的回包没有 result：${result.runtimeType}');
  }
  return result['data'];
}

/// 只看信封的 `code`：不成功就抛 [RepairRejected]，带着学校的原话。
void checkEasyformCode(Map<String, dynamic> body) {
  final code = '${body['code']}';
  if (!RegExp('success', caseSensitive: false).hasMatch(code) && code != '200') {
    throw RepairRejected('${body['msg'] ?? code}'.trim());
  }
}

// ---------------------------------------------------------------------------
// 表单定义
// ---------------------------------------------------------------------------

/// 一栏是什么控件。
enum RepairFieldType {
  /// 学工号、姓名：不显示，提交时照个人信息带上。
  identity,

  /// 手机、办公电话、邮箱：预填、可改，放在最后一块。
  contact,

  /// 单选、下拉：选项片。
  choice,

  /// 单行文本。
  text,

  /// 多行文本。
  longText,

  /// 日期时间，按 [RepairField.format] 写成字符串。
  dateTime,

  /// 批量上传：照片格。值是服务端存下的文件名。
  files,
}

class RepairOption {
  const RepairOption({required this.label, required this.value});

  final String label;
  final String value;
}

/// 表单里的一栏。
class RepairField {
  const RepairField({
    required this.control,
    required this.type,
    required this.name,
    required this.label,
    required this.required,
    this.help = '',
    this.placeholder = '',
    this.options = const [],
    this.format = '',
    this.accept = const [],
    this.maxBytes,
  });

  /// 学校的控件名（`IDCode`、`Radio`……）。
  final String control;
  final RepairFieldType type;

  /// 提交时的键（`formItemProps.name`）。
  final String name;
  final String label;
  final bool required;

  /// 栏下的提示（`helpText`，只在 `showHelpText` 为真时有）。
  final String help;
  final String placeholder;
  final List<RepairOption> options;

  /// 日期时间的格式，只认 [dateTimeFormat] 这一种。
  final String format;

  /// 上传允许的扩展名（带点、小写）。
  final List<String> accept;
  final int? maxBytes;

  /// 本应用会写的日期时间格式（网页 dayjs 的写法）。
  static const dateTimeFormat = 'YYYY-MM-DD HH:mm';
}

/// 一张报修表的定义。
class RepairForm {
  const RepairForm({
    required this.id,
    required this.name,
    required this.description,
    required this.department,
    required this.fields,
  });

  final int id;
  final String name;
  final String description;

  /// 受理部门（`responsibleDepartment.name`），如「信息技术中心」。
  final String department;
  final List<RepairField> fields;

  RepairKind get kind => RepairKind.ofFormId(id)!;

  /// 要用户填、要显示出来的栏（个人信息与联系方式以外的）。
  List<RepairField> get body => [
        for (final f in fields)
          if (f.type != RepairFieldType.identity && f.type != RepairFieldType.contact) f,
      ];

  List<RepairField> get contacts => [
        for (final f in fields)
          if (f.type == RepairFieldType.contact) f,
      ];

  /// 从 `api/page/static/<id>` 回的网页里取出 `var PAGE_JSON = {...}` 解析。
  factory RepairForm.fromPage(String html) {
    const marker = 'var PAGE_JSON = ';
    final start = html.indexOf(marker);
    if (start < 0) throw const FormatException('网页里没有 PAGE_JSON');
    final end = html.indexOf('</script>', start);
    if (end < 0) throw const FormatException('PAGE_JSON 所在的脚本没有结束');
    var text = html.substring(start + marker.length, end).trim();
    if (text.endsWith(';')) text = text.substring(0, text.length - 1);
    final json = jsonDecode(text);
    if (json is! Map<String, dynamic>) {
      throw FormatException('PAGE_JSON 不是对象：${json.runtimeType}');
    }
    return RepairForm.fromJson(json);
  }

  factory RepairForm.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    if (id is! int) throw FormatException('PAGE_JSON.id 不是整数：$id');
    // 没有流程的表提交走另一个接口、另一种请求体，三张报修表都有流程，只认这一种。
    if (json['hasWorkflow'] != true) {
      throw const UnsupportedRepairForm('表单没有审批流程');
    }
    final define = json['pageDefine'];
    if (define is! Map<String, dynamic>) throw const FormatException('PAGE_JSON 没有 pageDefine');
    final tree = define['componentsTree'];
    if (tree is! List) throw const FormatException('pageDefine 没有 componentsTree');
    final department = json['responsibleDepartment'];
    return RepairForm(
      id: id,
      name: '${json['name'] ?? ''}'.trim(),
      description: '${json['desc'] ?? ''}'.trim(),
      department: department is Map ? '${department['name'] ?? ''}'.trim() : '',
      fields: [for (final node in tree) _field(_object(node, 'componentsTree 的一项'))],
    );
  }

  static RepairField _field(Map<String, dynamic> node) {
    final control = '${node['name']}';
    final children = node['children'];
    // 带子项的是容器或分组，三张表里都没有；它们的排法与取值没核对过。
    if (children is List && children.isNotEmpty) {
      throw UnsupportedRepairForm('$control 带有子控件');
    }
    final type = switch (control) {
      'IDCode' || 'FullName' => RepairFieldType.identity,
      'MobilePhone' || 'OfficePhone' || 'Email' => RepairFieldType.contact,
      'Radio' || 'Select' => RepairFieldType.choice,
      'Input' => RepairFieldType.text,
      'TextArea' => RepairFieldType.longText,
      'DateTime' => RepairFieldType.dateTime,
      'UploadFiles' => RepairFieldType.files,
      _ => throw UnsupportedRepairForm('不认识的控件 $control'),
    };
    final item = _object(node['formItemProps'], '$control 的 formItemProps');
    final props = node['props'] is Map<String, dynamic> ? node['props'] as Map<String, dynamic> : const <String, dynamic>{};
    final name = item['name'];
    if (name is! String || name.isEmpty) throw FormatException('$control 没有 formItemProps.name');

    final options = switch (type) {
      RepairFieldType.choice => [
          for (final o in props['options'] as List? ?? const [])
            RepairOption(label: '${_object(o, '选项')['label']}', value: '${_object(o, '选项')['value']}'),
        ],
      _ => const <RepairOption>[],
    };
    if (type == RepairFieldType.choice && options.isEmpty) {
      throw FormatException('$name 是单选，却没有选项');
    }

    final format = type == RepairFieldType.dateTime ? '${props['format'] ?? ''}' : '';
    if (type == RepairFieldType.dateTime && format != RepairField.dateTimeFormat) {
      throw UnsupportedRepairForm('日期时间格式 $format');
    }

    final accept = type == RepairFieldType.files
        ? [
            for (final group in props['accept'] as List? ?? const [])
              for (final ext in '$group'.split(','))
                if (ext.trim().isNotEmpty) ext.trim().toLowerCase(),
          ]
        : const <String>[];

    return RepairField(
      control: control,
      type: type,
      name: name,
      label: '${item['label'] ?? ''}'.trim(),
      required: item['required'] == true,
      help: item['showHelpText'] == true ? '${item['helpText'] ?? ''}'.trim() : '',
      placeholder: '${props['placeholder'] ?? ''}'.trim(),
      options: options,
      format: format,
      accept: accept,
      maxBytes: type == RepairFieldType.files ? _bytes(props['maxFileSize']) : null,
    );
  }

  /// `50MB` 这样的写法换成字节数；没写就是不限。
  static int? _bytes(Object? text) {
    if (text == null || '$text'.isEmpty) return null;
    final match = RegExp(r'^(\d+(?:\.\d+)?)\s*(KB|MB|GB)$', caseSensitive: false).firstMatch('$text'.trim());
    if (match == null) throw FormatException('看不懂的文件大小上限：$text');
    final unit = switch (match[2]!.toUpperCase()) { 'KB' => 1 << 10, 'MB' => 1 << 20, _ => 1 << 30 };
    return (double.parse(match[1]!) * unit).round();
  }
}

Map<String, dynamic> _object(Object? value, String what) => switch (value) {
      final Map<String, dynamic> map => map,
      _ => throw FormatException('$what 不是对象：${value.runtimeType}'),
    };

// ---------------------------------------------------------------------------
// 个人信息与流程
// ---------------------------------------------------------------------------

/// `api/user/userInfo` 里提交要带、表单要预填的几项。
class RepairIdentity {
  const RepairIdentity({
    required this.idCode,
    required this.fullName,
    required this.contacts,
  });

  final String idCode;
  final String fullName;

  /// 联系方式的预填值，按提交键（`mobilePhone`、`officePhone`、`email`）。
  final Map<String, String> contacts;

  factory RepairIdentity.fromJson(Map<String, dynamic> data) {
    String text(String key) => data[key] == null ? '' : '${data[key]}'.trim();
    final idCode = text('idCode');
    final fullName = text('fullName');
    if (idCode.isEmpty || fullName.isEmpty) {
      throw const FormatException('表单中心的个人信息里没有学工号或姓名');
    }
    return RepairIdentity(
      idCode: idCode,
      fullName: fullName,
      contacts: {
        for (final key in const ['mobilePhone', 'officePhone', 'email']) key: text(key),
      },
    );
  }

  /// 身份栏（学工号、姓名）的值。
  String? valueOf(RepairField field) => switch (field.control) {
        'IDCode' => idCode,
        'FullName' => fullName,
        _ => null,
      };
}

/// 一个受理人：提交时随请求带上的名单里的一位。
class RepairAssignee {
  const RepairAssignee({required this.type, required this.code, required this.name});

  final String type;
  final String code;
  final String name;

  Map<String, String> toJson() => {'type': type, 'code': code, 'name': name};
}

/// 提交时的去向：填写环节通往受理环节的那条连线，以及受理环节的人。
///
/// 网页的「下一步」控件默认把受理环节的人全部勾上（`nextFlow`），这里照做：与
/// 网页的表单值逐人、逐序核对过（250 表，11 人）。
class RepairRoute {
  const RepairRoute({required this.flowId, required this.assignees});

  final String flowId;
  final List<RepairAssignee> assignees;

  /// [context] 是 `queryContext` 的 data，[participants] 是 `queryProcessParticipants`
  /// 的 data。
  factory RepairRoute.parse(Map<String, dynamic> context, List<dynamic> participants) {
    final current = _object(context['currentAct'], 'currentAct');
    if (current['activityId'] != 'creator') {
      throw FormatException('当前环节不是填写环节：${current['activityId']}');
    }
    final connectors = [
      for (final c in context['connectors'] as List? ?? const [])
        if (_object(c, 'connector')['decision'] == 'PASSED') c as Map<String, dynamic>,
    ];
    if (connectors.length != 1) {
      // 有分支的表要用户选去向，报修表只有一条。
      throw UnsupportedRepairForm('提交有 ${connectors.length} 条去向');
    }
    final connector = connectors.single;
    final target = '${connector['targetAct']}';
    final node = participants
        .map((p) => _object(p, '环节参与人'))
        .where((p) => p['activityId'] == target)
        .firstOrNull;
    if (node == null) throw FormatException('参与人里没有受理环节 $target');
    final people = [
      for (final p in node['participants'] as List? ?? const [])
        if (_object(p, '参与人') case final person)
          RepairAssignee(type: '${person['type']}', code: '${person['code']}', name: '${person['name']}'),
    ];
    if (people.isEmpty) throw FormatException('受理环节 $target 没有受理人');
    if (people.any((p) => p.type != 'user')) {
      // 部门、岗位类的参与人在网页里要先展开，没核对过。
      throw const UnsupportedRepairForm('受理人不全是个人');
    }
    return RepairRoute(flowId: '${connector['id']}', assignees: people);
  }
}

// ---------------------------------------------------------------------------
// 填写中的值、校验与提交体
// ---------------------------------------------------------------------------

/// 一张照片：本机的文件与上传后服务端给的文件名。
class RepairPhoto {
  const RepairPhoto({required this.path, required this.stored});

  /// 本机路径。草稿存下它，回来时还画得出缩略图。
  final String path;

  /// 服务端存下的文件名（`0dc4…4639.png`），提交时就交它。
  final String stored;

  Map<String, String> toJson() => {'path': path, 'stored': stored};

  factory RepairPhoto.fromJson(Map<String, dynamic> json) =>
      RepairPhoto(path: '${json['path']}', stored: '${json['stored']}');
}

/// 一张表正在填的值：文字与选项按提交键存字符串，照片存 [RepairPhoto]。
class RepairValues {
  RepairValues({Map<String, String>? text, Map<String, List<RepairPhoto>>? photos})
      : text = text ?? {},
        photos = photos ?? {};

  final Map<String, String> text;
  final Map<String, List<RepairPhoto>> photos;

  String textOf(RepairField field) => text[field.name] ?? '';
  List<RepairPhoto> photosOf(RepairField field) => photos[field.name] ?? const [];

  bool filled(RepairField field) => field.type == RepairFieldType.files
      ? photosOf(field).isNotEmpty
      : textOf(field).trim().isNotEmpty;

  /// 用户自己填过什么（联系方式以外的栏有值）。没有就不必存草稿。
  bool touched(RepairForm form) => form.body.any(filled);

  /// 存草稿用：联系方式不存，下次打开时照当时的个人信息重新预填（换了身份就不会
  /// 带着上一个人的手机号）。
  RepairValues withoutContacts(RepairForm form) => RepairValues(
        text: {
          for (final e in text.entries)
            if (!form.contacts.any((f) => f.name == e.key)) e.key: e.value,
        },
        photos: {...photos},
      );

  Map<String, Object> toJson() => {
        'text': text,
        'photos': {
          for (final e in photos.entries) e.key: [for (final p in e.value) p.toJson()],
        },
      };

  factory RepairValues.fromJson(Map<String, dynamic> json) => RepairValues(
        text: {
          for (final e in (json['text'] as Map? ?? const {}).entries) '${e.key}': '${e.value}',
        },
        photos: {
          for (final e in (json['photos'] as Map? ?? const {}).entries)
            '${e.key}': [for (final p in e.value as List) RepairPhoto.fromJson(p as Map<String, dynamic>)],
        },
      );
}

/// 还没填的必填栏，按表单里的顺序。联系方式也在内（网页同样要求必填的手机号）。
List<RepairField> missingFields(RepairForm form, RepairValues values) => [
      for (final f in form.fields)
        if (f.type != RepairFieldType.identity && f.required && !values.filled(f)) f,
    ];

/// 提交的请求体，照网页 `onFinish`：
///
/// ```
/// {bizData: {提交键: 值}, nextFlow: [{nextSequenceFlowId, assignees: [{type, code, name}]}]}
/// ```
///
/// `bizData` 里没填的栏不带（网页的表单值里没有它们）；照片是服务端文件名的数组；
/// 网页的 `presetApprovers` 为空时不带，这里也不带。
Map<String, Object> startBody({
  required RepairForm form,
  required RepairValues values,
  required RepairIdentity identity,
  required RepairRoute route,
}) {
  final missing = missingFields(form, values);
  if (missing.isNotEmpty) {
    throw ArgumentError('还有必填栏没填：${missing.map((f) => f.name).join(', ')}');
  }
  final data = <String, Object>{};
  for (final f in form.fields) {
    switch (f.type) {
      case RepairFieldType.identity:
        data[f.name] = identity.valueOf(f)!;
      case RepairFieldType.files:
        final photos = values.photosOf(f);
        if (photos.isNotEmpty) data[f.name] = [for (final p in photos) p.stored];
      case RepairFieldType.choice:
        final v = values.textOf(f);
        if (v.isEmpty) break;
        if (!f.options.any((o) => o.value == v)) {
          throw ArgumentError('${f.name} 的值「$v」不在选项里');
        }
        data[f.name] = v;
      case RepairFieldType.contact ||
            RepairFieldType.text ||
            RepairFieldType.longText ||
            RepairFieldType.dateTime:
        final v = values.textOf(f).trim();
        if (v.isNotEmpty) data[f.name] = v;
    }
  }
  return {
    'bizData': data,
    'nextFlow': [
      {
        'nextSequenceFlowId': route.flowId,
        'assignees': [for (final a in route.assignees) a.toJson()],
      },
    ],
  };
}

/// 日期时间栏的值，照 [RepairField.dateTimeFormat]。
String formatRepairTime(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// 读回 [formatRepairTime] 写的值。
DateTime? parseRepairTime(String text) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$').firstMatch(text.trim());
  if (m == null) return null;
  return DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!));
}

// ---------------------------------------------------------------------------
// 我的报修
// ---------------------------------------------------------------------------

/// 一张报修单处在哪一步。
enum RepairState {
  /// 办理中：已提交，在受理环节。
  processing,

  /// 已办结。
  done,

  /// 退回本人修改，或被驳回。
  returned,

  /// 已取消（本人撤回或取消申请）。
  canceled;

  /// `my/apply` 行里的 `state`。取值表抄自网页「我申请的」页的状态文字表。
  static RepairState parse(String state) => switch (state) {
        'processing' || 'running' || 'todo' || 'pending' || 'undo' => processing,
        'approved' || 'done' || 'passed' || 'completed' => done,
        'modify' || 'rejected' || 'reject' => returned,
        'canceled' || 'cancelled' => canceled,
        _ => throw FormatException('不认识的申请状态：$state'),
      };
}

/// 表单中心的时刻：`2026-09-16T11:18:57.386000` 是不带时区的 UTC（同一单的流程
/// 记录里写的是 `19:18:57+0800`）；流程记录本身带 `+0800`。
DateTime parseEasyformTime(String text) {
  final t = text.trim();
  final zoned = RegExp(r'([+-])(\d{2}):?(\d{2})$').firstMatch(t);
  if (zoned != null) {
    final base = DateTime.parse('${t.substring(0, zoned.start)}Z');
    final sign = zoned[1] == '-' ? -1 : 1;
    final offset = Duration(hours: int.parse(zoned[2]!), minutes: int.parse(zoned[3]!));
    return base.subtract(offset * sign).toLocal();
  }
  if (t.endsWith('Z')) return DateTime.parse(t).toLocal();
  return DateTime.parse('${t}Z').toLocal();
}

/// 「我的报修」里的一单。办结与否由 [Watched] 盯着，有了结果就发通知。
class RepairTicket implements Watched {
  const RepairTicket({
    required this.kind,
    required this.entityId,
    required this.processId,
    required this.formNo,
    required this.state,
    required this.created,
    required this.webUrl,
    this.toModify = false,
  });

  final RepairKind kind;

  /// 表单数据的号，取填写内容用（`get/<表号>/<entityId>`）。
  final String entityId;

  /// 流程实例号，取进度用（`queryHistory/<表号>/<processInstId>`）。
  final String processId;
  final String formNo;
  final RepairState state;
  final DateTime created;

  /// 退回给本人改了再交。驳回的也归 [RepairState.returned]，那是办完了，这一项为 false。
  final bool toModify;

  /// 这一单在网页上的查看页。
  final Uri webUrl;

  @override
  String get watchKey => processId;

  @override
  String get watchContent => state.name;

  // 当作 provider 的键用：同一单、同一状态就是同一个。
  @override
  bool operator ==(Object other) =>
      other is RepairTicket && other.processId == processId && other.state == state;

  @override
  int get hashCode => Object.hash(processId, state);

  /// 一行 `my/apply` 的记录；不是这三张表的给 null。
  static RepairTicket? fromRow(Map<String, dynamic> row) {
    final form = row['activityId'];
    final kind = form is int ? RepairKind.ofFormId(form) : null;
    if (kind == null) return null;
    String text(String key) {
      final v = row[key];
      if (v is! String || v.isEmpty) throw FormatException('申请记录缺 $key');
      return v;
    }

    return RepairTicket(
      kind: kind,
      entityId: text('entityId'),
      processId: text('processInstId'),
      formNo: '${row['formNo'] ?? ''}',
      state: RepairState.parse(text('state')),
      toModify: row['state'] == 'modify',
      created: parseEasyformTime(text('createTime')),
      // 网页「查看」的地址：processTraceUrl、doneUrl、url 依次取，都没有就照网页自己
      // 拼（表单页带上流程号）。
      webUrl: switch ([row['processTraceUrl'], row['doneUrl'], row['url']]
          .whereType<String>()
          .where((u) => u.isNotEmpty)
          .firstOrNull) {
        final String url => Uri.parse(url),
        null => kind.webUrl.replace(queryParameters: {'processInstId': text('processInstId'), 'm': 'm'}),
      },
    );
  }
}

/// 解析 `my/apply` 的 data，只留这三张表的。
List<RepairTicket> parseTickets(Object? data) {
  if (data is! List) throw FormatException('申请记录不是列表：${data.runtimeType}');
  return [
    for (final row in data)
      ?RepairTicket.fromRow(_object(row, '申请记录')),
  ];
}

/// 进度里的一步。
class RepairStep {
  const RepairStep({this.time, this.handler = '', this.comment = ''});

  final DateTime? time;
  final String handler;
  final String comment;
}

/// 一单的详情：进度三步与填写的内容。
class RepairDetail {
  const RepairDetail({
    required this.ticket,
    required this.form,
    required this.submitted,
    required this.accepted,
    required this.finished,
    required this.values,
    required this.photos,
  });

  final RepairTicket ticket;
  final RepairForm form;

  /// 提交：填写环节办完的时刻。
  final RepairStep submitted;

  /// 受理：受理环节开始的时刻。受理人要等它办完才知道，在 [finished] 里。
  final RepairStep accepted;

  /// 办结：受理环节办完的时刻、受理人与学校的回复。没办完时为 null。
  final RepairStep? finished;

  /// 填写的内容：栏 → 文字。
  final Map<String, String> values;

  /// 照片栏 → 服务端文件名。
  final Map<String, List<String>> photos;

  /// 一单的称呼：所选的类型，有地点栏时再接上地点（「无线网络 · 知行1号楼 532」）。
  /// 没选类型的（不该有）给 null，由界面用表名。
  String? get headline {
    final choice = form.body.where((f) => f.type == RepairFieldType.choice).firstOrNull;
    final type = choice == null ? null : values[choice.name];
    if (type == null) return null;
    final place = form.body.where(isPlaceField).firstOrNull;
    final where = place == null ? null : values[place.name];
    return where == null ? type : '$type · $where';
  }

  /// [record] 是 `get/<表号>/<entityId>` 的 data，[history] 是 `queryHistory` 的 data。
  factory RepairDetail.parse({
    required RepairTicket ticket,
    required RepairForm form,
    required Map<String, dynamic> record,
    required List<dynamic> history,
  }) {
    final steps = [for (final h in history) _object(h, '流程记录')];
    Map<String, dynamic>? find(bool Function(Map<String, dynamic>) test) =>
        steps.where(test).firstOrNull;

    DateTime? time(Map<String, dynamic>? step, String key) => switch (step?[key]) {
          final String s when s.isNotEmpty => parseEasyformTime(s),
          _ => null,
        };

    final creator = find((s) => s['activityId'] == 'creator');
    if (creator == null) throw const FormatException('流程记录里没有填写环节');
    // 受理环节：填写环节之后的那个人工环节。记录不按时间排，按环节类型找。
    final service = find((s) => s['activityType'] == 'userTask' && s['activityId'] != 'creator');

    final handlerName = switch (service?['handler']) {
      // 处理人是一段 JSON 字符串：`{"code": …, "name": …}`。
      final String s when s.isNotEmpty => '${_object(jsonDecode(s), '处理人')['name'] ?? ''}',
      final Map<String, dynamic> m => '${m['name'] ?? ''}',
      _ => '',
    };
    final ended = service != null && time(service, 'endTime') != null;

    final values = <String, String>{};
    final photos = <String, List<String>>{};
    for (final f in form.body) {
      final v = record[f.name];
      if (v == null) continue;
      if (f.type == RepairFieldType.files) {
        if (v is! List) throw FormatException('${f.name} 的照片不是列表：${v.runtimeType}');
        photos[f.name] = [for (final name in v) '$name'];
      } else {
        final text = '$v'.trim();
        if (text.isNotEmpty) values[f.name] = text;
      }
    }

    return RepairDetail(
      ticket: ticket,
      form: form,
      submitted: RepairStep(time: time(creator, 'endTime') ?? ticket.created),
      accepted: RepairStep(time: time(service, 'startTime')),
      finished: ended
          ? RepairStep(
              time: time(service, 'endTime'),
              handler: handlerName,
              comment: '${service['comment'] ?? ''}'.trim(),
            )
          : null,
      values: values,
      photos: photos,
    );
  }
}

/// 这一栏填的是地点：单行文本、名字里有「地点」。地点建议只挂在这样的栏上。
bool isPlaceField(RepairField field) =>
    field.type == RepairFieldType.text && field.label.contains('地点');
