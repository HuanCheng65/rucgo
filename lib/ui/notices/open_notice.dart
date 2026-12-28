import 'dart:async';
import 'dart:developer' show log;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/dependencies.dart';
import '../../state/portal.dart';
import '../../systems/portal/notice.dart';
import '../../systems/portal/portal_repository.dart';
import '../browser/browser.dart';
import 'notice_detail_page.dart';

/// 打开一条通知。
///
/// 正文在门户自己这里的，取详情接口原生渲染；指向站外的，只能内嵌网页打开——
/// 那是别人的站点，没有接口可用。这个判断只在这里做一次，列表页与卡片共用。
///
/// 站外的通知不经过详情接口，门户也就不知道它被看过；照网页的做法，打开的同时
/// 单独标一次已读，没标上过一会儿再标一次。
///
/// 还是没标上也不说：人已经看过了，手上的列表照样去掉未读标记，这件事没有要人做的。
Future<void> openNotice(BuildContext context, Notice notice) async {
  final external = notice.external;
  if (external != null) {
    final container = ProviderScope.containerOf(context);
    unawaited(_markRead(container.read(portalRepositoryProvider), notice.articleId));
    container.read(readNoticesProvider.notifier).add(notice.id);
    return openInApp(context, external, notice.title);
  }
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NoticeDetailPage(id: notice.id, title: notice.title),
    ),
  );
}

Future<void> _markRead(PortalRepository portal, int articleId) async {
  for (final wait in const [Duration.zero, Duration(seconds: 20)]) {
    if (wait > Duration.zero) await Future<void>.delayed(wait);
    try {
      return await portal.markNoticeRead(articleId);
    } on Object catch (error, stack) {
      log('通知 $articleId 没标上已读', name: 'notices', error: error, stackTrace: stack);
    }
  }
}
