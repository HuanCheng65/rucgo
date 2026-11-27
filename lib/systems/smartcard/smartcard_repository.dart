import 'package:dio/dio.dart';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../../net/http_client.dart';
import '../json.dart';
import 'datajson.dart';
import 'smartcard.dart';

/// 虚拟校园卡的数据接口。
///
/// 每个请求的业务字段都要装进 [Datajson] 的壳，回包也要拆壳。各接口带哪些字段照
/// 抄网页：有的要 `openid`（首页、账单、付款码），有的只认会话，多带的无害。
///
/// 写操作（申请用水码、绑定宿舍、缴费、扫码支付）不在这里，要等第一次当着用户的
/// 面实发、看清回包之后再接。
class SmartcardRepository {
  SmartcardRepository(this._sessions, [Datajson? codec])
      : _codec = codec ?? Datajson();

  final SessionManager _sessions;
  final Datajson _codec;

  static final _base = Uri.parse('https://smartcard.ruc.edu.cn');

  /// 宿舍电费在校园卡系统里的厂商代码，网页写死。
  static const _electricityVendor = 'E002';

  /// 进入系统时取下的身份。几张卡片同时取数时只走一遍入口链。
  Future<SmartcardLanding>? _landing;

  Future<CardAccount> account() async {
    final body = await _get('/home/openHomePageApp',
        (id) => {'openid': id.openid, 'usertype': id.userType});
    final data = body['data'];
    if (data is! Map<String, dynamic>) {
      throw FormatException('首页的 data 是 ${data.runtimeType}，不是对象');
    }
    return CardAccount.fromJson(data);
  }

  /// [from] 到 [to] 两天之间（含）的流水。网页把区间限在 6 个月以内。
  Future<List<Trade>> trades({
    required DateTime from,
    required DateTime to,
    TradeKind kind = TradeKind.all,
  }) async =>
      parseTrades(await _get('/selftrade/queryCardSelfTradeList', (id) => {
            'beginDate': _ymd(from),
            'endDate': _ymd(to),
            'tradeType': kind.code,
            'openid': id.openid,
          }));

  Future<BillMonths> billMonths() async =>
      BillMonths.fromJson(await _post('/bill/openMyBill', (_) => {}));

  /// [month] 形如 `2026-11`。
  Future<MonthlyBill> monthlyBill(String month) async =>
      MonthlyBill.fromJson(await _post('/bill/queryUserMonthlybill', (id) => {
            'startdate': month,
            'enddate': month,
            'openid': id.openid,
          }));

  /// [months] 按时间先后排，取 [BillMonths.months] 即可。
  Future<List<MonthlyTotal>> monthlyTotals(List<String> months) async =>
      parseHalfYear(
          await _post('/bill/queryUserMonthlybillHalfOfYear', (id) => {
                'startdate': months.first,
                'enddate': months.last,
                'dateArray': months,
                'openid': id.openid,
              }));

  /// [today] 当天申请过的用水码；没申请过返回 null。
  Future<WaterCode?> waterCode(DateTime today) async =>
      waterCodeOn(
          await _post('/bathroom/getOrderList', (id) => {
                'revokestatus': '1,4',
                'verificationtype': '6',
                'openid': id.openid,
              }),
          today);

  /// 取一张新的付款码。网页每 30 秒取一次。
  Future<PayCode> payCode() async => PayCode.fromJson(
      await _post('/offlineCode/openVirtualcard', (id) => {'openid': id.openid}));

  Future<List<DormBuilding>> buildings() async =>
      parseBuildings(await _get('/channel/queryBuildingList',
          (id) => {'factorycode': _electricityVendor, 'openid': id.openid}));

  Future<List<String>> floors(DormBuilding building) async =>
      parseFloors(await _get('/channel/queryFloorList', (id) => {
            'buildingid': building.group,
            'buildingname': building.name,
            'factorycode': _electricityVendor,
            'openid': id.openid,
          }));

  Future<List<DormRoom>> rooms(DormBuilding building, String floor) async =>
      parseRooms(await _get('/channel/queryRoomList', (id) => {
            'buildingid': building.group,
            'buildingname': building.name,
            'floorid': floor,
            'factorycode': _electricityVendor,
            'openid': id.openid,
          }));

  /// 不绑定也查得到：实测对未绑定的账号照样返回。
  Future<Electricity> electricity(DormBuilding building, DormRoom room) async =>
      Electricity.fromJson(await _get('/channel/querySydl', (id) => {
            'buildingid': building.group,
            'roomno': room.id,
            'factorycode': _electricityVendor,
            'openid': id.openid,
          }));

  Future<Map<String, dynamic>> _get(
    String path,
    Map<String, Object?> Function(SmartcardLanding) fields,
  ) =>
      _call((id) => _sessions.get(
            smartcardSystem,
            _base.replace(path: path, queryParameters: {
              'datajson': _codec.encode({...fields(id), 'orgid': '2'}),
            }),
          ));

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, Object?> Function(SmartcardLanding) fields,
  ) =>
      _call((id) => _sessions.post(
            smartcardSystem,
            _base.replace(path: path),
            {'datajson': _codec.encode({...fields(id), 'orgid': '2'})},
          ));

  /// 发请求，拆壳，拆信封。
  ///
  /// 会话会过期，而 CAS 的登录态往往还在。接口回 401／403 时先重走一遍入口链换个
  /// 新会话、再发一次；入口链停在 CAS 登录页才是真的要用户登录，那时
  /// [SessionManager.land] 照常抛 [SessionExpired]。
  Future<Map<String, dynamic>> _call(
    Future<Response<dynamic>> Function(SmartcardLanding) send,
  ) async {
    // 进不去系统（CAS 要登录）在这里直接抛出，不进下面的重试。
    final first = await _enter();
    try {
      return _open(await send(first));
    } on SessionExpired {
      _landing = null;
    }

    final landing = await _enter();
    try {
      return _open(await send(landing));
    } on SessionExpired catch (e) {
      // 入口链刚走通，接口却还说没会话。再请用户登录也无济于事，问题不在登录。
      throw StateError('刚走完校园卡入口链，接口仍回 HTTP '
          '${e.response?.statusCode}：${e.url.path}');
    }
  }

  Future<SmartcardLanding> _enter() => _landing ??= () async {
        try {
          return SmartcardLanding.fromTerminal(
              await _sessions.land(smartcardSystem, smartcardEntry));
        } catch (_) {
          // 失败的结果不能留在缓存里，否则之后每次取数都直接拿到这次的错。
          _landing = null;
          rethrow;
        }
      }();

  static Map<String, dynamic> _open(Response<dynamic> response) {
    final body = asJsonObject(response.data);
    final datajson = body['datajson'];
    if (datajson is! String) {
      throw FormatException('校园卡回包没有 datajson：${describeJsonShape(body)}');
    }
    final inner = Datajson.decode(datajson);
    if (inner is! Map<String, dynamic>) {
      throw FormatException('datajson 里不是对象：${inner.runtimeType}');
    }
    return openEnvelope(inner);
  }

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
