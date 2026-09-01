import 'package:flutter/material.dart';

import '../../systems/portal/notice.dart';
import '../app_context.dart';
import '../web_page.dart';
import 'notice_detail_page.dart';

/// 打开一条通知。
///
/// 正文在门户自己这里的，取详情接口原生渲染；指向站外的，只能内嵌网页打开——
/// 那是别人的站点，没有接口可用。这个判断只在这里做一次，列表页与卡片共用。
Future<void> openNotice(BuildContext context, AppContext app, Notice notice) {
  final external = notice.external;
  if (external != null) return openInApp(context, app, external, notice.title);
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          NoticeDetailPage(app: app, id: notice.id, title: notice.title),
    ),
  );
}
