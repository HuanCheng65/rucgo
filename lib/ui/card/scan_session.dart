import 'package:flutter/foundation.dart';

import '../../systems/smartcard/smartcard.dart';

/// 扫一扫走到哪一步。
enum ScanStage {
  /// 相机开着，等码。
  scanning,

  /// 认出了一个码，还没交（可能在等系统验证）。
  locked,

  /// 交上去了，等学校回话。
  submitting,

  /// 超过单笔限额，等输支付密码。
  password,

  /// 学校说成了（付款、签到、开阀、绑盘）。
  done,

  /// 学校说没成，没有扣款。
  declined,

  /// 没收到回话或回话认不出。钱可能已经扣了，也可能没有。
  unknown,

  /// 学校要转到一个没见过的网页继续。
  web,
}

/// 扫一扫的流程，与界面无关，可以单独测。
///
/// 最要紧的是「一个码只交一次」：相机每秒会报好几次同一个码，只认扫描中的第一个；
/// 交上去以后任何失败都不重发——超时之类说不清学校有没有受理，重发就可能扣两次
/// 钱。支付密码也只试一次，与网页一致。
class ScanSession extends ChangeNotifier {
  ScanSession({required this.submit, required this.payWithPassword});

  final Future<ScanOutcome> Function(String code) submit;
  final Future<PasswordPayOutcome> Function(String qrcode, String password) payWithPassword;

  ScanStage _stage = ScanStage.scanning;
  ScanStage get stage => _stage;

  String? _code;

  /// 交码后学校的回话。
  ScanOutcome? get outcome => _outcome;
  ScanOutcome? _outcome;

  /// 是输了密码才付成的：回话里没有金额。
  bool get paidWithPassword => _paidWithPassword;
  bool _paidWithPassword = false;

  /// 没成时学校给的原因。
  String? get message => _message;
  String? _message;

  /// [ScanStage.unknown] 时是什么出了错。
  Object? get error => _error;
  Object? _error;

  void _go(ScanStage stage) {
    _stage = stage;
    notifyListeners();
  }

  /// 相机报上来一个码。只认扫描中的第一个；认了返回真。
  bool detect(String code) {
    if (_stage != ScanStage.scanning) return false;
    _code = code;
    _go(ScanStage.locked);
    return true;
  }

  /// 认出码之后不交了（系统验证被取消），接着扫。
  void release() {
    if (_stage != ScanStage.locked) throw StateError('只有认出码、还没交的时候能放开，现在是 $_stage');
    _code = null;
    _go(ScanStage.scanning);
  }

  /// 把认出的码交上去。
  Future<void> send() async {
    if (_stage != ScanStage.locked) throw StateError('只有认出码、还没交的时候能交，现在是 $_stage');
    _go(ScanStage.submitting);
    try {
      final outcome = await submit(_code!);
      _outcome = outcome;
      if (!outcome.success) {
        _message = outcome.message;
        _go(ScanStage.declined);
      } else if (outcome.needsPassword) {
        _go(ScanStage.password);
      } else if (outcome.continueAt?.isNotEmpty ?? false) {
        _go(ScanStage.web);
      } else {
        _go(ScanStage.done);
      }
    } catch (e) {
      _error = e;
      _go(ScanStage.unknown);
    }
  }

  /// 输完支付密码，完成付款。
  Future<void> pay(String password) async {
    if (_stage != ScanStage.password) throw StateError('不在输密码这一步，现在是 $_stage');
    // 先取码再发：取不到时什么都没发出去，也就没有扣款，照实说没成。
    final String qrcode;
    try {
      qrcode = _outcome!.passwordQrcode;
    } on FormatException catch (e) {
      _message = e.message;
      _go(ScanStage.declined);
      return;
    }
    _go(ScanStage.submitting);
    try {
      final result = await payWithPassword(qrcode, password);
      if (result.success) {
        _paidWithPassword = true;
        _go(ScanStage.done);
      } else {
        _message = result.message;
        _go(ScanStage.declined);
      }
    } catch (e) {
      _error = e;
      _go(ScanStage.unknown);
    }
  }

  /// 没成以后再扫一个。
  void rescan() {
    if (_stage != ScanStage.declined) throw StateError('只有没成的时候能重新扫，现在是 $_stage');
    _code = null;
    _outcome = null;
    _message = null;
    _go(ScanStage.scanning);
  }
}

/// 在流水里找到刚付的那一笔：同一台收银机、同样的金额、前后三分钟内。对不上就是
/// 没有，不拿「最新一条」顶——那可能是别处的一笔。
Trade? paidTrade(ScanOutcome outcome, List<Trade> trades) {
  final terminal = outcome.terminal, amount = outcome.amount, at = outcome.paidAt;
  if (terminal == null || amount == null || at == null) return null;
  for (final trade in trades) {
    if (trade.terminal == terminal &&
        trade.amount == -amount &&
        trade.at.difference(at).abs() <= const Duration(minutes: 3)) {
      return trade;
    }
  }
  return null;
}
