import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../l10n/l10n.dart';
import '../../state/portal.dart';
import '../async_view.dart';
import '../format.dart';
import '../notices/notice_list_page.dart';
import '../notices/open_notice.dart';

/// 「今天」页的通知公告卡片。
///
/// 卡片自己取数、自己失败。整页共用一次加载会让任意一个系统的故障拖垮其他卡片，
/// 而学校这几个系统的可用性彼此独立，没有理由绑在一起。
class NoticeCard extends ConsumerWidget {
  const NoticeCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final state = ref.watch(noticePreviewProvider);
    return RucCard(
      title: l10n.cardNotices,
      action: state.showsValue
          ? RucTextButton(
              label: l10n.actionMore,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const NoticeListPage(),
                ),
              ),
            )
          : null,
      child: RucAsync(
        value: state,
        onRetry: () => ref.invalidate(noticePreviewProvider),
        data: (page) => page.items.isEmpty
            ? RucMessage(text: l10n.noticesEmpty)
            : Column(
                children: [
                  for (final notice in page.items)
                    RucCompactRow(
                      title: notice.title,
                      trailing: formatMomentShort(l10n, notice.publishedAt),
                      badge: notice.pinned ? l10n.noticePinned : null,
                      marked: !notice.read,
                      onTap: () => openNotice(context, notice),
                    ),
                ],
              ),
      ),
    );
  }
}
