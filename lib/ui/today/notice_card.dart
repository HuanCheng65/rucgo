import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/notice.dart';
import '../app_context.dart';
import '../format.dart';
import '../notices/notice_list_page.dart';
import '../notices/open_notice.dart';
import '../web_page.dart';

/// 「今天」页的通知公告卡片。
///
/// 卡片自己取数、自己失败。整页共用一次加载会让任意一个系统的故障拖垮其他卡片，
/// 而学校这几个系统的可用性彼此独立，没有理由绑在一起。
class NoticeCard extends StatefulWidget {
  const NoticeCard({super.key, required this.app});

  final AppContext app;

  /// 卡片上放几条。这是概览，不是列表——再多就该去「更多」那一页看。
  static const _preview = 5;

  @override
  State<NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<NoticeCard> {
  Loadable<NoticePage> _state = const Loading();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _state = const Loading());
    final next = await loadInto(
        () => widget.app.portal.notices(rows: NoticeCard._preview));
    if (mounted) setState(() => _state = next);
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final loaded = _state is Ready<NoticePage>;
    return RucCard(
      title: l10n.cardNotices,
      action: loaded
          ? RucTextButton(
              label: l10n.actionMore,
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => NoticeListPage(app: widget.app),
                ),
              ),
            )
          : null,
      child: switch (_state) {
        Loading() => RucMessage.loading(),
        NeedsLogin(system: final system) => RucMessage(
            text: l10n.stateNeedsLogin(system.provider.label(l10n)),
            actionLabel: l10n.actionLogin,
            onAction: () => _signIn(system),
          ),
        Failed(error: final error) => RucMessage(
            text: l10n.stateFailed,
            detail: '$error',
            actionLabel: l10n.actionRetry,
            onAction: _load,
          ),
        Ready(value: final page) when page.items.isEmpty =>
          RucMessage(text: l10n.noticesEmpty),
        Ready(value: final page) => Column(
            children: [
              for (final notice in page.items)
                RucCompactRow(
                  title: notice.title,
                  trailing: formatMomentShort(l10n, notice.publishedAt),
                  badge: notice.pinned ? l10n.noticePinned : null,
                  marked: !notice.read,
                  onTap: () => openNotice(context, widget.app, notice),
                ),
            ],
          ),
      },
    );
  }
}
