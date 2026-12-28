import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../systems/downloads.dart';
import '../../systems/open_file.dart';
import '../../systems/public_downloads.dart';
import '../failure.dart' show errorReason;
import 'browser.dart';
import 'tabs.dart';

// 浏览器里交给系统或交给原生客户端去做的事：分享、复制、系统浏览器、外部应用、下载、
// 长按链接与图片。每件事出错都在这里就地告诉用户，不往上抛。

/// 给标签页拍一张，标签页总览与左右滑切换时露出来的就是它。
///
/// 刚开的标签页还没有原生页面，那时什么都不拍，总览里先显示标题。
Future<void> snapshot(BrowserTab tab) async {
  final controller = tab.controller;
  if (controller == null) return;
  final bytes = await controller.takeScreenshot(
    screenshotConfiguration: ScreenshotConfiguration(
      compressFormat: CompressFormat.JPEG,
      quality: 70,
    ),
  );
  if (bytes != null) tab.update(snapshot: bytes);
}

/// 出错以后重新加载这个标签页原本要去的地址。
Future<void> retry(BrowserTab tab) async {
  tab.error = null;
  await tab.controller!.loadUrl(
    urlRequest: URLRequest(url: WebUri(tab.url.toString())),
  );
}

Future<void> shareLink(Uri url) =>
    SharePlus.instance.share(ShareParams(uri: url));

Future<void> copyLink(BuildContext context, Uri url) async {
  final messenger = ScaffoldMessenger.of(context);
  final copied = L10n.of(context).webLinkCopied;
  await Clipboard.setData(ClipboardData(text: url.toString()));
  messenger.showRucSnackBar(copied);
}

/// 用系统浏览器打开。那边没有本应用的登录态，用户要自己再登一次。
Future<void> openInSystemBrowser(BuildContext context, Uri url) =>
    _launch(context, url);

/// 网页要打开的不是网页：支付宝、微信、电话、邮件。
///
/// 电话、短信、邮件是用户点的号码与地址，直接交给系统；会跳去别的应用的先问一句，
/// 网页里的脚本也能触发这类跳转，不能让它悄悄把人带走。
Future<void> openExternal(BuildContext context, Uri url) async {
  if (const {'tel', 'sms', 'mailto'}.contains(url.scheme)) {
    return _launch(context, url);
  }
  final l10n = L10n.of(context);
  final app = switch (url.scheme) {
    'alipays' || 'alipay' => l10n.webAppAlipay,
    'weixin' => l10n.webAppWechat,
    _ => l10n.webAppOther,
  };
  final go = await showRucConfirm(
    context,
    title: l10n.webExternalTitle(app),
    body: l10n.webExternalBody,
    confirm: l10n.webExternalOpen,
    dismiss: l10n.webExternalStay,
  );
  if (go && context.mounted) await _launch(context, url);
}

Future<void> _launch(BuildContext context, Uri url) async {
  final messenger = ScaffoldMessenger.of(context);
  final none = L10n.of(context).webNoAppForLink;
  final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
  if (!opened) messenger.showRucSnackBar(none);
}

// ---------------------------------------------------------------------------
// 下载

/// 这次打开应用以来从网页里下载的文件，「下载」面板里列出来。
///
/// 一般已经放进系统「下载」目录（[saved]），文件管理器里找得到；安卓 9 及以下没给
/// 存储权限、或放不进去时留在应用自己的目录里（[file]），只能从这里打开。
class DownloadedFile {
  const DownloadedFile(this.name, this.host, {this.saved, this.file});
  final String name;
  final String host;
  final PublicDownload? saved;
  final File? file;

  String get key => saved?.key ?? file!.path;
}

final browserDownloadsProvider =
    NotifierProvider<BrowserDownloads, List<DownloadedFile>>(
      BrowserDownloads.new,
      name: 'browserDownloads',
    );

class BrowserDownloads extends Notifier<List<DownloadedFile>> {
  @override
  List<DownloadedFile> build() => const [];

  void add(DownloadedFile file) =>
      state = [file, ...state.where((f) => f.key != file.key)];
}

/// 网页里点了下载：用本应用的客户端取回来（Cookie 罐是同一个，要登录才给的附件
/// 也取得到），再放进系统的「下载」目录，提示条里显示进度，下完可以直接打开。
Future<void> downloadFile(
  BuildContext context,
  WidgetRef ref,
  Uri url,
  String? suggestedName, {
  String? mimeType,
}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final name = PublicDownloads.safeName(
    suggestedName ?? url.pathSegments.lastOrNull ?? url.host,
  );
  final (:onProgress, :close) = _showProgress(messenger, l10n, name);
  try {
    final file = await ref
        .read(downloadsProvider)
        .fetch(
          url,
          name: Downloads.diskNameFor(url, suggestedName),
          onProgress: onProgress,
        );
    // 先下进应用自己的目录（取文件要带登录态），再复制进「下载」，复制成功就删掉
    // 自己这份，不占两份空间。
    PublicDownload? saved;
    try {
      saved = await PublicDownloads.save(file, name: name, mime: mimeType);
    } on PlatformException {
      saved = null;
    }
    if (saved != null && await file.exists()) await file.delete();
    final downloaded = saved == null
        ? DownloadedFile(name, url.host, file: file)
        : DownloadedFile(saved.name, url.host, saved: saved);
    ref.read(browserDownloadsProvider.notifier).add(downloaded);
    messenger.showRucSnackBar(
      saved == null
          ? '${l10n.webDownloaded} · ${downloaded.name}'
          : l10n.webSavedToDownloads(downloaded.name),
      action: SnackBarAction(
        label: l10n.webOpenFile,
        onPressed: () => _openFile(messenger, l10n, downloaded),
      ),
    );
  } on DioException catch (error) {
    messenger.showRucSnackBar(l10n.attachmentFailed(errorReason(l10n, error)));
  } on StateError catch (error) {
    // RucHttp.download 在服务端返回网页或非 200 时这样报。
    messenger.showRucSnackBar(l10n.attachmentFailed(error.message));
  } finally {
    close();
  }
}

/// 下载时的提示条：文件名、进度条、下了多少。
({void Function(int received, int total) onProgress, VoidCallback close}) _showProgress(
  ScaffoldMessengerState messenger,
  L10n l10n,
  String name,
) {
  final progress = ValueNotifier<(int, int)>((0, -1));
  final bar = messenger.showRucSnackBarOf(
    duration: const Duration(days: 1),
    ValueListenableBuilder(
      valueListenable: progress,
      builder: (context, value, _) {
        final (received, total) = value;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: Gap.s),
            // 一块一块地收，数是跳着涨的，条子滑过去。
            TweenAnimationBuilder<double>(
              tween: Tween(end: total > 0 ? received / total : 0),
              duration: Motion.of(context, Motion.enter),
              curve: Motion.enterCurve,
              builder: (context, v, _) => LinearProgressIndicator(
                value: total > 0 ? v : null,
                minHeight: 3,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            if (total > 0) ...[
              const SizedBox(height: Gap.xs),
              Text(l10n.webDownloadProgress(received ~/ 1024, total ~/ 1024)),
            ],
          ],
        );
      },
    ),
  );
  // 下到一半可能被别的提示条换掉，那时再收就收错了一条。
  var open = true;
  unawaited(bar.closed.then((_) => open = false));
  return (
    onProgress: (received, total) => progress.value = (received, total),
    close: () {
      // [progress] 不在这里释放：提示条还要淡出一会儿，那时还听着它。
      if (open) bar.close();
    },
  );
}

Future<void> _openFile(
  ScaffoldMessengerState messenger,
  L10n l10n,
  DownloadedFile downloaded,
) async {
  final saved = downloaded.saved;
  final opened = saved != null
      ? await PublicDownloads.open(saved)
      : await openFile(downloaded.file!);
  if (!opened) {
    messenger.showRucSnackBar(l10n.attachmentCannotOpen(downloaded.name));
  }
}

Future<void> showDownloads(BuildContext context) => showRucSheet<void>(
  context: context,
  builder: (_) => const _DownloadsSheet(),
);

class _DownloadsSheet extends ConsumerWidget {
  const _DownloadsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final files = ref.watch(browserDownloadsProvider);
    final messenger = ScaffoldMessenger.of(context);
    return RucSheetFrame(
      title: l10n.webDownloads,
      children: [
        if (files.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.xl),
            child: Text(l10n.webDownloadsEmpty, style: context.type.body),
          )
        else
          RucSheetGroup(children: [
            for (final f in files)
              RucSheetOption(
                icon: Icons.insert_drive_file_outlined,
                label: f.name,
                meta: f.host,
                onTap: () => _openFile(messenger, l10n, f),
              ),
          ]),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 长按

/// 长按网页里的链接或图片，弹出能做的事。长按文字仍是网页自己的选择文字。
Future<void> onLongPress(
  BuildContext context,
  WidgetRef ref,
  InAppWebViewController controller,
  InAppWebViewHitTestResult hit,
) async {
  final target = hit.extra;
  if (target == null) return;
  switch (hit.type) {
    case InAppWebViewHitTestResultType.SRC_ANCHOR_TYPE:
      final href = await controller.requestFocusNodeHref();
      if (!context.mounted) return;
      await _linkSheet(
        context,
        ref,
        controller,
        Uri.parse(target),
        href?.title?.trim() ?? '',
      );
    case InAppWebViewHitTestResultType.IMAGE_TYPE ||
        InAppWebViewHitTestResultType.SRC_IMAGE_ANCHOR_TYPE:
      await _imageSheet(context, ref, Uri.parse(target));
    default:
      return;
  }
}

Future<void> _linkSheet(
  BuildContext context,
  WidgetRef ref,
  InAppWebViewController controller,
  Uri url,
  String title,
) {
  final l10n = L10n.of(context);
  final browser = ref.read(browserProvider);
  final messenger = ScaffoldMessenger.of(context);
  return _actionSheet(
    context,
    title: title.isEmpty ? url.toString() : title,
    meta: title.isEmpty ? null : url.toString(),
    actions: [
      (
        Icons.north_east_rounded,
        l10n.webOpenLink,
        () => controller.loadUrl(
          urlRequest: URLRequest(url: WebUri(url.toString())),
        ),
      ),
      (
        Icons.add_box_outlined,
        l10n.webOpenInNewTab,
        () {
          browser.open(url, title.isEmpty ? url.host : title, background: true);
          messenger.showRucSnackBar(l10n.webOpenedInNewTab);
        },
      ),
      (Icons.link_rounded, l10n.webCopyLink, () => copyLink(context, url)),
      (Icons.ios_share_rounded, l10n.webShareLink, () => shareLink(url)),
    ],
  );
}

Future<void> _imageSheet(BuildContext context, WidgetRef ref, Uri src) {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  return _actionSheet(
    context,
    title: l10n.webImage,
    meta: src.scheme == 'data' ? null : src.toString(),
    actions: [
      (
        Icons.download_rounded,
        l10n.webSaveImage,
        () async {
          final file = await _imageFile(ref, src, messenger, l10n);
          if (file == null) return;
          try {
            await Gal.putImage(file.path);
            messenger.showRucSnackBar(l10n.webImageSaved);
          } on GalException catch (error) {
            messenger.showRucSnackBar(
              l10n.webImageNotSaved(switch (error.type) {
                GalExceptionType.permissionDenied => l10n.webGalleryDenied,
                GalExceptionType.notEnoughSpace => l10n.webGalleryFull,
                GalExceptionType.notSupportedFormat => l10n.webGalleryFormat,
                GalExceptionType.unexpected => l10n.webGalleryOther,
              }),
            );
          }
        },
      ),
      (
        Icons.ios_share_rounded,
        l10n.webShareImage,
        () async {
          final file = await _imageFile(ref, src, messenger, l10n);
          if (file == null) return;
          await SharePlus.instance.share(
            ShareParams(files: [XFile(file.path)]),
          );
        },
      ),
      if (src.scheme != 'data')
        (
          Icons.link_rounded,
          l10n.webCopyImageLink,
          () => copyLink(context, src),
        ),
    ],
  );
}

/// 把图片取到本地：`data:` 地址就地解码，其余用本应用的客户端下载（带着登录态），下载时
/// 与 [downloadFile] 一样显示进度。
Future<File?> _imageFile(
  WidgetRef ref,
  Uri src,
  ScaffoldMessengerState messenger,
  L10n l10n,
) async {
  final downloads = ref.read(downloadsProvider);
  if (src.scheme == 'data') {
    final data = src.data!;
    final extension = data.mimeType.split('/').last;
    final file = File(
      '${Directory.systemTemp.path}/${data.contentText.hashCode.toRadixString(16)}.$extension',
    );
    await file.writeAsBytes(data.contentAsBytes());
    return file;
  }
  final (:onProgress, :close) = _showProgress(messenger, l10n, l10n.webImage);
  try {
    return await downloads.fetch(
      src,
      name: Downloads.diskNameFor(src, src.pathSegments.lastOrNull),
      onProgress: onProgress,
    );
  } on DioException catch (error) {
    messenger.showRucSnackBar(l10n.webImageFailed(errorReason(l10n, error)));
  } on StateError catch (error) {
    messenger.showRucSnackBar(l10n.webImageFailed(error.message));
  } finally {
    close();
  }
  return null;
}

typedef _Action = (IconData, String, VoidCallback);

Future<void> _actionSheet(
  BuildContext context, {
  required String title,
  String? meta,
  required List<_Action> actions,
}) => showRucSheet<void>(
  context: context,
  builder: (sheet) => RucSheetFrame(
    header: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: sheet.type.rowTitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (meta != null) ...[
          const SizedBox(height: 3),
          Text(
            meta,
            style: sheet.type.rowMeta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    ),
    children: [
      RucSheetGroup(children: [
        for (final (icon, label, run) in actions)
          RucSheetOption(
            icon: icon,
            label: label,
            onTap: () {
              Navigator.of(sheet).pop();
              run();
            },
          ),
      ]),
    ],
  ),
);
