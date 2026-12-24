import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion_kit.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../state/portal.dart';

import '../../systems/portal/notice.dart';
import '../browser/browser.dart';
import 'notice_detail_page.dart';

/// 打开一条通知。
///
/// 正文在门户自己这里的，取详情接口原生渲染；指向站外的，只能内嵌网页打开——
/// 那是别人的站点，没有接口可用。这个判断只在这里做一次，列表页与卡片共用。
///
/// 站外的通知不经过详情接口，门户也就不知道它被看过；照网页的做法，打开的同时
/// 单独标一次已读。
Future<void> openNotice(BuildContext context, Notice notice) async {
  final external = notice.external;
  if (external != null) {
    final container = ProviderScope.containerOf(context);
    final messenger = ScaffoldMessenger.of(context);
    final failed = L10n.of(context).noticeMarkReadFailed;
    final marking = container
        .read(portalRepositoryProvider)
        .markNoticeRead(notice.articleId);
    await openInApp(context, external, notice.title);
    try {
      await marking;
    } catch (_) {
      // 这里是唯一知道「标已读」失败的地方：说一声，不让它悄悄过去。网页本身
      // 已经看完了，没有别的可补救。
      messenger.showRucSnackBar(failed);
      rethrow;
    }
    container.read(readNoticesProvider.notifier).add(notice.id);
    return;
  }
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NoticeDetailPage(id: notice.id, title: notice.title),
    ),
  );
}
