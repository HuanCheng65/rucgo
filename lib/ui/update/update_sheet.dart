import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/disk_image.dart';
import '../../update/manifest.dart';
import '../../update/update_failure.dart';
import '../../update/update_provider.dart';
import '../../update/update_state.dart';
import '../format.dart';
import '../settings/storage_page.dart' show formatBytes;
import 'release_notes_view.dart';
import 'whats_new_view.dart';

/// 正开着的那张面板。进前台的静默检查与关于页的手动检查可能前后脚，只弹一张。
_UpdateSheetState? _shown;

/// 弹出新版本的面板。已经开着就什么都不做。
///
/// 下载中也能收起，下载在背后接着跑，下好了由 [sayDownloaded] 说一声；交给系统安装器以后
/// 自己关上。[install] 是下好了直接去装，装不了时面板里有原因。
Future<void> showUpdateSheet(BuildContext context, {bool install = false}) async {
  if (_shown?.mounted ?? false) return;
  await showRucSheet<void>(context: context, builder: (_) => _UpdateSheet(install: install));
}

/// 面板收起以后下好了、下载出错了，用提示条说。面板开着时它自己会说。外壳听着 [updateProvider]
/// 时调。
void sayDownloaded(BuildContext context, WidgetRef ref, UpdateState? previous, UpdateState next) {
  if (previous is! UpdateDownloading || (_shown?.mounted ?? false)) return;
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  switch (next) {
    case UpdateReadyToInstall():
      messenger.showRucSnackBar(
        l10n.updateDownloaded,
        replace: true,
        action: SnackBarAction(
          label: l10n.updateInstall,
          onPressed: () {
            // 提示还在的时候换了更新渠道，下好的那份就不算数了。
            if (context.mounted && ref.read(updateProvider) is UpdateReadyToInstall) {
              unawaited(showUpdateSheet(context, install: true));
            }
          },
        ),
      );
    case UpdateFailed(:final reason):
      messenger.showRucSnackBar(
        updateFailureText(l10n, reason),
        replace: true,
        action: SnackBarAction(
          label: l10n.actionRetry,
          onPressed: () {
            if (context.mounted && ref.read(updateProvider) is UpdateFailed) {
              unawaited(ref.read(updateProvider.notifier).download());
            }
          },
        ),
      );
    default:
  }
}

/// 出错的原因，一句话说清发生了什么、下一步怎么做。
String updateFailureText(L10n l10n, UpdateFailure failure) => switch (failure) {
      UpdateOffline() => l10n.updateErrorOffline,
      UpdateTimeout() => l10n.updateErrorTimeout,
      UpdateInterrupted() => l10n.updateErrorInterrupted,
      UpdateServerError() => l10n.updateErrorServer,
      UpdateBadManifest() => l10n.updateErrorManifest,
      UpdateNoApkForDevice() => l10n.updateErrorNoApk,
      UpdateIntegrityError() => l10n.updateErrorIntegrity,
      UpdateInstallFailed() => l10n.updateErrorInstall,
    };

class _UpdateSheet extends ConsumerStatefulWidget {
  const _UpdateSheet({required this.install});

  /// 打开就去装。
  final bool install;

  @override
  ConsumerState<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends ConsumerState<_UpdateSheet> {
  /// 打开时的那一版。状态一时没有版本信息（又在静默检查）时照旧显示它。
  late UpdateInfo _info = ref.read(updateProvider).newer!;

  /// 本机支持的 ABI，问到之前按 arm64 说大小。
  List<String> _abis = const ['arm64-v8a'];

  /// 正在交给系统安装器。
  bool _installing = false;

  @override
  void initState() {
    super.initState();
    _shown = this;
    ref.listenManual(updateProvider, _onState);
    if (widget.install && ref.read(updateProvider) is UpdateReadyToInstall) {
      _installing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_install()));
    }
    ref.read(installerProvider).supportedAbis().then((abis) {
      if (mounted) setState(() => _abis = abis);
    });
  }

  void _onState(UpdateState? previous, UpdateState next) {
    if (next.newer case final info?) setState(() => _info = info);
    if (next is! UpdateReadyToInstall) return;
    if (previous is UpdateDownloading) {
      // 下完、校验过了，直接交给安装器。
      _install();
    } else if (previous is UpdateReadyToInstall) {
      if (next.needsPermission) {
        _askPermission();
      } else {
        // 安装器打开了（包括从系统设置回来后自动打开的那一次）。
        Navigator.of(context).pop();
      }
    }
  }

  Future<void> _install() async {
    if (!mounted) return;
    // 不改回去：装好了面板就关，没装成时状态不再是「可以装」，按钮照状态换。
    setState(() => _installing = true);
    await ref.read(updateProvider.notifier).install();
  }

  Future<void> _askPermission() async {
    final l10n = L10n.of(context);
    final go = await showRucConfirm(
      context,
      title: l10n.updatePermissionTitle,
      body: l10n.updatePermissionBody,
      confirm: l10n.updatePermissionConfirm,
      dismiss: l10n.actionCancel,
    );
    // 回来以后由底层接着打开安装器，见 UpdateNotifier。
    if (go) await ref.read(updateProvider.notifier).openInstallSettings();
  }

  Future<void> _later() async {
    await ref.read(updateProvider.notifier).snooze();
    if (mounted) Navigator.of(context).pop();
  }

  /// 图文说明停在磁贴还是点开的一项。
  final _whatsNew = WhatsNewController();

  @override
  void dispose() {
    _whatsNew.dispose();
    super.dispose();
  }

  /// 刚复制过下载链接。提示条会落在面板底下看不见，就在按钮上原地说一句。
  bool _copied = false;

  Future<void> _copyLink() async {
    final url = await ref.read(updateProvider.notifier).downloadUrl(_info);
    if (url == null) return;
    await Clipboard.setData(ClipboardData(text: url.toString()));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final state = ref.watch(updateProvider);
    final info = _info;
    final forced = switch (state) {
      UpdateAvailable(:final forced) ||
      UpdateDownloading(:final forced) ||
      UpdateReadyToInstall(:final forced) ||
      UpdateFailed(:final forced) =>
        forced,
      _ => false,
    };
    final downloading = state is UpdateDownloading;
    final failure = state is UpdateFailed ? state.reason : null;
    // 下载中、待安装、低于最低可用版本时没有「稍后」。
    final canLater = state is UpdateAvailable && !forced;
    final notifier = ref.read(updateProvider.notifier);

    final whatsNew = info.whatsNew;
    final size = formatBytes((info.apkFor(_abis) ?? info.apkFor(const ['arm64-v8a'])!).apk.size);

    Widget frame({required bool opened}) => RucSheetFrame(
      title: l10n.updateNewVersion,
      titleSuffix: TextSpan(children: [
        const WidgetSpan(child: SizedBox(width: Gap.s)),
        TextSpan(text: info.versionName, style: t.figureS),
      ]),
      back: whatsNew == null ? null : (shown: opened, onTap: _whatsNew.close),
      trailing: canLater ? (label: l10n.updateLater, onTap: _later) : null,
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          RucMaybe(
            child: failure == null
                ? null
                : Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        updateFailureText(l10n, failure),
                        style: t.body.copyWith(color: c.brand),
                      ),
                    ),
                  ),
          ),
          RucSwitcher(
            fast: true,
            alignment: Alignment.center,
            child: switch (state) {
              UpdateDownloading(:final received, :final total) => _Progress(
                  key: const ValueKey('progress'),
                  fraction: state.progress,
                  label: l10n.updateProgress(_mb(received), _mb(total)),
                ),
              UpdateReadyToInstall(needsPermission: false) when _installing => _Progress(
                  key: const ValueKey('progress'),
                  fraction: 1,
                  label: l10n.updateOpeningInstaller,
                  plain: true,
                ),
              UpdateReadyToInstall() => RucButton(
                  key: const ValueKey('install'),
                  label: l10n.updateInstall,
                  primary: true,
                  onPressed: _install,
                ),
              UpdateFailed() => RucButton(
                  key: const ValueKey('retry'),
                  label: l10n.actionRetry,
                  primary: true,
                  onPressed: notifier.download,
                ),
              _ => RucButton(
                  key: const ValueKey('download'),
                  label: l10n.updateDownloadInstall,
                  detail: whatsNew == null ? null : size,
                  primary: true,
                  busy: state is UpdateChecking,
                  onPressed: notifier.download,
                ),
            },
          ),
          // 下好了收起时还写着「取消下载」，不在收的途中换成别的字。
          RucMaybe(
            child: !downloading && failure == null
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: Gap.xs),
                    child: TextButton(
                      onPressed: downloading ? notifier.cancelDownload : _copyLink,
                      style: TextButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        foregroundColor: c.textSecondary,
                        shape: rucShape(Radii.control),
                      ),
                      child: RucSwitcher(
                        fast: true,
                        alignment: Alignment.center,
                        child: Text(
                          downloading
                              ? l10n.updateCancelDownload
                              : _copied
                                  ? l10n.updateLinkCopied
                                  : l10n.updateCopyLink,
                          key: ValueKey((downloading, _copied)),
                          style: t.button.copyWith(color: c.textSecondary),
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
      body: whatsNew == null
          ? null
          : WhatsNewView(
              content: whatsNew,
              image: (path) => DiskNetworkImage(Uri.parse('$updateBaseUrl/$path')),
              controller: _whatsNew,
            ),
      children: whatsNew != null ? null : [
        ReleaseNotesView(sections: info.sections, notes: info.notes),
        RucSheetGroup(children: [
          RucSheetFact(
            label: l10n.updateSize,
            value: size,
          ),
          RucSheetFact(
            label: l10n.updatePublished,
            value: formatDate(l10n, info.publishedAt.toLocal()),
          ),
        ]),
      ],
    );

    if (whatsNew == null) return frame(opened: false);
    // 点开一项以后，返回先回到磁贴。
    return ValueListenableBuilder(
      valueListenable: _whatsNew,
      builder: (context, page, _) => PopScope(
        canPop: page == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _whatsNew.close();
        },
        child: frame(opened: page != null),
      ),
    );
  }
}

String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

/// 下载进度：主按钮原地变成的那一条。浅灰底，已下的部分压一层正文色 14%，中间是
/// 已下与总共的 MB 数。
class _Progress extends StatelessWidget {
  const _Progress({super.key, required this.fraction, required this.label, this.plain = false});

  final double fraction;
  final String label;

  /// 字是一句话（「正在打开系统安装器」），不是数字。
  final bool plain;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Semantics(
      value: label,
      child: SizedBox(
        height: 54,
        child: ClipPath(
          clipper: ShapeBorderClipper(shape: rucShape(16)),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: c.surfaceMuted),
              Align(
                alignment: Alignment.centerLeft,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: fraction),
                  duration: Motion.of(context, Motion.enter),
                  curve: Motion.enterCurve,
                  builder: (context, value, _) => FractionallySizedBox(
                    widthFactor: value,
                    heightFactor: 1,
                    child: ColoredBox(color: c.textPrimary.withValues(alpha: 0.14)),
                  ),
                ),
              ),
              Center(
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    key: ValueKey(plain),
                    style: plain ? t.button : t.figureS.copyWith(fontSize: 15),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
