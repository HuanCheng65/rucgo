import 'dart:typed_data';

import '../json.dart';


/// 校园卡系统里的金额一律换算成**分**，用整数存。
///
/// 服务端给的是 `"-1.06"`、`"4.30"` 这样的字符串，换成浮点数再相加会差出几分钱，
/// 账单汇总对不上流水时根本查不出是谁错。
int parseYuan(String text) {
  final match = RegExp(r'^(-?)(\d+)(?:\.(\d{1,2}))?$').firstMatch(text.trim());
  if (match == null) {
    throw FormatException('金额不是「元.角分」的形状：$text');
  }
  final cents =
      int.parse(match[2]!) * 100 + int.parse((match[3] ?? '0').padRight(2, '0'));
  return match[1] == '-' ? -cents : cents;
}

/// 分 → 交给校园卡接口的金额文字：整元「10」，否则「10.50」。
///
/// 网页的网费金额是输入框里的原文，这里按人会输入的样子写。
String yuanText(int cents) => cents % 100 == 0
    ? '${cents ~/ 100}'
    : '${cents ~/ 100}.${(cents % 100).toString().padLeft(2, '0')}';

/// 拆开校园卡接口的信封，返回里面的对象。
///
/// 信封是 `{success, message, data | resultData, url}`。`success` 为 false 时一律
/// 抛出，不当成空数据：网页在这种情况下也是弹错误框，而 `message` 往往就是给人看
/// 的原因（如「开放平台服务器通讯异常」）。成功时 `message` 可能是 `CORE10008`
/// 这样的内部码，不是错误。
Map<String, dynamic> openEnvelope(Map<String, dynamic> body) {
  if (body['success'] != true) {
    throw SmartcardRefused('${body['message'] ?? ''}');
  }
  return body;
}

/// 校园卡系统明说「没办成」。
class SmartcardRefused implements Exception {
  SmartcardRefused(this.message);

  /// 服务端给的原因，原样保留。
  final String message;

  @override
  String toString() => 'SmartcardRefused($message)';
}

/// 进入校园卡系统后落在哪里。
///
/// 登录链的最后一跳把身份写在**地址的片段**里：
/// `https://smartcard.ruc.edu.cn#/pages/homepage/index/index?openid=…&usertype=8`。
/// 片段不会发给服务器，所以这两个值只能在这一跳上取下来，之后由本客户端自己带着。
/// 一部分接口（首页、账单、付款码）不带 `openid` 就不认人，另一部分只看会话。
class SmartcardLanding {
  const SmartcardLanding({required this.openid, required this.userType});

  ///
  /// [hops] 是入口链逐跳的「状态码 地址」，出错时附在错误里。
  factory SmartcardLanding.fromTerminal(Uri terminal,
      {List<String> hops = const []}) {
    // 入口链把人送到校园卡自己的错误页（`/?isError=ERROR`）。这一页不说原因：地址
    // 上只有这个标记，前端代码里没有读它的地方，浏览器里打开它显示的是默认路由
    // ——「附属餐卡绑定」的表单，与出错无关。目前只在切到校友身份时见过，但页面
    // 没给原因，不能据此断定是「这个身份不让用」。照实报，附上跳转链对照。
    if (terminal.queryParameters['isError'] == 'ERROR') {
      throw SmartcardEntryFailed(hops.map(_withoutQuery).toList());
    }
    final query = Uri.parse(terminal.fragment).queryParameters;
    final openid = query['openid'];
    final userType = query['usertype'];
    if (openid == null || openid.isEmpty || userType == null) {
      throw StateError('进入校园卡系统后停在 ${terminal.replace(fragment: '')}，'
          '片段里没有 openid 与 usertype——跳转流程可能已经变了');
    }
    return SmartcardLanding(openid: openid, userType: userType);
  }

  final String openid;
  final String userType;
}

/// 进入校园卡系统时被送到了它的错误页，没有说明原因。
///
/// 余额、电量、流水都要先进系统，这一步不通它们一起失败；界面据此只报一次。
class SmartcardEntryFailed implements Exception {
  SmartcardEntryFailed(this.hops);

  /// 入口链逐跳的「状态码 地址」，已去掉查询串。
  final List<String> hops;

  @override
  String toString() =>
      'SmartcardEntryFailed: 校园卡系统把登录送到了它的错误页，没有说明原因。'
      '跳转经过：\n${hops.join('\n')}';
}

/// 「302  https://…?code=…」去掉查询串与片段：一次性票据与 `openid` 都在那里。
String _withoutQuery(String hop) {
  final at = hop.indexOf('http');
  if (at < 0) return hop;
  final url = Uri.parse(hop.substring(at));
  return '${hop.substring(0, at)}${url.origin}${url.path}';
}

/// 一卡通账户。
class CardAccount {
  const CardAccount({
    required this.balance,
    required this.statusLabel,
    required this.validUntil,
    required this.lastTradeAt,
    required this.serial,
    required this.holder,
    required this.kind,
  });

  factory CardAccount.fromJson(Map<String, dynamic> json) {
    final card = json['cardinfo'];
    if (card is! Map<String, dynamic>) {
      throw FormatException('首页的 cardinfo 是 ${card.runtimeType}，不是对象');
    }
    final last = card['lasttxdate'];
    // 姓名与类别只印在卡面上。缺了卡面就是残的，不能拿空字符串顶上。
    String printed(String key) {
      final value = card[key];
      if (value is! String || value.trim().isEmpty) {
        throw FormatException('首页 cardinfo 的 $key 是「$value」，卡面上要印它');
      }
      return value.trim();
    }

    return CardAccount(
      balance: parseYuan('${card['cardbal']}'),
      statusLabel: '${card['accstatusStr']}',
      validUntil: DateTime.parse('${card['effectdate']}'),
      lastTradeAt: last is String && last.isNotEmpty ? DateTime.parse(last) : null,
      serial: '${card['idserial']}',
      holder: printed('username'),
      kind: printed('printtype'),
    );
  }

  /// 余额，单位分。
  final int balance;

  /// 账户状态，服务端给的文字（「正常」「挂失」等），原样显示。
  final String statusLabel;

  final DateTime validUntil;

  /// 从未消费过的新卡没有这一项。
  final DateTime? lastTradeAt;

  /// 学工号。印在卡面上的「编号」；电费绑定房间、取照片时也要用。
  final String serial;

  /// 持卡人姓名。
  final String holder;

  /// 卡面上的「类别」，如「硕士生」（`printtype`）。
  final String kind;
}

/// 流水查询的类型筛选。取值照抄网页的下拉框。
enum TradeKind {
  all('-1'),
  spending('1'),
  topUp('2'),
  subsidy('3'),
  transfer('4');

  const TradeKind(this.code);

  final String code;
}

/// 一笔流水。
class Trade {
  const Trade({
    required this.merchant,
    required this.kind,
    required this.amount,
    required this.at,
    required this.terminal,
  });

  factory Trade.fromJson(Map<String, dynamic> json) => Trade(
        merchant: '${json['mername']}',
        kind: '${json['txname']}',
        amount: parseYuan('${json['txamt']}'),
        at: DateTime.parse('${json['txdate']}'),
        terminal: '${json['poscode'] ?? ''}',
      );

  /// 商户或来源，如「知行1浴室」「微信支付转账充值」。
  final String merchant;

  /// 交易名称，如「持卡人消费」「虚拟卡主扫支付」。
  final String kind;

  /// 单位分，支出为负。
  final int amount;

  final DateTime at;

  /// 收银机号（`poscode`）。扫码付款的回包里也有它，用来找到刚付的那一笔。
  final String terminal;
}

/// 流水接口不分页，区间内的全给。
List<Trade> parseTrades(Map<String, dynamic> body) {
  final rows = (body['data'] as Map?)?['data'];
  // 区间里一笔都没有时服务端回 null，网页也是把它当空列表。
  if (rows == null) return const [];
  if (rows is! List) {
    throw FormatException('流水的 data.data 是 ${rows.runtimeType}，不是数组');
  }
  return [for (final row in rows) Trade.fromJson(row as Map<String, dynamic>)];
}

/// 账单可查的月份，形如 `2026-11`。
class BillMonths {
  const BillMonths({required this.months, required this.current});

  factory BillMonths.fromJson(Map<String, dynamic> body) {
    final data = body['data'] as Map<String, dynamic>;
    return BillMonths(
      months: [for (final m in data['billDateList'] as List) '$m'],
      current: '${data['currentBillDate']}',
    );
  }

  final List<String> months;
  final String current;
}

/// 一个月的分类汇总。
class MonthlyBill {
  const MonthlyBill({required this.total, required this.items});

  factory MonthlyBill.fromJson(Map<String, dynamic> body) {
    final data = body['resultData'] as Map<String, dynamic>;
    return MonthlyBill(
      total: parseYuan('${data['sumamt']}'),
      items: [
        for (final row in data['billList'] as List)
          BillItem.fromJson(row as Map<String, dynamic>),
      ],
    );
  }

  /// 单位分。
  final int total;
  final List<BillItem> items;
}

class BillItem {
  const BillItem({required this.category, required this.amount});

  /// **类别名和金额被拼在了同一个字段里**：`"餐饮消费:50.37元"`。金额另有
  /// `value` 字段，取那一个；类别只取冒号前面。
  factory BillItem.fromJson(Map<String, dynamic> json) {
    final name = '${json['name']}';
    final cut = name.indexOf(':');
    if (cut <= 0) {
      throw FormatException('账单分类名不是「类别:金额」的形状：$name');
    }
    return BillItem(
      category: name.substring(0, cut),
      amount: parseYuan('${json['value']}'),
    );
  }

  /// 如「餐饮消费」。
  final String category;

  /// 单位分。
  final int amount;
}

/// 某个月的支出总额。
class MonthlyTotal {
  const MonthlyTotal({required this.month, required this.amount});

  final String month;

  /// 单位分。
  final int amount;
}

/// 近半年每月支出。
///
/// **这个接口给的金额已经是分，而且是数字**（`6555` 即 65.55 元），与其他接口的
/// 「元」字符串不同；实测与同月 `sumamt` 一致。没有支出的月份不出现，不补零。
List<MonthlyTotal> parseHalfYear(Map<String, dynamic> body) {
  final rows = (body['resultData'] as Map<String, dynamic>)['billList'] as List;
  return [
    for (final row in rows.cast<Map<String, dynamic>>())
      MonthlyTotal(month: '${row['txdate']}', amount: row['txamt'] as int),
  ];
}

/// 当日的用水码。淋浴与开水机通用。
class WaterCode {
  const WaterCode({
    required this.code,
    required this.issuedAt,
    required this.used,
  });

  /// 六位数字，在设备上按「确认」后输入。
  final String code;
  final DateTime issuedAt;

  /// 申请记录里标着「已使用」（`revokestatus == "4"`）。网页照样把它当作今天的码
  /// 显示；用过之后还能不能再用没有验证，交给界面决定怎么提示。
  final bool used;
}

/// 从申请记录里挑出 [day] 当天最新的那一条。当天没申请过返回 null。
///
/// 网页直接取第一条，默认服务端按时间倒序。这里按时间挑最新的，不依赖顺序。
WaterCode? waterCodeOn(Map<String, dynamic> body, DateTime day) {
  final rows = body['resultData'];
  if (rows == null) return null;
  if (rows is! List) {
    throw FormatException('用水申请记录是 ${rows.runtimeType}，不是数组');
  }

  WaterCode? latest;
  for (final row in rows.cast<Map<String, dynamic>>()) {
    final at = DateTime.parse('${row['orderdatetime']}');
    if (at.year != day.year || at.month != day.month || at.day != day.day) {
      continue;
    }
    if (latest != null && !at.isAfter(latest.issuedAt)) continue;

    final code = '${row['verificationcode']}';
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      throw FormatException('用水码不是六位数字：长度 ${code.length}');
    }
    latest = WaterCode(code: code, issuedAt: at, used: row['revokestatus'] == '4');
  }
  return latest;
}

/// 付款码。
class PayCode {
  const PayCode({required this.payload, required this.text, required this.balance});

  /// 服务端给的码串以 `5638` 开头，是一串十六进制。**二维码里编的是解出来的原始
  /// 字节，不是这串十六进制文本**——网页在画码前先做 `Str2Bytes`，再按字节模式画。
  /// 编成文本的码，读卡机认不出来。
  factory PayCode.fromJson(Map<String, dynamic> body) {
    final data = body['data'] as Map<String, dynamic>;
    final text = '${data['code']}';
    if (!text.startsWith('5638') ||
        text.length.isOdd ||
        !RegExp(r'^[0-9a-fA-F]+$').hasMatch(text)) {
      // 网页对不以 5638 开头的码另有一套「在线码」展示，从没见过。照现在的办法
      // 画出来多半刷不了，与其让人在窗口前白等，不如说清楚。
      throw FormatException('付款码不是以 5638 开头的十六进制串（长度 ${text.length}）');
    }
    return PayCode(
      payload: Uint8List.fromList([
        for (var i = 0; i < text.length; i += 2)
          int.parse(text.substring(i, i + 2), radix: 16),
      ]),
      text: text,
      balance: parseYuan('${data['cardbal']}'),
    );
  }

  /// 画进二维码的字节。
  final Uint8List payload;

  /// 原始码串。查询是否已被扫时要原样交回去。
  final String text;

  /// 取码那一刻的余额，单位分。
  final int balance;
}

/// 宿舍楼。
///
/// **`group` 不是楼的编号。**知行 1 至 5 号楼、立德公寓、红楼都是 `"4"`，楼靠名字
/// 区分；但查楼层、查电量时又必须把这个分组号连同楼名一起带上。
class DormBuilding {
  const DormBuilding({required this.name, required this.group});

  final String name;
  final String group;

  // 值相等：选楼的列表每次取回来都是新对象，按值比才认得出是同一栋。
  @override
  bool operator ==(Object other) =>
      other is DormBuilding && other.name == name && other.group == group;

  @override
  int get hashCode => Object.hash(name, group);
}

List<DormBuilding> parseBuildings(Map<String, dynamic> body) => [
      for (final row in ((body['resultData'] as Map)['buildinglist'] as List)
          .cast<Map<String, dynamic>>())
        DormBuilding(name: '${row['buildingname']}', group: '${row['buildingid']}'),
    ];

/// 楼层，形如「5层」。服务端按字符串排序（10层排在 1层前面），这里按层数排。
List<String> parseFloors(Map<String, dynamic> body) {
  final floors = [
    for (final row in ((body['resultData'] as Map)['floorlist'] as List)
        .cast<Map<String, dynamic>>())
      '${row['floorid']}',
  ];
  int level(String floor) {
    final match = RegExp(r'^(\d+)').firstMatch(floor);
    if (match == null) throw FormatException('楼层不以数字开头：$floor');
    return int.parse(match[1]!);
  }

  return floors..sort((a, b) => level(a).compareTo(level(b)));
}

/// 宿舍房间。
class DormRoom {
  const DormRoom({required this.id});

  /// 形如「知行1号楼-532」。查电量与绑定都用这个整串。
  final String id;

  @override
  bool operator ==(Object other) => other is DormRoom && other.id == id;

  @override
  int get hashCode => id.hashCode;

  /// 短号，如「532」，界面上用。
  String get number {
    final cut = id.lastIndexOf('-');
    return cut < 0 ? id : id.substring(cut + 1);
  }
}

List<DormRoom> parseRooms(Map<String, dynamic> body) => [
      for (final row in ((body['resultData'] as Map)['roomlist'] as List)
          .cast<Map<String, dynamic>>())
        DormRoom(id: '${row['roomname']}'),
    ];

/// 学校那边绑定的宿舍。
///
/// **以服务端的绑定为准，本机不另存一份。**缴费流程读的就是这份绑定；本机再记一
/// 份，两边一旦不一致（在网页上换过宿舍），这里显示的电量就是别人屋里的。
///
/// 楼层只在绑定时要用（`roomBind` 的 `loucengname`），查电量只要楼与房间。
class MyDorm {
  const MyDorm({required this.building, required this.floor, required this.room});

  /// 从 `getBindRelation` 的 `resultData.roombind` 读。`dbid` 就是楼的分组号。
  factory MyDorm.fromBinding(Map<String, dynamic> body) {
    final bind = (body['resultData'] as Map?)?['roombind'];
    if (bind is! Map<String, dynamic>) {
      throw FormatException('绑定关系里没有 roombind：${body['resultData'].runtimeType}');
    }
    return MyDorm(
      building: DormBuilding(
          name: '${bind['loudongname']}', group: '${bind['dbid']}'),
      floor: '${bind['loucengname']}',
      room: DormRoom(id: '${bind['roomname']}'),
    );
  }

  final DormBuilding building;
  final String floor;
  final DormRoom room;
}

/// 扫一扫交上去之后，服务端怎么说。
///
/// 分类照抄网页：`resultData.type` 是 `scj` 签到、`opendevice` 开水阀、`bindTray`
/// 智慧餐盘，其余都当支付。`resultData.url` 不为空时网页不出结果页，而是跳到那一
/// 页继续：是输密码页（[needsPassword]）就在本地输；别的页没见过，原样交给内嵌
/// 网页。
class ScanOutcome {
  const ScanOutcome({
    required this.success,
    required this.kind,
    required this.message,
    required this.continueAt,
    required this.resultData,
    this.amount,
    this.paidAt,
    this.terminal,
  });

  factory ScanOutcome.fromJson(Map<String, dynamic> body) {
    final data = body['resultData'];
    final result = data is Map<String, dynamic> ? data : null;
    final url = result?['url'];
    final txamt = result?['txamt'];
    final paytime = result?['paytime'];
    final poscode = result?['poscode'];
    return ScanOutcome(
      success: body['success'] == true,
      amount: txamt == null ? null : parseYuan('$txamt'),
      paidAt: paytime == null ? null : _compactTime('$paytime'),
      terminal: poscode == null ? null : '$poscode',
      kind: switch (result?['type']) {
        'scj' => ScanKind.checkIn,
        'opendevice' => ScanKind.openValve,
        'bindTray' => ScanKind.tray,
        _ => ScanKind.payment,
      },
      message: '${body['message'] ?? ''}',
      continueAt: url == null ? null : '$url',
      resultData: result,
    );
  }

  final bool success;
  final ScanKind kind;

  /// 失败时是给人看的原因；成功时可能是内部码，界面不用。
  final String message;

  /// 网页要跳去的前端路由，如 `/pages/...`。
  final String? continueAt;

  /// 跳转时网页把它整个以 `?data=` 带过去。
  final Map<String, dynamic>? resultData;

  /// 付了多少，单位分。实测支付成功时 `resultData` 带 `txamt`（如 `"5.00"`）、
  /// `paytime`（`20261128191005`）、流水号与终端号，没有 `type` 也没有 `url`。
  final int? amount;
  final DateTime? paidAt;

  /// 收过款的收银机号。
  final String? terminal;

  /// 超过单笔限额，网页要转到输支付密码那一页。
  bool get needsPassword => continueAt?.startsWith(_passwordPage) ?? false;

  static const _passwordPage = '/pages/common/inputPass/inputPass';

  /// 输密码时交给 `/scan/scanningResult` 的码。网页的输密码页从跳转带过去的数据里
  /// 取 `qrcode`，没有再取 `data.qrcode`，不用扫到的原文；两处都没有就是形状变了。
  String get passwordQrcode {
    final data = resultData;
    final inner = data?['data'];
    final code = data?['qrcode'] ?? (inner is Map ? inner['qrcode'] : null);
    if (code is! String || code.isEmpty) {
      throw FormatException('要输支付密码，但跳转数据里没有 qrcode：${resultData?.keys.toList()}');
    }
    return code;
  }
}

/// 输完支付密码后 `/scan/scanningResult` 怎么说。
///
/// 回包是外层的 `{success, url, title, message}`，没有 `resultData`：成功时网页
/// 有 `url` 就跳过去、没有就出「支付成功」，失败出 `message`。金额不在里面。
class PasswordPayOutcome {
  const PasswordPayOutcome({required this.success, required this.message});

  factory PasswordPayOutcome.fromJson(Map<String, dynamic> body) => PasswordPayOutcome(
        success: body['success'] == true,
        message: '${body['message'] ?? ''}',
      );

  final bool success;

  /// 失败时是给人看的原因。
  final String message;
}

/// `20261128191005` 这种连写的时刻。长度不对就是形状变了，直接报错。
DateTime _compactTime(String text) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$').firstMatch(text);
  if (m == null) throw FormatException('支付时刻是「$text」，不是 yyyyMMddHHmmss');
  int at(int i) => int.parse(m[i]!);
  return DateTime(at(1), at(2), at(3), at(4), at(5), at(6));
}

enum ScanKind { checkIn, openValve, tray, payment }

/// 付款码有没有被扫。
///
/// 判据照抄网页的轮询：`success` 为真而 `url` 为空是「还没人扫」（实测回
/// `data.status` 为 `"5"`、消息「支付失败，付款码未使用」）；`success` 为真且有
/// `url` 是扫过了，网页跳结果页；`success` 为假网页跳失败页。**扫过之后的回包没见
/// 过**，状态码与金额字段只按未扫时的形状读，读不到就是空。
sealed class PayStatus {
  const PayStatus();

  factory PayStatus.fromJson(Map<String, dynamic> body) {
    final data = body['data'];
    final txamt = data is Map ? data['txamt'] : null;
    final title = '${body['title'] ?? ''}';
    final message = '${body['message'] ?? ''}';
    if (body['success'] != true) return PayFailed(title: title, message: message);
    final url = '${body['url'] ?? ''}';
    if (url.isEmpty) return const PayPending();
    return PayDone(
      title: title,
      message: message,
      amount: txamt == null ? null : parseYuan('$txamt'),
    );
  }
}

class PayPending extends PayStatus {
  const PayPending();
}

class PayDone extends PayStatus {
  const PayDone({required this.title, required this.message, required this.amount});
  final String title;
  final String message;

  /// 单位分。
  final int? amount;
}

class PayFailed extends PayStatus {
  const PayFailed({required this.title, required this.message});
  final String title;
  final String message;
}

/// 房间的剩余电量。
class Electricity {
  const Electricity({required this.kwh, required this.pricePerKwh});

  factory Electricity.fromJson(Map<String, dynamic> body) {
    final data = body['resultData'] as Map<String, dynamic>;
    return Electricity(
      kwh: double.parse('${data['sydl']}'),
      pricePerKwh: double.parse('${data['jg']}'),
    );
  }

  final double kwh;

  /// 元每千瓦时。
  final double pricePerKwh;
}

/// 电费可选的充值电量（千瓦时），照抄网页下拉框里写死的那几档。
const electricityTopUps = [1, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500];

/// 充 [kwh] 度电要付多少，单位分。
///
/// 照网页的算法：`Math.round(jg * 电量 * 100) / 100`。乘法的先后顺序也照抄——浮点
/// 数换个顺序乘，个别档位会差出一分钱，而扣款金额是这边算好交上去的。
int electricityCost(Electricity power, int kwh) =>
    (power.pricePerKwh * kwh * 100).round();

/// 电费、网费单笔上限，单位分。网页超过就不让提交。
const feeCap = 50000;

/// 缴费第一步建下的订单，第二步扣款时要交回去。
class FeeOrder {
  const FeeOrder({required this.number, required this.partnerNumber});

  /// 读 `createPreThirdTrade` 的 `resultData`。没有订单号就是形状变了，不往下扣款。
  factory FeeOrder.fromJson(Map<String, dynamic> body) {
    final data = body['resultData'];
    final number = data is Map ? data['payorderno'] : null;
    if (number is! String || number.isEmpty) {
      throw FormatException('建缴费订单的回包没有 payorderno：${describeJsonShape(body)}');
    }
    final partner = (data as Map)['partnerjourno'];
    return FeeOrder(number: number, partnerNumber: partner == null ? '' : '$partner');
  }

  /// `payorderno`。
  final String number;

  /// `partnerjourno`。网费扣款要带，电费不带。
  final String partnerNumber;
}

/// 扣款请求已经发出，却没有拿到明确的答复（超时、断网、回包认不出）。
///
/// **钱可能已经扣了。**这时不能重发，也不能说成「没扣款」：请用户先看流水。
class FeeOutcomeUnknown implements Exception {
  FeeOutcomeUnknown(this.cause);

  final Object cause;

  @override
  String toString() => 'FeeOutcomeUnknown($cause)';
}

/// 能绑来给校园卡转账的银行。网页只认这两家。
enum Bank {
  icbc(key: 'gh', payway: '1'),
  boc(key: 'zh', payway: '2');

  const Bank({required this.key, required this.payway});

  /// 绑卡时交的 `selectedBank`。
  final String key;

  /// 转账时交的 `payway`。
  final String payway;
}

/// 学校那边登记的银行卡。
class BankCards {
  const BankCards({required this.serial, required this.numbers});

  /// 读 `getBankCard` 的 `data`：工行卡在 `bankcardno`，中行卡在 `bankcardno2`，
  /// 没绑是空串或 null。
  factory BankCards.fromJson(Map<String, dynamic> body) {
    final data = body['data'];
    final serial = data is Map ? data['idserial'] : null;
    if (serial is! String || serial.isEmpty) {
      throw FormatException('银行卡信息没有 idserial：${describeJsonShape(body)}');
    }
    String? number(String key) {
      final value = (data as Map)[key];
      return value is String && value.isNotEmpty ? value : null;
    }

    return BankCards(serial: serial, numbers: {
      Bank.icbc: ?number('bankcardno'),
      Bank.boc: ?number('bankcardno2'),
    });
  }

  /// 学工号，绑卡与转账都要带。
  final String serial;

  /// 已绑的卡号，按银行。
  final Map<Bank, String> numbers;
}

/// 银行卡号哪里不对。规则照抄网页的 `checkBankCard`。
enum BankCardProblem { length, digits, prefix, checksum }

/// 校验卡号：16 到 19 位数字，前两位在网页列出的范围里，末位是 Luhn 校验位。
/// 没问题返回 null。
BankCardProblem? checkBankCardNumber(String number) {
  if (!RegExp(r'^\d*$').hasMatch(number)) return BankCardProblem.digits;
  if (number.length < 16 || number.length > 19) return BankCardProblem.length;
  const prefixes = {
    '10', '18', '30', '35', '37', '40', '41', '42', '43', '44', '45', '46', //
    '47', '48', '49', '50', '51', '52', '53', '54', '55', '56', '58', '60', //
    '62', '65', '68', '69', '84', '87', '88', '94', '95', '98', '99',
  };
  if (!prefixes.contains(number.substring(0, 2))) return BankCardProblem.prefix;
  var sum = 0;
  for (var i = 0; i < number.length; i++) {
    var digit = int.parse(number[number.length - 1 - i]);
    if (i.isOdd) {
      digit *= 2;
      if (digit > 9) digit -= 9;
    }
    sum += digit;
  }
  return sum % 10 == 0 ? null : BankCardProblem.checksum;
}

/// 学校登记的卡号 [registered] 是不是 [number] 这张卡。学校回的卡号若带掩码
/// （如 `6217****1234`），只能比末四位。
bool sameBankCard(String registered, String number) {
  if (RegExp(r'^\d+$').hasMatch(registered)) return registered == number;
  final digits = registered.replaceAll(RegExp(r'\D'), '');
  return digits.length >= 4 &&
      number.endsWith(digits.substring(digits.length - 4));
}

/// 银校转账单笔上限，以及转入后余额的上限，单位分。照网页。
const bankTopUpCap = 100000;

/// 挂失、解挂页上的这张卡：谁的、现在什么状态。
class CardHolder {
  const CardHolder({required this.serial, required this.name, required this.status});

  /// 读 `openCardReportLoss`／`openCardsolutionHang` 的 `data`。
  factory CardHolder.fromJson(Map<String, dynamic> body) {
    final data = body['data'];
    String field(String key) {
      final value = data is Map ? data[key] : null;
      if (value is! String || value.isEmpty) {
        throw FormatException('挂失页没有 $key：${describeJsonShape(body)}');
      }
      return value;
    }

    return CardHolder(
      serial: field('idserial'),
      name: field('username'),
      status: field('accstatusStr'),
    );
  }

  final String serial;

  /// 挂失、解挂请求都要带姓名，网页从这里取。
  final String name;

  /// 学校给的状态文字（「正常」「挂失」等），原样显示。
  final String status;

  /// 已经挂失了。学校只给文字不给代码，按文字认。
  bool get lost => status.contains('挂失');
}

/// 一种付款方式的消费限额，单位分。
class Quota {
  const Quota({required this.perPayment, required this.daily});

  final int perPayment;
  final int daily;
}

/// 实体卡与校园码各自的限额。没开通的那一样为 null。
class CardQuotas {
  const CardQuotas({required this.serial, this.card, this.cardId, this.code, this.codeId});

  /// 读 `openQrcodeQuotaModify` 的 `data`：`haveCard`／`haveQrcode` 是 `"1"` 才有那一
  /// 样，金额是「30.00」这样的元。
  factory CardQuotas.fromJson(Map<String, dynamic> body) {
    final data = body['data'];
    if (data is! Map) {
      throw FormatException('限额页的 data：${describeJsonShape(body)}');
    }
    Quota quota(String prefix) => Quota(
          perPayment: parseYuan('${data['${prefix}maxconsamt']}'),
          daily: parseYuan('${data['${prefix}maxconstolamt']}'),
        );
    final hasCard = data['haveCard'] == '1';
    final hasCode = data['haveQrcode'] == '1';
    return CardQuotas(
      serial: '${data['idserial']}',
      card: hasCard ? quota('card') : null,
      cardId: hasCard ? '${data['cardid']}' : null,
      code: hasCode ? quota('qrcode') : null,
      codeId: hasCode ? '${data['qrcodeid']}' : null,
    );
  }

  final String serial;
  final Quota? card;
  final String? cardId;
  final Quota? code;
  final String? codeId;
}

/// 限额上限，单位分：网页不许超过 10000 元。
const quotaCap = 1000000;
