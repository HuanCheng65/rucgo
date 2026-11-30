import 'dart:io';

import 'package:dio/dio.dart';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../downloads.dart';
import '../json.dart';
import 'repair.dart';

/// 表单中心 easyform3 的接口，前缀 `https://my.ruc.edu.cn/easyform3/api`。Cookie 会话，
/// 见 [easyformSystem]。
///
/// **每件事之前先探一次会话。**未登录时接口 302 去 CAS，回来那一跳（`commoncallback`）
/// 只认路径；带查询串的接口（`my/apply?state=…`）走完一遍链条，查询串会不会丢没有
/// 核实过，丢了就是一份「没有记录」的空列表。先用不带查询串的探针把会话换好，后面
/// 的请求就不会再走那条链。
class RepairRepository {
  RepairRepository(this._sessions, this._downloads);

  final SessionManager _sessions;
  final Downloads _downloads;

  static const _base = 'https://my.ruc.edu.cn/easyform3/api';

  static Uri _url(String path, [Map<String, String> query = const {}]) =>
      Uri.parse('$_base$path').replace(queryParameters: query.isEmpty ? null : query);

  Future<void> _ready() => _sessions.probe(easyformSystem);

  Future<Object?> _get(String path, [Map<String, String> query = const {}]) async {
    final response = await _sessions.get(easyformSystem, _url(path, query));
    return unwrapEasyform(asJsonObject(response.data));
  }

  Future<Object?> _post(String path, Object body) async {
    final response = await _sessions.post(easyformSystem, _url(path), body);
    return unwrapEasyform(asJsonObject(response.data));
  }

  /// 一张表的定义。表里有不认识的控件时抛 [UnsupportedRepairForm]。
  Future<RepairForm> form(RepairKind kind) async {
    await _ready();
    final response = await _sessions.get(easyformSystem, kind.webUrl);
    final html = response.data;
    if (html is! String) throw FormatException('表单页不是网页：${html.runtimeType}');
    final form = RepairForm.fromPage(html);
    if (form.id != kind.formId) throw FormatException('要的是 ${kind.formId}，回的是 ${form.id}');
    return form;
  }

  /// 本人的学工号、姓名与联系方式。
  Future<RepairIdentity> identity() async {
    await _ready();
    return RepairIdentity.fromJson(_object(await _get('/user/userInfo'), '个人信息'));
  }

  /// 提交时的去向与受理人。
  Future<RepairRoute> route(RepairKind kind) async {
    await _ready();
    final context = _object(await _get('/activityRuntime/queryContext/${kind.formId}'), '流程上下文');
    final people = await _get('/activityRuntime/queryProcessParticipants/${kind.formId}');
    if (people is! List) throw FormatException('参与人不是列表：${people.runtimeType}');
    return RepairRoute.parse(context, people);
  }

  /// 本人在这三张表上的报修单，新的在前。办理中与已办结两页都取，每页取完。
  Future<List<RepairTicket>> tickets() async {
    await _ready();
    final all = <RepairTicket>[];
    for (final state in const ['processing', 'approved']) {
      const size = 50;
      // 总数只有第一页回得对：第二页起 total 是 0（2026-11-30 实测）。按第一页的总数
      // 取够为止，碰到空页也停。
      int? total;
      var seen = 0;
      for (var page = 1;; page++) {
        final response = await _sessions.get(
          easyformSystem,
          _url('/activityRuntime/my/apply', {'state': state, 'page': '$page', 'page_size': '$size'}),
        );
        final body = asJsonObject(response.data);
        final data = unwrapEasyform(body);
        if (data is! List) throw FormatException('申请记录不是列表：${data.runtimeType}');
        if (page == 1) {
          final t = body['total'];
          if (t is! int) throw FormatException('申请记录没有总数：$t');
          total = t;
        }
        all.addAll(parseTickets(data));
        seen += data.length;
        if (data.isEmpty || seen >= total!) break;
      }
    }
    // 两页之间不会重，按流程号去重只为防服务端换了归类。
    final unique = {for (final t in all) t.processId: t};
    return unique.values.toList()..sort((a, b) => b.created.compareTo(a.created));
  }

  /// 一单的进度与填写的内容。
  Future<RepairDetail> detail(RepairTicket ticket, RepairForm form) async {
    await _ready();
    final id = ticket.kind.formId;
    final record = _object(await _post('/activityRuntime/get/$id/${ticket.entityId}', const <String, Object>{}), '表单数据');
    final history = await _get('/activityRuntime/queryHistory/$id/${ticket.processId}');
    if (history is! List) throw FormatException('流程记录不是列表：${history.runtimeType}');
    return RepairDetail.parse(ticket: ticket, form: form, record: record, history: history);
  }

  /// 上传一张照片，返回服务端存下的文件名。照网页：多部分表单，文件在 `file` 字段；
  /// 回的 data 是「原文件名 → 存下的文件名」。
  Future<String> upload(String path, String name) async {
    await _ready();
    final response = await _sessions.postMultipart(
      easyformSystem,
      _url('/files/upload'),
      () => FormData.fromMap({
        // 照网页带上图片的类型；dio 默认是 application/octet-stream。
        'file': MultipartFile.fromFileSync(path, filename: name, contentType: _imageType(name)),
      }),
    );
    final data = _object(unwrapEasyform(asJsonObject(response.data)), '上传结果');
    if (data.length != 1) throw FormatException('上传结果应当只有一项，有 ${data.length} 项');
    final stored = data.values.single;
    if (stored is! String || stored.isEmpty) throw FormatException('上传结果没有文件名：$stored');
    return stored;
  }

  /// 提交。请求体见 [startBody]。学校拒绝时抛 [RepairRejected]，带着它的原话。
  ///
  /// 成败只看 `code`，与网页一样：成功时回的 `result` 没见过，按它的形状去解析，可能
  /// 把已经提交成功的报成失败，用户再交一次就成了两单。
  Future<void> submit(RepairKind kind, Map<String, Object> body) async {
    await _ready();
    final response = await _sessions.post(easyformSystem, _url('/activityRuntime/start/${kind.formId}'), body);
    checkEasyformCode(asJsonObject(response.data));
  }

  /// 一张照片的本地文件（下载过就直接用）。
  Future<File> photo(String stored) async {
    await _ready();
    return _downloads.fetch(_url('/files/download', {'file_id': stored}), name: 'repair-$stored');
  }

  static DioMediaType? _imageType(String name) {
    final dot = name.lastIndexOf('.');
    return switch (dot < 0 ? '' : name.substring(dot + 1).toLowerCase()) {
      'jpg' || 'jpeg' => DioMediaType('image', 'jpeg'),
      'png' => DioMediaType('image', 'png'),
      'gif' => DioMediaType('image', 'gif'),
      _ => null,
    };
  }

  static Map<String, dynamic> _object(Object? value, String what) => switch (value) {
        final Map<String, dynamic> map => map,
        _ => throw FormatException('$what 不是对象：${value.runtimeType}'),
      };
}
