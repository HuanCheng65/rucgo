import 'dart:io';

import 'package:dio/dio.dart';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../../net/http_client.dart';
import '../json.dart';
import 'datajson.dart';
import 'exchange_log.dart';
import 'smartcard.dart';

/// 虚拟校园卡的数据接口。
///
/// 每个请求的业务字段都要装进 [Datajson] 的壳，回包也要拆壳。各接口带哪些字段照
/// 抄网页：有的要 `openid`（首页、账单、付款码），有的只认会话，多带的无害。
///
/// 写操作有申请用水码、绑定宿舍、扫一扫、缴电费与网费。扫一扫与付款码轮询的回包
/// 还没完整见过，收发都记进 [ExchangeLog]，等真用过一次再按实际形状收紧。
class SmartcardRepository {
  SmartcardRepository(this._sessions, this.log, this._photos, [Datajson? codec])
      : _codec = codec ?? Datajson();

  final SessionManager _sessions;
  final Datajson _codec;

  /// 卡面照片存放的目录。只放这一种文件，换身份、退出时整个清掉。
  final Directory _photos;

  /// 扫一扫与付款码轮询的收发记录。
  final ExchangeLog log;

  static final _base = Uri.parse('https://smartcard.ruc.edu.cn');

  /// 宿舍电费在校园卡系统里的厂商代码，网页写死。
  static const _electricityVendor = 'E002';

  /// 网费在校园卡系统里的厂商代码，网页写死。
  static const _netVendor = 'N001';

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

  /// 申请 [today] 的用水码，返回申请到的码。
  ///
  /// 请求照抄网页的「一键预约」：浴室代码 `115` 是前端写死的「用水码预约」虚拟
  /// 浴室，时段固定全天。**回包的形状是从前端代码读出来的，没有实发过**——成功是
  /// `resultData.result == "000000"`，码在 `resultData.data.verificationcode`，空了
  /// 再看 `verificationcodestr`。对不上就抛，不猜。
  Future<String> applyWaterCode(DateTime today) async {
    final body = await _post('/bathroom/orderBathroom', (id) => {
          'orderdate': _ymd(today),
          'verificationtype': '1',
          'limitType': '2',
          'bathroomcode': '115',
          'orderbegintime': '00:00',
          'orderendtime': '23:59',
          'openid': id.openid,
        });
    final result = body['resultData'];
    if (result is! Map<String, dynamic>) {
      throw FormatException('申请用水码的回包：${describeJsonShape(body)}');
    }
    if (result['result'] != '000000') {
      throw SmartcardRefused('${result['message'] ?? result['result']}');
    }
    final data = result['data'];
    if (data is! Map) {
      throw FormatException('申请用水码成功但 data 是：${describeJsonShape(result)}');
    }
    for (final key in ['verificationcode', 'verificationcodestr']) {
      final code = '${data[key] ?? ''}';
      if (RegExp(r'^\d{6}$').hasMatch(code)) return code;
    }
    throw FormatException('申请用水码成功但没有六位码：${describeJsonShape(data)}');
  }

  /// 卡面上的照片，没有登记照片时返回 null。
  ///
  /// 照网页的做法：先问 `userImageIsexists` 有没有，有再下载
  /// `/repair/showImage?filename=<学工号>.jpg`（只认会话）。下过一次就存在本机，
  /// 之后出示卡面不再联网——门口未必有信号。文件按学工号命名，换了身份不会拿错。
  Future<File?> photo(String serial) async {
    final file = File('${_photos.path}/$serial.jpg');
    if (await file.exists()) return file;

    final body = await _call(
      (id) => _sessions.get(
        smartcardSystem,
        _base.replace(path: '/home/userImageIsexists', queryParameters: {
          'datajson': _codec.encode({'idserial': serial, 'orgid': '2'}),
        }),
      ),
      // 这个接口的回包没有信封，就是 `{photoIsOrNot: true}`。实测 2026-11-28。
      envelope: false,
    );
    final exists = body['photoIsOrNot'];
    if (exists is! bool) {
      throw FormatException('查照片的回包：${describeJsonShape(body)}');
    }
    if (!exists) return null;

    await _photos.create(recursive: true);
    // 先下到临时文件：下载半途失败时，不能留下一个之后会被当成照片的残片。
    final partial = File('${file.path}.part');
    await _sessions.http.download(
        _base.replace(path: '/repair/showImage',
            queryParameters: {'filename': '$serial.jpg'}),
        partial.path);
    return partial.rename(file.path);
  }

  /// 删掉存下的照片。换身份与退出时用。
  Future<void> forgetPhotos() async {
    if (await _photos.exists()) await _photos.delete(recursive: true);
  }

  /// 取一张新的付款码。网页每 30 秒取一次。
  Future<PayCode> payCode() async => PayCode.fromJson(
      await _post('/offlineCode/openVirtualcard', (id) => {'openid': id.openid}));

  /// 账号在电费系统里的编号，绑定与查绑定都要。网页从「电费缴纳」首页取。
  Future<String> _idserial() async {
    final body = await _post('/elepay/openElePay', (id) => {'openid': id.openid});
    final id = ((body['data'] as Map?)?['cardPay'] as Map?)?['idserial'];
    if (id is! String || id.isEmpty) {
      throw FormatException('电费首页没有 cardPay.idserial：${describeJsonShape(body)}');
    }
    return id;
  }

  /// `checkBindRelation` 在**已绑定**时回 `success: false` 和这个码——网页正是
  /// 拿 `success` 为真当「没绑定」。实测 2026-11-28。
  static const _alreadyBound = 'CORE2024071901';

  /// 学校那边绑定的宿舍，没绑定返回 null。
  Future<MyDorm?> myDorm() async {
    final idserial = await _idserial();
    Map<String, Object?> fields(SmartcardLanding _) =>
        {'idserial': idserial, 'factorycode': _electricityVendor};
    try {
      await _get('/channel/checkBindRelation', fields);
      return null;
    } on SmartcardRefused catch (e) {
      if (e.message != _alreadyBound) rethrow;
    }
    return MyDorm.fromBinding(await _get('/channel/getBindRelation', fields));
  }

  /// 把宿舍绑到 [dorm]。已绑了别的就先解绑。
  ///
  /// 网页只在没绑定时给「绑定」按钮，换宿舍要先点解绑，这里照这个顺序做。两步
  /// 之间不是原子的：解绑成功、绑定失败时账号会停在未绑定，错误照常抛出。
  Future<void> bindDorm(MyDorm dorm) async {
    final idserial = await _idserial();
    if (await myDorm() != null) {
      await _get('/channel/cancelRoomBind',
          (_) => {'idserial': idserial, 'factorycode': _electricityVendor});
    }
    await _get('/channel/roomBind', (_) => {
          'idserial': idserial,
          'factorycode': _electricityVendor,
          'dbid': dorm.building.group,
          'loudongname': dorm.building.name,
          'loucengname': dorm.floor,
          'roomname': dorm.room.id,
        });
  }

  /// 把扫到的码交给校园卡系统。**支付码交上去就扣款，没有确认这一步**，与网页
  /// 一致。
  ///
  /// 这个请求只发一次：会话过期（服务端没受理）时 [_call] 会换会话重发，其余任何
  /// 失败都原样抛出，不重试——超时之类说不清服务端有没有受理的情况，重发就可能
  /// 扣两次钱。
  Future<ScanOutcome> scan(String qrcode) async =>
      ScanOutcome.fromJson(await _recorded('/scan/scanningConsume', (id) => {
            'openid': id.openid,
            'paytime': DateTime.now().millisecondsSinceEpoch,
            'qrcode': qrcode,
          }));

  /// 超过单笔限额时输支付密码，完成付款。[qrcode] 取 [ScanOutcome.passwordQrcode]。
  ///
  /// 与 [scan] 一样只发一次；密码只试这一回，与网页一致。**密码不进收发记录**：
  /// 落盘前替换掉，免得出现在复制给别人看的记录里。
  Future<PasswordPayOutcome> payWithPassword(String qrcode, String password) async =>
      PasswordPayOutcome.fromJson(await _recorded(
        '/scan/scanningResult',
        (id) => {
          'openid': id.openid,
          'qrcode': qrcode,
          'paytime': DateTime.now().millisecondsSinceEpoch,
          'password': password,
        },
        hidden: const {'password'},
      ));

  /// [code] 被扫了没有。网页每 3 秒问一次。
  ///
  /// **先记再解析。**扫过之后的回包没见过，解析很可能就在那一条上失败；先解析的
  /// 话，要看的那一条恰好记不下来。只有认得出的「没人扫」不记：每 3 秒一条一模
  /// 一样的回包，记下来只会把要看的那一条挤掉。
  Future<PayStatus> payStatus(PayCode code) async {
    late Map<String, dynamic> request;
    late SmartcardLanding landing;
    final body = await _call(
      (id) {
        landing = id;
        request = {'paycode': code.text, 'openid': id.openid, 'orgid': '2'};
        // 网页这个请求在查询串上也带着 openid，照抄。
        return _sessions.post(
          smartcardSystem,
          _base.replace(
              path: '/virtualcard/queryOrderStatus',
              queryParameters: {'openid': id.openid}),
          {'datajson': _codec.encode(request)},
        );
      },
      envelope: false,
    );
    if (!_isUnscanned(body)) {
      await log.add(
        Exchange(
          at: DateTime.now(),
          path: '/virtualcard/queryOrderStatus',
          request: {...request, 'paycode': '<${code.text.length} 位码串>'},
          response: body,
        ),
        secrets: [landing.openid],
      );
    }
    return PayStatus.fromJson(body);
  }

  /// 实测见过的「还没人扫」：`success` 为真、没有 `url`、`data.status` 为 `"5"`。
  static bool _isUnscanned(Map<String, dynamic> body) =>
      body['success'] == true &&
      '${body['url'] ?? ''}'.isEmpty &&
      (body['data'] as Map?)?['status'] == '5';

  /// 给 [dorm] 充 [kwh] 度电，从校园卡余额扣 [cents] 分。
  ///
  /// 两步，照抄网页的「电费充值」：先 `createPreThirdTrade` 建订单（这一步不动钱），
  /// 再 `consumeFromYktToEle` 扣款。字段与类型照抄：金额是 JSON 数字，电量是下拉
  /// 框的字符串取值；通州的楼（分组号 6）扣款时多带 `isTzMerchant`。网页不要密码，
  /// 这里也不要。收发记进 [log]。
  ///
  /// 2026-11-29 实缴 1 度：建订单回 `resultData {payorderno, partnerjourno,
  /// txdate}`；扣款回 `success: true, message: "成功"`，`resultData` 里是这笔消费
  /// 的明细（金额 `paytxamt` 换成了分的字符串，另有商户号、姓名），这里用不上。
  Future<void> payElectricity(MyDorm dorm,
      {required int kwh, required int cents}) async {
    final idserial = await _idserial();
    final amount = _yuanNumber(cents);
    final order = FeeOrder.fromJson(openEnvelope(await _recorded(
      '/elepay/createPreThirdTrade',
      (id) => {
        'payamt': amount,
        'idserial': idserial,
        'openid': id.openid,
        'factorycode': _electricityVendor,
        'buildingid': dorm.building.group,
        'loudongname': dorm.building.name,
        'loucengname': dorm.floor,
        'roomname': dorm.room.id,
        'paytype': '2',
        'gdl': '$kwh',
      },
      secrets: [idserial],
    )));
    await _charge(
      '/elepay/consumeFromYktToEle',
      (id) => {
        'paytxamt': amount,
        'payWay': '2',
        'openid': id.openid,
        'idserial': idserial,
        'payorderno': order.number,
        'factorycode': _electricityVendor,
        if (dorm.building.group == '6') 'isTzMerchant': '1',
      },
      secrets: [idserial],
    );
  }

  /// 给自己的上网账号充 [cents] 分网费，从校园卡余额扣。
  ///
  /// 照抄网页的「网费充值」：账号就是学工号（网页上那一栏不让改），金额是字符串；
  /// 网费余额、账号状态、套餐三项网页从不填，照样送空串。网页不要密码。
  ///
  /// 2026-11-29 实缴 1 元：建订单的回包与电费同形，扣款只回 `{success: true}`。
  Future<void> payNetFee(int cents) async {
    final body = await _post('/netpay/openNetPay', (id) => {'openid': id.openid});
    final idserial = ((body['data'] as Map?)?['cardPay'] as Map?)?['idserial'];
    if (idserial is! String || idserial.isEmpty) {
      throw FormatException('网费首页没有 cardPay.idserial：${describeJsonShape(body)}');
    }
    final amount = yuanText(cents);
    final order = FeeOrder.fromJson(openEnvelope(await _recorded(
      '/netpay/createPreThirdTrade',
      (id) => {
        'payamt': amount,
        'idserial': idserial,
        'netaccno': idserial,
        'factorycode': _netVendor,
        'openid': id.openid,
        'netbalance': '',
        'netaccstatus': '',
        'paytype': '2',
        'productid': '',
      },
      secrets: [idserial],
    )));
    await _charge(
      '/netpay/consumeFromYktToNet',
      (id) => {
        'paytxamt': amount,
        'payWay': '2',
        'openid': id.openid,
        'idserial': idserial,
        'netaccno': idserial,
        'payorderno': order.number,
        'partnerjourno': order.partnerNumber,
        'factorycode': _netVendor,
      },
      secrets: [idserial],
    );
  }

  /// 学校那边登记的银行卡。
  Future<BankCards> bankCards() async => BankCards.fromJson(
      await _post('/bankcard/getBankCard', (id) => {'openid': id.openid}));

  /// 把 [bank] 的卡号 [number] 登记到校园卡上；已登记过这家银行的就是更换。
  ///
  /// 照抄网页的「银行卡绑定」：不要密码、不发验证码，只交卡号。卡号的校验在调用前
  /// 做（[checkBankCardNumber]），与网页一致。
  ///
  /// **回包说失败不一定真失败。**2026-11-29 实测登记中行卡两次都回
  /// `success: false, message: "开放平台请求超时"`，小程序里却显示已绑定。所以失败
  /// 时再查一次登记情况：这家银行登记的已经是这张卡，就算成功；不是，才把学校的
  /// 原话抛出去。
  Future<void> bindBankCard(Bank bank, String number) async {
    final cards = await bankCards();
    final body = await _recorded(
      '/bankcard/addbankcard',
      (id) => {
        'openid': id.openid,
        'idserial': cards.serial,
        'bankcdno': number,
        'wechatui': true,
        'selectedBank': bank.key,
      },
      secrets: [cards.serial, number],
    );
    if (body['success'] == true) return;
    final now = (await bankCards()).numbers[bank];
    if (now != null && sameBankCard(now, number)) return;
    openEnvelope(body);
  }

  /// 从绑定的 [bank] 卡转 [cents] 分到校园卡，[password] 是校园卡密码。
  ///
  /// 照抄网页的「银校转账」：一个请求，成功是 `success` 为真**且**
  /// `resultData.response == "0000"`；失败的原因在 `resultData.message`，没有就看
  /// 外层 `message`（网页把写着「成功」的失败原因改成「失败」，照做）。请求只发一
  /// 次，结局不明时抛 [FeeOutcomeUnknown]，与缴费相同。密码不进收发记录。
  Future<void> topUpFromBank(Bank bank, int cents, String password) async {
    final cards = await bankCards();
    final Map<String, dynamic> body;
    try {
      body = await _recorded(
        '/bankcard/rechargeCard',
        (id) => {
          'idserial': cards.serial,
          'txamt': yuanText(cents),
          'bankpwd': password,
          'payway': bank.payway,
          'payWay': bank.payway,
          'openid': id.openid,
        },
        secrets: [cards.serial],
        hidden: const {'bankpwd'},
      );
    } on SessionExpired {
      rethrow;
    } on SystemClosed {
      // 学校在缴费时段之外把请求跳走，没有受理，确定没扣钱。
      rethrow;
    } catch (e) {
      throw FeeOutcomeUnknown(e);
    }
    final result = body['resultData'];
    final response = result is Map ? result['response'] : null;
    switch (body['success']) {
      case true when response == '0000':
        return;
      case true || false:
        final reason =
            '${(result is Map ? result['message'] : null) ?? body['message'] ?? ''}';
        throw SmartcardRefused(reason == '成功' ? '失败' : reason);
      default:
        throw FeeOutcomeUnknown(
            FormatException('转账回包的 success：${describeJsonShape(body)}'));
    }
  }

  /// 这张卡的状态，挂失与解挂共用。
  Future<CardHolder> cardHolder() async => CardHolder.fromJson(
      await _post('/losscard/openCardReportLoss', (_) => {}));

  /// 挂失。照网页：只交学工号、姓名，不要密码。
  Future<void> reportLoss(CardHolder holder) async => openEnvelope(
        await _recorded(
          '/losscard/cardReportLoss',
          (id) => {
            'idserial': holder.serial,
            'openid': id.openid,
            'username': holder.name,
          },
          secrets: [holder.serial, holder.name],
        ),
      );

  /// 解挂。接口名的大写 C 照抄网页。
  Future<void> cancelLoss(CardHolder holder) async => openEnvelope(
        await _recorded(
          '/losscard/CardsolutionHang',
          (id) => {
            'openid': id.openid,
            'username': holder.name,
            'idserial': holder.serial,
          },
          secrets: [holder.serial, holder.name],
        ),
      );

  /// 改校园卡密码。网页只要新密码，不验旧密码。
  Future<void> changeCardPassword(String password) async {
    final body = await _post(
        '/virtualcard/openQrcodePwdModify', (id) => {'openid': id.openid});
    final data = body['data'];
    final serial = data is Map ? data['idserial'] : null;
    final name = data is Map ? data['username'] : null;
    if (serial is! String || name is! String) {
      throw FormatException('改密码页的 data：${describeJsonShape(body)}');
    }
    openEnvelope(await _recorded(
      '/virtualcard/qrcodePwdModify',
      (id) => {
        'idserial': serial,
        'username': name,
        'newpwd': password,
        'openid': id.openid,
        'flag': 2,
      },
      secrets: [serial, name],
      hidden: const {'newpwd'},
    ));
  }

  Future<CardQuotas> quotas() async => CardQuotas.fromJson(await _post(
      '/virtualcard/openQrcodeQuotaModify', (id) => {'openid': id.openid}));

  /// 改实体卡限额。金额交的是分（网页的 yuanToFen），不要密码。
  Future<void> setCardQuota(CardQuotas current, Quota quota) async =>
      openEnvelope(await _recorded(
        '/card/cardQuotaModify',
        (id) => {
          'openid': id.openid,
          'idserial': current.serial,
          'maxconsamt': '${quota.perPayment}',
          'maxconstolamt': '${quota.daily}',
          'cardid': current.cardId,
        },
        secrets: [current.serial],
        get: true,
      ));

  /// 改校园码限额，要校园卡密码。每日限额的键名是 `maxconstotalamt`，与实体卡那
  /// 边不同，照抄网页。
  Future<void> setCodeQuota(
          CardQuotas current, Quota quota, String password) async =>
      openEnvelope(await _recorded(
        '/virtualcard/qrcodeQuotaModify',
        (id) => {
          'openid': id.openid,
          'idserial': current.serial,
          'maxconsamt': '${quota.perPayment}',
          'maxconstotalamt': '${quota.daily}',
          'qrcodeid': current.codeId,
          'txpasswd': password,
        },
        secrets: [current.serial],
        hidden: const {'txpasswd'},
        get: true,
      ));

  /// 发扣款请求。**只发一次。**
  ///
  /// 学校明说没扣（`success` 为假）抛 [SmartcardRefused]。会话失效时服务端没受理，
  /// [_call] 换会话重发一次，重走登录仍不行就抛 [SessionExpired]——这两种都确定没
  /// 扣钱。其余失败（超时、断网、回包认不出）说不清钱扣没扣，一律包成
  /// [FeeOutcomeUnknown]，原因附在里面：界面据此请用户先看流水，不能让人再点一次。
  Future<void> _charge(
    String path,
    Map<String, Object?> Function(SmartcardLanding) fields, {
    required List<String> secrets,
  }) async {
    final Map<String, dynamic> body;
    try {
      body = await _recorded(path, fields, secrets: secrets);
    } on SessionExpired {
      rethrow;
    } on SystemClosed {
      // 学校在缴费时段之外把请求跳走，没有受理，确定没扣钱。
      rethrow;
    } catch (e) {
      throw FeeOutcomeUnknown(e);
    }
    // 只有明说的 false 才算没扣；`success` 缺了或不是布尔值，同样说不清。
    switch (body['success']) {
      case true:
        return;
      case false:
        openEnvelope(body);
      default:
        throw FeeOutcomeUnknown(
            FormatException('扣款回包的 success：${describeJsonShape(body)}'));
    }
  }

  /// 网页电费页交的金额是 JS 数字：整元时没有小数点。
  static num _yuanNumber(int cents) => cents % 100 == 0 ? cents ~/ 100 : cents / 100;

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
    Future<Response<dynamic>> Function(SmartcardLanding) send, {
    bool envelope = true,
  }) async {
    // 进不去系统（CAS 要登录）在这里直接抛出，不进下面的重试。
    final first = await _enter();
    try {
      return _open(await send(first), envelope: envelope);
    } on SessionExpired {
      _landing = null;
    } on SystemClosed {
      // 「不在缴费期间」也可能是会话过期的另一副面孔：2026-12-03 深夜接口跳到
      // noPayTime 的同时，内置浏览器里同一个网页弹「登录已过期」（网页只在 401／403
      // 时弹这句）。所以先当会话过期处理，重走入口链再发一次；新会话仍被跳走，才
      // 是真的不在时段，原话交给界面。
      _landing = null;
    }

    final landing = await _enter();
    try {
      return _open(await send(landing), envelope: envelope);
    } on SessionExpired catch (e) {
      // 入口链刚走通，接口却还说没会话。再请用户登录也无济于事，问题不在登录。
      throw StateError('刚走完校园卡入口链，接口仍回 HTTP '
          '${e.response?.statusCode}：${e.url.path}');
    }
  }

  /// 丢掉进入系统时记下的身份。换身份时用：`openid` 是上一个身份的。
  void forgetLanding() => _landing = null;

  Future<SmartcardLanding> _enter() => _landing ??= () async {
        try {
          final hops = <String>[];
          return SmartcardLanding.fromTerminal(
              await _sessions.land(smartcardSystem, smartcardEntry, hops: hops),
              hops: hops);
        } catch (_) {
          // 失败的结果不能留在缓存里，否则之后每次取数都直接拿到这次的错。
          _landing = null;
          rethrow;
        }
      }();

  /// 同 [_post]（[get] 时同 [_get]），但不拆信封（`success` 为假也照样返回），并
  /// 把收发记进 [log]。
  ///
  /// 失败也记：没见过的回包最可能在这里拆不开，那一条正是要看的。记完原样抛出，
  /// 处理归调用方。[hidden] 里的字段只记 `<redacted>`（支付密码）：按字段换，不在
  /// 整段文本里查找替换，6 位数字可能恰好也出现在时间戳里。
  Future<Map<String, dynamic>> _recorded(
    String path,
    Map<String, Object?> Function(SmartcardLanding) fields, {
    List<String> secrets = const [],
    Set<String> hidden = const {},
    bool get = false,
  }) async {
    Map<String, Object?>? request;
    SmartcardLanding? landing;
    Future<void> record({Object? response, String? error}) => log.add(
          Exchange(
            at: DateTime.now(),
            path: path,
            request: request == null
                ? null
                : {for (final MapEntry(:key, :value) in request!.entries) key: hidden.contains(key) ? '<redacted>' : value},
            response: response,
            error: error,
          ),
          secrets: [?landing?.openid, ...secrets],
        );
    try {
      final body = await _call(
        (id) {
          landing = id;
          request = {...fields(id), 'orgid': '2'};
          final datajson = _codec.encode(request!);
          // 改限额两个接口网页用 GET，业务字段放在查询串上，照抄。
          return get
              ? _sessions.get(
                  smartcardSystem,
                  _base.replace(
                      path: path, queryParameters: {'datajson': datajson}))
              : _sessions.post(smartcardSystem, _base.replace(path: path),
                  {'datajson': datajson});
        },
        envelope: false,
      );
      await record(response: body);
      return body;
    } catch (e) {
      await record(error: '$e');
      rethrow;
    }
  }

  static Map<String, dynamic> _open(Response<dynamic> response,
      {bool envelope = true}) {
    final body = asJsonObject(response.data);
    final datajson = body['datajson'];
    if (datajson is! String) {
      throw FormatException('校园卡回包没有 datajson：${describeJsonShape(body)}');
    }
    final inner = Datajson.decode(datajson);
    if (inner is! Map<String, dynamic>) {
      throw FormatException('datajson 里不是对象：${inner.runtimeType}');
    }
    return envelope ? openEnvelope(inner) : inner;
  }

  static String _ymd(DateTime day) => '${day.year.toString().padLeft(4, '0')}-'
      '${day.month.toString().padLeft(2, '0')}-'
      '${day.day.toString().padLeft(2, '0')}';
}
