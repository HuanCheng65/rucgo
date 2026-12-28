import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design/components.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/page.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/assistant.dart';
import '../../../../ui/failure.dart';
import '../../../../ui/today/tiles/tile_specs.dart' show TodayNav;
import '../past_chats.dart';
import 'day_break.dart';
import 'past_view.dart';

/// 不是 Remi Ally 开的一段对话（启用以前、停用期间的），从搜索、用量里点进来，只看。
class OldChatPage extends ConsumerStatefulWidget {
  const OldChatPage({super.key, required this.nav, required this.chat, required this.at});

  static Future<void> open(BuildContext context, TodayNav nav, {required String chat, required DateTime at}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => OldChatPage(nav: nav, chat: chat, at: at)));

  final TodayNav nav;
  final String chat;

  /// 点的是哪一问，打开后停在那里。
  final DateTime at;

  @override
  ConsumerState<OldChatPage> createState() => _OldChatPageState();
}

class _OldChatPageState extends ConsumerState<OldChatPage> {
  final _keys = <DateTime, GlobalKey>{};
  final _found = ValueNotifier<DateTime?>(null);
  late Future<PastChat?> _read = _load();

  GlobalKey _key(DateTime at) => _keys[at] ??= GlobalKey();

  Future<PastChat?> _load() async {
    await Future<void>.value();
    if (!mounted) return null;
    final chat = await ref.read(pastChatsProvider.notifier).read(widget.chat, l10n: L10n.of(context));
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final target = _key(widget.at).currentContext;
      if (!mounted || target == null) return;
      Scrollable.ensureVisible(target, alignment: 0.15);
      _found.value = widget.at;
    });
    return chat;
  }

  @override
  void dispose() {
    _found.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: chatDayName(l10n, widget.at, now: ref.read(assistantClockProvider)()),
        large: false,
        padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xxl),
        children: [
          FutureBuilder(
            future: _read,
            builder: (context, read) => RucSwitcher(
              child: switch (read) {
                AsyncSnapshot(:final error?) =>
                  RucFailure(error: error, onRetry: () => setState(() { _read = _load(); })),
                AsyncSnapshot(data: final chat?) =>
                  PastView(nav: widget.nav, placeKey: _key, found: _found, onSettled: () {}, only: chat),
                AsyncSnapshot(connectionState: ConnectionState.done) => RucMessage(text: l10n.chatHistoryNoMatch),
                _ => KeyedSubtree(key: const ValueKey('loading'), child: RucMessage.loading()),
              },
            ),
          ),
        ],
      ),
    );
  }
}
