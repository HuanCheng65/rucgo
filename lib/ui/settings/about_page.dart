import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/developer_mode.dart';
import '../../state/settings.dart';
import '../../update/release_notes.dart';
import '../../update/update_provider.dart';
import '../../update/update_state.dart';
import '../../update/whats_new.dart';
import '../update/release_notes_view.dart';
import '../update/update_sheet.dart';
import '../update/whats_new_sheet.dart';
import 'debug_page.dart';
import 'settings_widgets.dart';

/// 打进包里的这一版的分组更新说明（`docs/release-notes/<版本名>.md`）。没有这份文件
/// 或一组也读不出来时是空表，关于页就不放「本次更新」。
final currentReleaseNotesProvider = FutureProvider<List<ReleaseNoteSection>>((
  ref,
) async {
  final info = await ref.watch(appVersionProvider.future);
  try {
    return ReleaseNoteSection.parseMarkdown(
      await rootBundle.loadString(releaseNotesAsset(info.version)),
    );
  } on FlutterError {
    return const [];
  }
}, name: 'currentReleaseNotes');

/// 打进包里的图文版更新说明。这一版没做图文版时为 null，「本次更新」显示文字版。
final currentWhatsNewProvider = FutureProvider<WhatsNew?>((ref) async {
  final info = await ref.watch(appVersionProvider.future);
  return WhatsNew.parseBundled(await rootBundle.loadString(WhatsNew.asset), version: info.version);
}, name: 'currentWhatsNew');

/// 关于：图标、名称、版本，下面是检查更新与「接收测试版更新」，再一组「本次更新」、「数据说明」与「开源许可」；开了
/// 开发者模式时最下面单独一组「调试」。
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  /// 有图文版就弹图文版，没有的弹分组的文字版。
  void _openNotes(
    BuildContext context, {
    required String version,
    required List<ReleaseNoteSection> notes,
    required WhatsNew? whatsNew,
  }) {
    if (whatsNew != null) {
      showWhatsNewSheet(context, content: whatsNew, version: version);
      return;
    }
    showRucSheet<void>(
      context: context,
      builder: (_) => RucSheetFrame(
        title: L10n.of(context).aboutReleaseNotes,
        titleSuffix: TextSpan(
          children: [
            const WidgetSpan(child: SizedBox(width: Gap.s)),
            TextSpan(
              text: version,
              style: context.type.figureS,
            ),
          ],
        ),
        children: [ReleaseNotesView(sections: notes)],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final info = ref.watch(appVersionProvider).value;
    final notes = ref.watch(currentReleaseNotesProvider).value ?? const [];
    final whatsNew = ref.watch(currentWhatsNewProvider).value;
    // 版本名带着提交号（0.1.0-alpha.1+3f2a1c9）；版本号由版本名算出，不再显示。
    final version = info == null ? null : l10n.aboutVersion(info.version);

    return Scaffold(
      body: RucPage(
        title: l10n.settingsAbout(l10n.appTitle),
        large: false,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          const SizedBox(height: Gap.l),
          Center(
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(Radii.card),
              child: Image.asset(_icon, width: 84, height: 84),
            ),
          ),
          const SizedBox(height: Gap.m),
          Center(child: Text(l10n.appTitle, style: t.heading)),
          const SizedBox(height: Gap.xs),
          Center(
            child: _VersionLabel(
              child: RucSwitcher(
                child: Text(
                  version ?? '',
                  key: ValueKey(version),
                  style: t.rowMeta.copyWith(color: c.textSecondary),
                ),
              ),
            ),
          ),
          const SizedBox(height: Gap.xl),
          SettingsGroup(
            first: true,
            footer: l10n.updateBetaFooter,
            children: const [_UpdateRow(), _BetaUpdatesRow()],
          ),
          SettingsGroup(
            children: [
              if ((notes.isNotEmpty || whatsNew != null) && info != null)
                SettingsTile(
                  key: const ValueKey(#notes),
                  title: l10n.aboutReleaseNotes,
                  onTap: () => _openNotes(context, version: info.version.split('+').first, notes: notes, whatsNew: whatsNew),
                ),
              SettingsTile(
                key: const ValueKey(#data),
                title: l10n.aboutDataNotes,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const DataNotesPage(),
                  ),
                ),
              ),
              SettingsTile(
                key: const ValueKey(#licenses),
                title: l10n.aboutLicenses,
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: l10n.appTitle,
                  applicationVersion: version,
                  applicationIcon: Padding(
                    padding: const EdgeInsets.all(Gap.m),
                    child: ClipRSuperellipse(
                      borderRadius: BorderRadius.circular(Radii.control),
                      child: Image.asset(_icon, width: 56, height: 56),
                    ),
                  ),
                ),
              ),
            ],
          ),
          // 连点版本号开启的那一下，这一组在眼前展开。
          RucExpand(
            open: ref.watch(developerModeProvider),
            builder: (_) => SettingsGroup(
              children: [
                SettingsTile(
                  title: l10n.settingsDebug,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const DebugPage()),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static const _icon = 'assets/icon/app.png';
}

/// 「检查更新」：行尾写此刻的状态，点了手动检查，有新版本就弹面板。
class _UpdateRow extends ConsumerWidget {
  const _UpdateRow();

  Future<void> _tap(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(updateProvider.notifier);
    if (ref.read(updateProvider).newer == null) {
      final messenger = ScaffoldMessenger.of(context);
      final l10n = L10n.of(context);
      await notifier.check();
      // 手动检查出错：行尾不留状态，原因用提示条说一句。
      if (ref.read(updateProvider) case UpdateFailed(
        :final reason,
        silent: false,
      )) {
        messenger.showRucSnackBar(
          updateFailureText(l10n, reason),
          replace: true,
        );
        return;
      }
    }
    if (ref.read(updateProvider).newer != null && context.mounted) {
      await showUpdateSheet(context);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final state = ref.watch(updateProvider);
    final newer = state.newer;
    final status = switch (state) {
      UpdateDownloading(:final progress) => l10n.updateDownloadingRow((progress * 100).floor()),
      UpdateReadyToInstall() => l10n.updateDownloaded,
      _ when newer != null => l10n.updateAvailableRow(newer.versionName),
      UpdateChecking() => l10n.updateChecking,
      UpdateUpToDate() => l10n.updateUpToDate,
      _ => null,
    };
    return SettingsTile(
      title: l10n.updateCheck,
      onTap: state is UpdateChecking ? null : () => _tap(context, ref),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          RucUnreadDot(color: c.brand, shown: newer != null),
          const SizedBox(width: Gap.s - 2),
          RucSwitcher(
            fast: true,
            alignment: Alignment.centerRight,
            child: Text(
              status ?? '',
              // 进度变的时候原地换字，不逐个百分点淡入淡出。
              key: ValueKey(state is UpdateDownloading ? 'downloading' : status),
              style: context.type.rowMeta.copyWith(color: c.textSecondary),
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.chevron_right_rounded, size: 22, color: c.textTertiary),
        ],
      ),
    );
  }
}

/// 「接收测试版更新」。下载途中不能换渠道，变灰。
class _BetaUpdatesRow extends ConsumerWidget {
  const _BetaUpdatesRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSwitchTile(
    title: L10n.of(context).updateBeta,
    value: ref.watch(betaUpdatesProvider),
    onChanged: ref.watch(updateProvider) is UpdateDownloading
        ? null
        : ref.read(betaUpdatesProvider.notifier).set,
  );
}

/// 数据说明：这个 App 拿了什么、存在哪、什么时候删。
///
/// 这是让人放心交出统一身份认证登录态的那页话，所以只写做到了的事，每条都对得上
/// 代码：学校数据直连学校系统；检查更新只读版本信息；本机存哪几类；退出登录清什么；
/// 什么从不落盘。
class DataNotesPage extends StatelessWidget {
  const DataNotesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final sections = [
      (
        l10n.dataNotesDirectTitle,
        '${l10n.dataNotesDirectBody}${l10n.dataNotesUpdateBody}',
      ),
      (l10n.dataNotesLocalTitle, l10n.dataNotesLocalBody),
      (l10n.dataNotesSignOutTitle, l10n.dataNotesSignOutBody),
      (l10n.dataNotesNeverTitle, l10n.dataNotesNeverBody),
    ];
    return Scaffold(
      body: RucPage(
        title: l10n.aboutDataNotes,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          for (final (title, body) in sections)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                pageInset + Gap.xs,
                Gap.s,
                pageInset + Gap.xs,
                Gap.l,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.heading),
                  const SizedBox(height: Gap.s),
                  Text(body, style: t.body.copyWith(color: c.textSecondary)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 版本号：连点 [_taps] 下开启开发者模式，和安卓系统的「版本号」一样。第 4 下起提示
/// 还差几下；两下之间隔太久重新数。
class _VersionLabel extends ConsumerStatefulWidget {
  const _VersionLabel({required this.child});

  final Widget child;

  @override
  ConsumerState<_VersionLabel> createState() => _VersionLabelState();
}

class _VersionLabelState extends ConsumerState<_VersionLabel> {
  static const _taps = 7;
  static const _hintFrom = 4;
  static const _gap = Duration(seconds: 2);

  int _count = 0;
  DateTime? _last;

  void _tap() {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (ref.read(developerModeProvider)) {
      messenger.showRucSnackBar(l10n.developerModeAlready, replace: true);
      return;
    }
    final now = DateTime.now();
    if (_last == null || now.difference(_last!) > _gap) _count = 0;
    _last = now;
    _count++;
    if (_count >= _taps) {
      _count = 0;
      ref.read(developerModeProvider.notifier).set(true);
      messenger.showRucSnackBar(l10n.developerModeOn, replace: true);
    } else if (_count >= _hintFrom) {
      messenger.showRucSnackBar(
        l10n.developerModeTapsLeft(_taps - _count),
        replace: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: _tap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l),
      child: widget.child,
    ),
  );
}
