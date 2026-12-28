import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'browser.dart';

/// 浏览器收起以后浮在应用界面上的胶囊：当前标签页的标题与域名、标签页数、关闭全部。
/// 点它回到浏览器，页面原样还在。× 就在旁边，容易误碰，关掉以后几秒内能撤销。
///
/// 只在应用外壳是最上面一页时出现：压在面板、对话框、二级页上会挡住它们的按钮。
class BrowserPill extends ConsumerStatefulWidget {
  const BrowserPill({super.key});

  @override
  ConsumerState<BrowserPill> createState() => _BrowserPillState();
}

class _BrowserPillState extends ConsumerState<BrowserPill> {
  /// 最后一次的样子：全部关掉以后标签页已经没了，淡出的途中还照它画。
  Widget? _pill;

  @override
  Widget build(BuildContext context) {
    final browser = ref.watch(browserProvider);
    final current = ModalRoute.isCurrentOf(context) ?? true;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return ListenableBuilder(
      listenable: browser,
      builder: (context, _) {
        final tab = browser.active;
        final shown = tab != null && !browser.presented && current && !keyboard;
        return IgnorePointer(
          ignoring: !shown,
          child: AnimatedSlide(
            offset: shown || Motion.reduced(context)
                ? Offset.zero
                : const Offset(0, 0.4),
            duration: shown ? Motion.enter : Motion.exit,
            curve: shown ? Motion.enterCurve : Motion.exitCurve,
            child: AnimatedOpacity(
              opacity: shown ? 1 : 0,
              duration: shown ? Motion.enter : Motion.exit,
              curve: shown ? Motion.enterCurve : Motion.exitCurve,
              child: tab == null
                  ? _pill ?? const SizedBox.shrink()
                  : _pill = _Pill(
                      title: tab.title,
                      host: tab.url.host,
                      count: browser.tabs.length,
                      onTap: () => returnToBrowser(context, browser),
                      onCloseAll: () => closeTabs(
                        ScaffoldMessenger.of(context),
                        L10n.of(context),
                        browser,
                        browser.tabs,
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.title,
    required this.host,
    required this.count,
    required this.onTap,
    required this.onCloseAll,
  });

  final String title;
  final String host;
  final int count;
  final VoidCallback onTap;
  final VoidCallback onCloseAll;

  static const _height = 52.0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return Semantics(
      button: true,
      label: l10n.webReturn,
      child: RucPressScale(
        scale: 0.96,
        child: GestureDetector(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: GlassContainer(
              useOwnLayer: true,
              quality: floatingGlassQuality,
              settings: floatingGlassSettings(context),
              height: _height,
              shape: const LiquidRoundedSuperellipse(borderRadius: _height / 2),
              child: Padding(
                padding: const EdgeInsets.only(left: Gap.l, right: Gap.xs),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.rowTitle,
                          ),
                          Text(
                            host,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.rowMeta,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: Gap.m),
                    RucSwitcher(
                      fast: true,
                      resize: true,
                      alignment: Alignment.center,
                      child: count > 1
                          ? Text(
                              l10n.webTabCount(count),
                              key: ValueKey(count),
                              style: context.type.rowMeta,
                            )
                          : const SizedBox.shrink(),
                    ),
                    IconButton(
                      tooltip: l10n.webCloseAllTabs,
                      onPressed: onCloseAll,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
