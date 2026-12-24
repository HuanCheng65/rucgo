/// 通知、桌面小组件点开去哪。App 里的功能照服务页的那一份开（被应用代替了就开那个应用）；插件自己的页面登记在
/// [openRoutes]，通知里带 `OpenRoute(id)`。
library;

import 'package:flutter/widgets.dart';

import 'kernel.dart';

class RouteEntry {
  const RouteEntry(this.id, this.open);

  final String id;
  final Future<void> Function(BuildContext context, String? data) open;
}

String _id(RouteEntry entry) => entry.id;

const openRoutes = ListMethod<void, RouteEntry>(
  'app.routes@1',
  id: _id,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);
