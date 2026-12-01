import 'dart:convert';

import 'package:dio/dio.dart';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import '../reserve/reserve.dart';
import 'engine.dart';
import 'form.dart';
import 'hall.dart';

/// 网上办事大厅办事流程的数据接口。
///
/// 地址都是 2026-11-28 照网页自己的请求记下的。各接口的分页参数与返回形状**互不
/// 相同**（`page_size` 对 `pagesize`，`d.list` 对 `d.data`），逐个写，不共用。
class HallRepository {
  HallRepository(this._sessions);

  final SessionManager _sessions;

  static final _base = Uri.parse('https://service.ruc.edu.cn/');

  Future<Object?> _get(String path, [Map<String, String>? query]) async {
    final response = await _sessions.get(
      serviceHallSystem,
      _base.resolve(path).replace(queryParameters: query),
    );
    return parseReserveEnvelope(asJsonObject(response.data));
  }

  Map<String, dynamic> _object(Object? data, String what) =>
      data is Map<String, dynamic>
          ? data
          : throw FormatException('$what 的 d 是 ${data.runtimeType}，不是对象');

  List<dynamic> _list(Map<String, dynamic> data, String key, String what) {
    final rows = data[key];
    return rows is List
        ? rows
        : throw FormatException('$what 的 $key 是 ${rows.runtimeType}，不是数组');
  }

  /// 未读消息与待办的条数。
  Future<HallCounts> counts() async {
    final data = _object(await _get('site/user/get-unread-data'), '计数');
    // 键名 `messagge` 是服务端的拼写，照抄。
    return HallCounts(
      unreadMessages: data['messagge'] as int,
      todo: data['my_todo'] as int,
    );
  }

  /// 当前身份能办的事项。
  ///
  /// **先确认会话再取目录。**目录接口在 `/api/` 下，未登录时不跳转、不报错，照样
  /// 回 `e=0` 和一份五项的公共目录（登录后是八十三项）。直接取它，会话过期时就会
  /// 静默地给出一份残缺的目录。所以先问一个 `/site/` 下的接口：会话失效时它走
  /// CAS 重定向链，由 [SessionManager] 抛出 SessionExpired；没有会话时它顺带把
  /// 会话建起来。
  Future<List<HallMatter>> matters() async {
    await counts();
    final data = _object(await _get('api/apps/list'), '事项目录');
    return [
      for (final row in _list(data, 'list', '事项目录'))
        HallMatter.fromJson(row as Map<String, dynamic>),
    ];
  }

  /// 首页一栏事项的引用。预约停用的（`status` 不为 1）照目录的规矩不列。
  List<HallMatterRef> _refs(Object? rows, String what) {
    if (rows is! List) throw FormatException('$what 是 ${rows.runtimeType}，不是数组');
    return [
      for (final row in rows.cast<Map<String, dynamic>>())
        if (row['source_type'] == null)
          (reserve: false, id: row['id'] as int)
        else if (row['status'] == 1)
          (reserve: true, id: row['id'] as int),
    ];
  }

  /// 首页按人群推荐的事项（网页 `crowdapps`）：1 学生服务，2 教工服务，3 便民服务。
  Future<List<HallMatterRef>> crowd(int type) async =>
      _refs(await _get('api/home/crowd-apps', {'type': '$type'}), '人群 $type 的事项');

  /// 首页「专题服务」里的事项（网页 `homehotapps`）：各组拼起来取前十二项，与网页
  /// 一样。都是指向专题页的链接事项。
  Future<List<HallMatterRef>> topics() async {
    final groups = await _get('api/home/hot-apps', {'more': '0'});
    if (groups is! List) throw FormatException('专题服务是 ${groups.runtimeType}，不是数组');
    return [
      for (final g in groups.cast<Map<String, dynamic>>()) ..._refs(g['data'], '专题服务「${g['name']}」'),
    ].take(12).toList();
  }

  /// 各分类与其中的事项（网页大厅页的 `new-apps`；`tag_num` 照网页传 10）。
  Future<List<HallTag>> tags() async {
    final data = _object(await _get('api/home/new-apps', {'tag_num': '10'}), '分类');
    return [
      for (final t in _list(data, 'tags', '分类').cast<Map<String, dynamic>>())
        HallTag(
          id: t['id'] as int,
          name: '${t['name']}'.trim(),
          matters: _refs(t['apps'], '分类「${t['name']}」'),
        ),
    ];
  }

  /// 一个专题的说明与分组（网页 `frontSpecialList`）。
  Future<HallTopic> topic(int id) async {
    final response = await _sessions.postForm(
      serviceHallSystem,
      _base.resolve('site/app-special-topic/details'),
      {'id': '$id', 'device': 'MOBILE'},
    );
    return HallTopic.fromJson(_object(parseReserveEnvelope(asJsonObject(response.data)), '专题 $id'));
  }

  /// 我的申请，全部状态，新的在前。
  ///
  /// `status` 参数是网页上的标签页序号，不是行上的状态码：0 是「全部」。
  Future<List<HallApplication>> applications({int page = 1, int pageSize = 20}) async {
    final data = _object(
      await _get('site/process/inst-list', {
        'p': '$page',
        'page_size': '$pageSize',
        'status': '0',
      }),
      '我的申请',
    );
    return [
      for (final row in _list(data, 'list', '我的申请'))
        HallApplication.fromJson(row as Map<String, dynamic>),
    ];
  }

  /// 一条申请的处理记录，按时间先后。
  ///
  /// 第三方事项没有处理记录，问了服务端回「流程实例不存在」；调用方不该问。
  Future<List<HallLogEntry>> log(HallApplication application) async {
    if (application.thirdParty) {
      throw ArgumentError.value(application.instId, 'application', '第三方事项没有处理记录');
    }
    final data = _object(
      await _get('site/process/log', {'inst_id': '${application.instId}'}),
      '处理记录',
    );
    return [
      for (final row in _list(data, 'lists', '处理记录'))
        HallLogEntry.fromJson(row as Map<String, dynamic>),
    ];
  }

  /// 一条申请提交了的表单，按网页查看页的顺序。
  ///
  /// 显示哪几张表以流程信息（`deal-info` 的 `form`）为准：`deal-data` 的
  /// `currform` 会多列出流程里挂着、但这条申请没有用到的表（实测研讨室预约列出两张，
  /// 网页只显示其中一张）。表单定义带上 `inst_id` 取，与网页一致——旧申请可能用的是
  /// 旧版本的表。
  Future<List<FilledHallForm>> applicationForms(HallApplication application) async {
    if (application.thirdParty) {
      throw ArgumentError.value(application.instId, 'application', '第三方事项的表单不在办事大厅里');
    }
    final inst = {'inst_id': '${application.instId}'};
    final info = _object(await _get('site/process/deal-info', {...inst, 'task_id': '0'}), '流程信息');
    final deal = _object(await _get('site/form/deal-data', {...inst, 'scene': 'read'}), '表单数据');
    final auth = _object(deal['auth'], '表单权限');
    final data = _object(deal['data'], '表单数据');
    return [
      for (final f in info['form'] as List)
        await _filled((f as Map)['form_id'] as int, inst, auth, data),
    ];
  }

  Future<FilledHallForm> _filled(
      int formId, Map<String, String> inst, Map<String, dynamic> auth, Map<String, dynamic> data) async {
    final definition = _object(await _get('site/form/get-formv', {'id': '$formId', ...inst}), '表单定义');
    return FilledHallForm(
      form: parseHallForm(definition, _object(auth['$formId'], '表单 $formId 的权限')),
      values: _object(data['$formId'], '表单 $formId 的数据'),
    );
  }

  /// 发起一个表单事项要的东西。
  ///
  /// 显示哪几张表、每栏什么权限、预填什么，都由 `start-data` 按当前身份给出；表单
  /// 定义另取。
  ///
  /// 分步骤的事项，服务端记着走到了哪一步，取到的就是那一步；[back] 为真时退回
  /// 上一步再取（网页的 `prev=1`，先要 [submit] 一次 `back`）。
  Future<HallLaunch> launch(HallFormMatter matter, {bool back = false, int? reserveId}) async {
    final app = {'app_id': '${matter.id}'};
    final info = _object(await _get('site/process/start-info', app), '发起信息');
    final start = _object(await _get('site/form/start-data', {...app, if (back) 'prev': '1'}), '发起数据');
    final department = _object(info['department_data'], '发起人部门');
    final auth = _object(start['auth'], '表单权限');
    final prefill = switch (start['data']) {
      final Map<String, dynamic> map => map,
      List(isEmpty: true) => const <String, dynamic>{},
      final other => throw FormatException('发起数据的 data 是 ${other.runtimeType}'),
    };
    final steps = switch (start['steps']) {
      final List list => [for (final s in list.cast<Map<String, dynamic>>()) '${s['name']}'.trim()],
      null => const <String>[],
      final other => throw FormatException('发起数据的 steps 是 ${other.runtimeType}'),
    };
    return HallLaunch(
      appId: matter.id,
      name: matter.name,
      submitText: '${info['submit_text'] ?? ''}'.trim(),
      successText: '${info['success_text'] ?? ''}'.trim(),
      departId: department['college'] as int,
      stepNames: steps,
      reserveId: reserveId,
      step: steps.isEmpty ? 0 : start['currstep'] as int,
      entry: matter.entry,
      forms: [
        for (final id in (start['currform'] as List).cast<int>())
          HallLaunchForm(
            form: parseHallForm(
              _object(await _get('site/form/get-formv', {'id': '$id', 'bpmn_id': '${info['bpmn_id']}', 'sess_id': '0', 'report_id': '0'}), '表单定义'),
              _object(auth['$id'], '表单 $id 的权限'),
            ),
            prefill: switch (prefill['$id']) {
              final Map<String, dynamic> map => map,
              null || List(isEmpty: true) => const <String, dynamic>{},
              final other => throw FormatException('表单 $id 的预填值是 ${other.runtimeType}'),
            },
          ),
      ],
    );
  }

  /// 提交一个事项。
  ///
  /// 与网页 `postFormFirstData` 同样的请求：表单编码，`data` 是 JSON 串
  /// `{app_id, node_id, form_data, starter_depart_id}`，发起时 `node_id` 为 0。
  /// [formData] 是表单号 → 控件键 → 值，键集合见 [HallDraft.payload]。
  ///
  /// 服务端按栏拒绝（e=10049）时抛 [HallFieldErrors]；别的拒绝抛 ReserveRejected，
  /// 话原样示人。
  ///
  /// 分步骤的事项每一步都这样提交：服务端回的 `d.step` 为真表示记下了这一步、
  /// 还有下一步（网页随即重取发起数据）。[back] 为真时是退回上一步之前把这一步
  /// 存一下（网页的 `stop_rev`，不检查），之后用 [launch] 的 `back` 取上一步。
  Future<HallSubmitOutcome> submit(HallLaunch launch, Map<int, Map<String, Object?>> formData,
      {bool back = false}) async {
    final payload = {
      'app_id': launch.appId,
      'node_id': 0,
      'form_data': {for (final MapEntry(:key, :value) in formData.entries) '$key': value},
      'starter_depart_id': launch.departId,
    };
    final response = await _sessions.postForm(
      serviceHallSystem,
      _base.resolve('site/apps/launch'),
      {
        'data': jsonEncode(payload),
        'starter_depart_id': '${launch.departId}',
        // 网页 axios 把 true 编成 "true"。
        if (back) 'stop_rev': 'true',
        // 从预约进来的，网页把网址里的预约号一并提交，服务端凭它把申请与预约绑在一起。
        if (launch.reserveId case final int id) 'reserve_id': '$id',
      },
    );
    final body = asJsonObject(response.data);
    if ('${body['e']}' == '10049') {
      throw HallFieldErrors(body['d'], '${body['m'] ?? ''}'.trim());
    }
    final data = parseReserveEnvelope(body);
    // 网页 `e.d.step ? 下一步 : 办完`，照 JavaScript 的真假判断。
    final step = data is Map ? data['step'] : null;
    final more = switch (step) {
      null || false || 0 || '' => false,
      _ => true,
    };
    return more ? HallSubmitOutcome.nextStep : HallSubmitOutcome.done;
  }

  /// 人员搜索栏搜人（网页 `dUserSearch.getUsers`）。在什么范围里搜、精确还是
  /// 模糊，服务端按表单版本与控件键自己定；这里只送关键词。
  ///
  /// 返回每一行的原样（`id`、`name`、`number`、`college`，按显示方式还可能有
  /// `email`、`mobile`），选中后要从中取字段存值，见 [personValue]。
  Future<List<Map<String, dynamic>>> searchPeople(HallLaunch launch, HallForm form, String key, String keyword) async {
    final response = await _sessions.postForm(
      serviceHallSystem,
      _base.resolve('site/user/form-search-user'),
      {
        'param': jsonEncode({
          'keyword': keyword,
          'form_version_id': form.formVersionId,
          'component': key,
          'default': {'type': '', 'value': ''},
        }),
        'starter_depart_id': '${launch.departId}',
      },
    );
    final data = reserveObject(asJsonObject(response.data));
    return switch (data['data']) {
      final List rows => rows.cast<Map<String, dynamic>>(),
      null => const [],
      final other => throw FormatException('人员搜索的 data 是 ${other.runtimeType}'),
    };
  }

  /// 地区栏的省市区（网页 `dRegion` 加载时取的 `region`，即
  /// `/api/dictionary/province`）。
  Future<List<RegionNode>> regions() async {
    final data = await _get('api/dictionary/province');
    if (data is! List) throw FormatException('省市区是 ${data.runtimeType}');
    return [for (final p in data) RegionNode.fromJson((p as Map).cast<String, dynamic>())];
  }

  /// 国家栏的国家（网页 `searchCountry`，即 `/api/country/search`），每项 `{id, name}`，
  /// 选中后原样存进值里。
  Future<List<Map<String, dynamic>>> countries() async {
    final data = await _get('api/country/search');
    if (data is! List) throw FormatException('国家列表是 ${data.runtimeType}');
    return data.cast<Map<String, dynamic>>();
  }

  /// 取一个数据源（`/site/data-source/detail`），返回接口的整个返回体 `{e, m, d}`
  /// ——`e` 为 -1（没有数据）、-2（提示）也是正常结果，由规则引擎照网页处理。
  ///
  /// 请求是引擎算好的参数，编成网页那样的嵌套表单字段；另带发起人部门，与网页
  /// `$appFetch` 合进去的一样。
  Future<Map<String, Object?>> dataSource(DataSourceRequest request, HallLaunch launch) async {
    final response = await _sessions.postForm(
      serviceHallSystem,
      _base.resolve('site/data-source/detail'),
      {...request.formFields(), 'starter_depart_id': '${launch.departId}'},
    );
    final body = asJsonObject(response.data);
    if (body['e'] == null) throw FormatException('数据源返回没有 e：${body.keys}');
    return body;
  }

  /// 上传一张图片，返回图片栏里要存的那一项：下载地址。
  ///
  /// 照网页 `dXImage.uploadImage`：与附件同一个接口，`category` 是 `image`、不带
  /// `inst_id`；文件也放在 `upfile`；存的是 `auth-download?file_id=` 的地址字符串，
  /// 不是附件那样的对象。（源码读出，还没实际传过。）
  Future<String> uploadImage(String path, String name) async {
    final response = await _sessions.postMultipart(
      serviceHallSystem,
      _base.resolve('site/attach/auth-upload').replace(queryParameters: {'category': 'image'}),
      () => FormData.fromMap({'upfile': MultipartFile.fromFileSync(path, filename: name)}),
    );
    final body = asJsonObject(response.data);
    if (body['state'] != 'SUCCESS') {
      throw ReserveRejected(message: '${body['state'] ?? ''}'.trim(), code: 'upload');
    }
    final id = body['id'] as int;
    return _base.resolve('site/attach/auth-download').replace(queryParameters: {'file_id': '$id'}).toString();
  }

  /// 上传一个附件，返回附件栏里要存的那一项 `{name, url, id}`。
  ///
  /// 与网页 `dFile.uploadFile` 相同：文件放在 `upfile` 字段，发起时 `inst_id` 为 0；
  /// 成功时 `state` 为 `SUCCESS`，返回体的类型标的是 text/html，内容却是 JSON。
  /// 2026-11-28 用一个测试文件实测过一次。
  Future<Map<String, Object>> uploadAttachment(String path, String name) async {
    final response = await _sessions.postMultipart(
      serviceHallSystem,
      _base.resolve('site/attach/auth-upload').replace(queryParameters: {'category': 'all', 'inst_id': '0'}),
      () => FormData.fromMap({'upfile': MultipartFile.fromFileSync(path, filename: name)}),
    );
    final body = asJsonObject(response.data);
    if (body['state'] != 'SUCCESS') {
      throw ReserveRejected(message: '${body['state'] ?? ''}'.trim(), code: 'upload');
    }
    final id = body['id'] as int;
    return {
      'name': '${body['original'] ?? name}',
      'url': _base.resolve('site/attach/auth-download').replace(queryParameters: {'file_id': '$id'}).toString(),
      'id': id,
    };
  }

  /// 一页通知消息，新的在前。
  ///
  /// 只要未读时带 `isread=0`；要全部时**不带这个参数**——带一个空的 `isread=`，
  /// 服务端回 HTTP 500。
  Future<HallMessagePage> messages({
    int page = 1,
    int pageSize = 20,
    bool unreadOnly = false,
  }) async {
    final data = _object(
      await _get('site/message/lists', {
        'p': '$page',
        'pagesize': '$pageSize',
        if (unreadOnly) 'isread': '0',
      }),
      '通知消息',
    );
    return HallMessagePage(
      messages: [
        for (final row in _list(data, 'data', '通知消息'))
          HallMessage.fromJson(row as Map<String, dynamic>),
      ],
      total: data['count'] as int,
    );
  }

  /// 把一条消息标为已读。
  ///
  /// 网页发的是表单编码的 `id=…`。服务端把 `id=0` 理解为「全部标为已读」，
  /// [HallMessage] 解析时已拒绝 0，这里再守一道：标错一条无所谓，一下清空全部
  /// 未读就找不回来了。
  Future<void> markRead(HallMessage message) async {
    if (message.id == 0) throw ArgumentError.value(0, 'message.id', '0 会把全部消息标为已读');
    final response = await _sessions.postForm(
      serviceHallSystem,
      _base.resolve('site/message/read'),
      {'id': '${message.id}'},
    );
    parseReserveEnvelope(asJsonObject(response.data));
  }

  /// 撤回一条还在审批中的申请。网页「我的申请」里行上 `allow_revoke` 为 1 时给「撤销申请」，
  /// 按下发 `$appFetch({method:'post', url:'revokeMatter', data:{inst_id}})`（从网页脚本读出，
  /// 2026-12-02），短名对应的地址是 `site/activiti/revoke`（2026-11-28 桩住 XHR 解出）。
  /// 没有在真实账号上撤回过。
  Future<void> revoke(int instId) async {
    final response = await _sessions.postForm(
      serviceHallSystem,
      _base.resolve('site/activiti/revoke'),
      {'inst_id': '$instId'},
    );
    parseReserveEnvelope(asJsonObject(response.data));
  }
}
