/// 学校能力共用的：取数口子、错误换成能力层的错误码、日期写法。
library;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException, ProviderListenable;

import '../../net/http_client.dart';
import '../../systems/reserve/reserve.dart';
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
  } on SessionExpired catch (e) {
    throw CapabilityError(CapabilityError.notSignedIn, '$e');
  } on AccessDenied catch (e) {
    throw CapabilityError(CapabilityError.notAvailable, e.reason);
  } on SystemClosed catch (e) {
    throw CapabilityError(CapabilityError.schoolError, e.message);
  } on ReserveRejected catch (e) {
    throw CapabilityError(CapabilityError.schoolError, e.message);
  } on DioException catch (e) {
    throw CapabilityError(CapabilityError.schoolError, e.message ?? '无法连接学校系统');
  } on FormatException catch (e) {
    throw CapabilityError(CapabilityError.schoolError, '学校系统返回的内容无法识别：${e.message}');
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
