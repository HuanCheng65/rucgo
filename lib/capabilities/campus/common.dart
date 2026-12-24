/// 学校能力共用的：取数口子、错误换成能力层的错误码、日期写法。
library;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException, ProviderListenable, ProviderOrFamily;

import '../../actions/campus.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../systems/activities/activity.dart' show CampusRefusal;
import '../../systems/booking/booking.dart' show BookingRejected;
import '../../systems/evaluation.dart' show EmptyQuestionnaire;
import '../../systems/graduate/evaluation.dart' show GsappRejected;
import '../../systems/repair/repair.dart' show RepairRejected, UnsupportedRepairForm;
import '../../systems/reserve/reserve.dart';
import '../../systems/smartcard/smartcard.dart' show SmartcardRefused;
import '../../systems/undergraduate/evaluation.dart' show JwRejected;
import '../../systems/visitor/visitor.dart' show VisitorFailure;
import '../capability.dart';

/// 学校数据从应用已有的 provider 取：与各页面共用缓存与登录态，取过的不再取。前台给界面的
/// 容器；后台（App 没开着）用到时才登录、建一个容器。
class CampusData {
  CampusData(this._container);

  final Future<ProviderContainer> Function() _container;

  /// 每次挂一个监听再读、读完就撤：autoDispose 的那些没人监听时会在取数途中被回收。
  Future<T> get<T>(ProviderListenable<Future<T>> provider) async {
    final container = await _container();
    final sub = container.listen(provider, (_, _) {});
    try {
      return await sub.read();
    } finally {
      sub.close();
    }
  }

  Future<T> read<T>(ProviderListenable<T> provider) async => (await _container()).read(provider);

  /// 一次要读好几处、边看边等的。
  Future<T> withContainer<T>(Future<T> Function(ProviderContainer container) run) async => run(await _container());

  /// 让这些数据作废，下次用到时重取。
  Future<void> invalidate(List<ProviderOrFamily> stale) async {
    final container = await _container();
    stale.forEach(container.invalidate);
  }

  /// 办一件事，把失败换成能力层的错误码。经过 CampusActions 的由它让各页面重取；一次办好几件、
  /// 办完才重取一次的，用 [stale] 列出来。
  Future<T> change<T>(Future<T> Function() run, {List<ProviderOrFamily> stale = const []}) => school(() async {
        try {
          return await run();
        } on DioException catch (e) {
          // 请求发出去了、答复没回来：不知道办成没有，照实说，免得应用让用户再交一次。
          if (_unanswered.contains(e.type)) {
            throw const CapabilityError(CapabilityError.schoolError, '学校系统没有答复，这次操作可能已经生效，请先查看记录');
          }
          rethrow;
        } finally {
          await invalidate(stale);
        }
      });

  static const _unanswered = {DioExceptionType.receiveTimeout, DioExceptionType.sendTimeout, DioExceptionType.unknown};
}

/// 调学校系统，把各种失败换成能力层的错误码，学校的原话照带。
Future<T> school<T>(Future<T> Function() run) async {
  try {
    return await run();
  } on ProviderException catch (e) {
    // provider 把取数时的异常包了一层，拆开再按下面的规则换。
    final inner = e.exception;
    return school(() => Future.error(inner, e.stackTrace));
  } on CapabilityError {
    rethrow;
  } on SecondFactorRequired catch (e) {
    throw CapabilityError(CapabilityError.needsVerification, '统一身份认证要先做二次验证：$e');
  } on SessionExpired catch (e) {
    throw CapabilityError(CapabilityError.notSignedIn, '$e');
  } on AccessDenied catch (e) {
    throw CapabilityError(CapabilityError.notAvailable, e.reason);
  } on OffCampusBlocked catch (e) {
    throw CapabilityError(CapabilityError.network, '$e');
  } on SystemClosed catch (e) {
    throw CapabilityError(CapabilityError.schoolError, e.message);
  } on ReserveRejected catch (e) {
    throw CapabilityError(CapabilityError.schoolError, e.message);
  } on BookingRejected catch (e) {
    throw CapabilityError(e.throttled ? CapabilityError.limited : CapabilityError.schoolError, _said(e.message, e.code));
  } on CampusRefusal catch (e) {
    throw CapabilityError(CapabilityError.schoolError, _said(e.message, e.code));
  } on VisitorFailure catch (e) {
    throw CapabilityError(CapabilityError.schoolError, _said(e.message, e.code));
  } on JwRejected catch (e) {
    throw CapabilityError(CapabilityError.schoolError, _said(e.message, e.code));
  } on GsappRejected catch (e) {
    throw CapabilityError(CapabilityError.schoolError, _said(e.message, e.code));
  } on RepairRejected catch (e) {
    throw CapabilityError(CapabilityError.schoolError, _said(e.message, null));
  } on SmartcardRefused catch (e) {
    throw CapabilityError(CapabilityError.schoolError, _said(e.message, null));
  } on UnsupportedRepairForm catch (e) {
    throw CapabilityError(CapabilityError.notAvailable, '这张报修表要在网页上填：${e.reason}');
  } on EmptyQuestionnaire {
    throw const CapabilityError(CapabilityError.notAvailable, '学校没有给这门课配置评价问卷');
  } on DioException catch (e) {
    throw CapabilityError(CapabilityError.schoolError, e.message ?? '无法连接学校系统');
  } on FormatException catch (e) {
    throw CapabilityError(CapabilityError.schoolError, '学校系统返回的内容无法识别：${e.message}');
  } on ActionRefused catch (e) {
    throw CapabilityError(switch (e.kind) {
      RefusalKind.arguments => CapabilityError.invalid,
      RefusalKind.state => CapabilityError.schoolError,
      RefusalKind.elsewhere => CapabilityError.notAvailable,
    }, '$e');
  } on ActionStopped catch (e) {
    throw CapabilityError(CapabilityError.declined, '$e');
  } on ActionDeclined catch (e) {
    throw CapabilityError(CapabilityError.declined, '$e');
  } on StateError catch (e) {
    // 取数层用 StateError 说「这个身份没有这一项」（比如研究生查本科考试）。
    throw CapabilityError(CapabilityError.notAvailable, e.message);
  } on Exception {
    // 别的异常原文多半是给开发者看的（类名、堆栈），不交给应用显示。
    throw const CapabilityError(CapabilityError.schoolError, '暂时无法取得学校数据');
  } on UnimplementedError {
    // 取数用的依赖没装上（后台容器缺了某一项）：对应用来说就是这一项现在拿不到。
    throw const CapabilityError(CapabilityError.notAvailable, '暂时无法取得学校数据');
  }
}

/// 学校的原话；没给话时带上它的代码。
String _said(String message, Object? code) =>
    message.trim().isNotEmpty ? message.trim() : '学校系统没有说明原因${code == null ? '' : '（$code）'}';

String two(int n) => n.toString().padLeft(2, '0');

/// 只有日期：YYYY-MM-DD。
String ymd(DateTime d) => '${d.year}-${two(d.month)}-${two(d.day)}';

/// 带时刻的本地时间：YYYY-MM-DDTHH:mm:ss（不带时区，就是北京时间）。
String local(DateTime d) => '${ymd(d)}T${two(d.hour)}:${two(d.minute)}:${two(d.second)}';

/// 距零点的时长写成 HH:mm。
String hm(Duration t) => '${two(t.inHours)}:${two(t.inMinutes % 60)}';

/// 参数里的日期（YYYY-MM-DD），没给用 [fallback]。
DateTime dateArg(Map<String, Object?> a, String key, DateTime Function() fallback) {
  final raw = a[key];
  if (raw == null) return fallback();
  final d = raw is String ? DateTime.tryParse(raw) : null;
  if (d == null) throw CapabilityError(CapabilityError.invalid, '$key 要是 YYYY-MM-DD');
  return DateTime(d.year, d.month, d.day);
}

/// 参数里的月份（YYYY-MM），没给是这个月。
DateTime monthArg(Map<String, Object?> a, [String key = 'month']) {
  final raw = a[key];
  final now = DateTime.now();
  if (raw == null) return DateTime(now.year, now.month);
  final m = raw is String ? RegExp(r'^(\d{4})-(\d{1,2})$').firstMatch(raw) : null;
  if (m == null) throw CapabilityError(CapabilityError.invalid, '$key 要是 YYYY-MM');
  return DateTime(int.parse(m[1]!), int.parse(m[2]!));
}

DateTime today() {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}

CapabilityError invalid(String message) => CapabilityError(CapabilityError.invalid, message);

/// 参数和学校此刻的情况对不上（已被约走、已经报过名）。
CapabilityError refused(String message) => CapabilityError(CapabilityError.schoolError, message);

/// 参数里的一组文字，没给为空。
List<String> textsArg(Map<String, Object?> a, String key) {
  final raw = a[key];
  if (raw == null) return const [];
  if (raw is! List || raw.any((v) => v is! String)) throw invalid('$key 要是文字的数组');
  return [for (final v in raw) (v as String).trim()];
}

/// 参数里的一组对象。
List<Map<String, Object?>> objectsArg(Map<String, Object?> a, String key) {
  final raw = a[key];
  if (raw is! List || raw.isEmpty || raw.any((v) => v is! Map)) throw invalid('$key 要是对象的数组，至少一项');
  return [for (final v in raw) (v as Map).cast<String, Object?>()];
}

/// 参数里的对象，没给为空的。
Map<String, Object?> objectArg(Map<String, Object?> a, String key) => switch (a[key]) {
      null => const {},
      final Map<Object?, Object?> m => m.cast<String, Object?>(),
      _ => throw invalid('$key 要是对象'),
    };

/// 参数里的时刻 HH:mm。
Duration timeArg(Map<String, Object?> a, String key) {
  final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(a.need<String>(key));
  final h = m == null ? 99 : int.parse(m[1]!), min = m == null ? 99 : int.parse(m[2]!);
  if (h > 24 || min > 59) throw invalid('$key 要是 HH:mm');
  return Duration(hours: h, minutes: min);
}

/// 确认卡上的日子：12月23日 周三。
String dayText(DateTime d) => '${d.month}月${d.day}日 ${const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][d.weekday - 1]}';
