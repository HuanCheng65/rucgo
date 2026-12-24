import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../update/whats_new.dart';
import '../assistant/assistant_settings_page.dart';
import '../entries.dart';
import 'whats_new_view.dart';

/// 关于页的「本次更新」：与更新面板同一套磁贴，点开一项后底部多一个直接打开它的按钮。
Future<void> showWhatsNewSheet(BuildContext context, {required WhatsNew content, required String version}) =>
    showRucSheet<void>(
      context: context,
      builder: (_) => _WhatsNewSheet(content: content, version: version, host: context),
    );

class _WhatsNewSheet extends ConsumerStatefulWidget {
  const _WhatsNewSheet({required this.content, required this.version, required this.host});

  final WhatsNew content;
  final String version;

  /// 弹出面板的那一页。面板关上以后从它打开功能。
  final BuildContext host;

  @override
  ConsumerState<_WhatsNewSheet> createState() => _WhatsNewSheetState();
}

class _WhatsNewSheetState extends ConsumerState<_WhatsNewSheet> {
  final _controller = WhatsNewController();

  /// 按钮上的字与点了做什么。收起的那一段动画里照旧显示它。
  ({String label, void Function(BuildContext) open})? _last;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  ({String label, void Function(BuildContext) open})? _target(L10n l10n, int? page) {
    if (page == null || page >= widget.content.features.length) return null;
    final id = widget.content.features[page].open;
    if (id == null) return null;
    if (id == 'remi') return (label: l10n.updateOpenRemi, open: AssistantSettingsPage.open);
    final feature = ref.watch(appEntriesProvider).feature(id);
    return feature == null ? null : (label: l10n.updateOpenFeature(feature.label(l10n)), open: feature.open);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return ValueListenableBuilder(
      valueListenable: _controller,
      builder: (context, page, _) {
        final target = _target(l10n, page);
        if (target != null) _last = target;
        final shown = _last;
        return PopScope(
          canPop: page == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _controller.close();
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: RucSheetFrame(
                  title: l10n.aboutReleaseNotes,
                  titleSuffix: TextSpan(children: [
                    const WidgetSpan(child: SizedBox(width: Gap.s)),
                    TextSpan(text: widget.version, style: context.type.figureS),
                  ]),
                  back: (shown: page != null, onTap: _controller.close),
                  body: WhatsNewView(
                    content: widget.content,
                    image: (path) => AssetImage('${WhatsNew.assetDir}/$path'),
                    controller: _controller,
                  ),
                ),
              ),
              RucExpand(
                open: target != null,
                builder: (_) => Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.l, Gap.s),
                  child: RucButton(
                    label: shown?.label ?? '',
                    primary: true,
                    onPressed: shown == null
                        ? null
                        : () {
                            Navigator.of(context).pop();
                            shown.open(widget.host);
                          },
                  ),
                ),
              ),
              const SizedBox(height: Gap.s),
            ],
          ),
        );
      },
    );
  }
}
