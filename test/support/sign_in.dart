import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';

/// 交上去了没等到回应。
DioException noReply() => DioException(requestOptions: RequestOptions(path: '/submit'), type: DioExceptionType.receiveTimeout);

/// 登录页的替身：测试里打不开网页视图。替身仓库抛 SessionExpired 之前置 [expect]，接着推上来的
/// 那一页（登录页）立刻以「登录完成」关掉，画都没画。
class SignInDone extends NavigatorObserver {
  bool expect = false;

  /// 登录过几次。
  int count = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!expect) return;
    expect = false;
    count++;
    scheduleMicrotask(() => navigator!.pop(true));
  }
}
