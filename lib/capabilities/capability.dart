/// RUCGo 能力层：给程序用的正式接口，夹在学校系统层（lib/systems）与使用方之间。
///
/// 迷你应用、Remi、以后的内置页面都只调这里，互相不依赖（2026-12-11 Echo 定：能力
/// 绝不能复用或绑定 Remi 的工具，否则改工具时应用全坏）。规则见「RUCGo 能力层接口
/// 草案」：
/// - 名字是「领域.名词.动作」，调用时写版本 `@1`。加字段不升版本，删字段、改含义、
///   改参数才升；旧版本至少保留一个学期。
/// - 返回结构化 JSON：时间是 ISO 字符串，金额是分，地点给编号和名字。拼句子是使用方
///   的事。
/// - 后果等级与权限范围写在能力上，确认卡与授权都读这一份。
library;

import 'dart:async';

import '../actions/consequence.dart';

export '../actions/consequence.dart';

/// 能力调用失败。错误码只用下面这几个，使用方据此分支；[message] 带上原文。
class CapabilityError implements Exception {
  const CapabilityError(this.code, [this.message = '', this.permission]);

  /// 用户没登录或登录失效。
  static const notSignedIn = 'not_signed_in';

  /// 登录还在，但统一身份认证要先做二次验证（微信或短信），要用户去 App 里过一次。
  static const needsVerification = 'needs_verification';

  /// 连不上：没网、域名解析不了、超时、连接被断。对方回了话（哪怕是 500）不算。
  static const network = 'network';

  /// 这个身份没有这项，或这台设备做不到。
  static const notAvailable = 'not_available';

  /// 学校系统报错或维护中。
  static const schoolError = 'school_error';

  /// 用户在确认卡或系统授权框上拒绝。
  static const declined = 'declined';

  /// 用户没有允许这项权限（[permission] 是哪一项）。api 1 的应用不认识它，收到的是 [declined]。
  static const notPermitted = 'not_permitted';

  /// 调用方没声明这个权限。
  static const denied = 'denied';

  /// 调用太频。
  static const limited = 'limited';

  /// 这个版本已下线。
  static const retired = 'retired';

  /// 没有这个能力，或参数不对。
  static const invalid = 'invalid';

  /// 能力自己出了意外（不是学校系统的错）。
  static const failed = 'failed';

  final String code;
  final String message;

  /// [notPermitted] 时是哪一项，如 `sms`、`school:lib.ruc.edu.cn`。
  final String? permission;

  Map<String, Object?> toJson() => {'code': code, 'message': message, 'permission': ?permission};

  @override
  String toString() => message.isEmpty ? code : '$code: $message';
}

/// 谁在调：迷你应用、Remi 或内置页面。能力据此分开存储、计次、核对权限。
abstract interface class CapabilityCaller {
  /// 稳定的编号，如 `app:parcels`、`remi`。存储按它分开。
  String get id;

  /// 给人看的名字，确认卡上用。
  String get name;

  /// 声明过且用户同意的权限范围，如 `sms:read`、`store`。
  Set<String> get scopes;

  /// 办理类每次调用前问用户。[summary] 是能力自己写的一句「要做什么」。
  Future<bool> confirm(Capability capability, String summary);
}

typedef CapabilityRun = Future<Object?> Function(CapabilityCaller caller, Map<String, Object?> args);

class Capability {
  const Capability({
    required this.name,
    required this.version,
    required this.consequence,
    required this.scope,
    required this.description,
    required this.run,
    this.ready,
    this.summarize,
    this.verb = '确定',
    this.destructive = false,
  });

  /// 如 `store.get`，不带版本。
  final String name;
  final int version;
  final Consequence consequence;

  /// 权限范围，如 `store`、`sms:read`、`academic:read`。
  final String scope;

  /// 一句话说明，进开发文档与 Remi 做应用时看的能力说明。
  final String description;

  final CapabilityRun run;

  /// 问用户要权限之前先看这件事现在做不做得到，做不到就抛 [CapabilityError]：没有添加邮箱的人不该被问能不能读邮件。
  final Future<void> Function()? ready;

  /// 办理类在确认卡上写的那句「要做什么」。可以先去学校系统取名字（不能信调用方给的说法）。
  final FutureOr<String> Function(Map<String, Object?> args)? summarize;

  /// 确认卡上那个按钮写的动作，如「预约」「提交」。
  final String verb;

  /// 取消、挂失、撤回这类：确认键用红字，见 design/dialogs.dart 的 showRucConfirm。
  final bool destructive;

  String get id => '$name@$version';
}

/// 参数取值的小工具：类型不对统一报 [CapabilityError.invalid]。
extension CapabilityArgs on Map<String, Object?> {
  T need<T>(String key) => switch (this[key]) {
        final T v => v,
        _ => throw CapabilityError(CapabilityError.invalid, '缺少参数 $key 或类型不对'),
      };

  T? maybe<T>(String key) => switch (this[key]) {
        null => null,
        final T v => v,
        _ => throw CapabilityError(CapabilityError.invalid, '参数 $key 类型不对'),
      };
}

const _emitKey = #capabilityEmit;

/// 能力执行途中往调用它的应用送一段（ai.generate 流式的字）。不是从迷你应用调的（Remi、
/// 后台）为空。
void Function(Object? data)? capabilityEmit() => Zone.current[_emitKey] as void Function(Object?)?;

/// 在 [body] 里调的能力用 [emit] 往外送。
R withCapabilityEmit<R>(void Function(Object? data) emit, R Function() body) =>
    runZoned(body, zoneValues: {_emitKey: emit});
