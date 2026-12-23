import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../intake/intake.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_text.dart';
import '../../state/dependencies.dart';
import '../../state/portal.dart';
import '../../systems/portal/notice.dart';
import '../../systems/public_downloads.dart';
import '../async_view.dart';
import '../format.dart';
import '../browser/browser.dart';
import '../browser/tall_web.dart';
import '../intake/intake_actions.dart';
import '../intake/intake_sheet.dart';

/// 一条通知的正文。
///
/// 页眉（分类、部门、时间、阅读量）与附件是原生的；正文是门户给的一段 HTML，
/// 套上本应用的样式后渲染。
///
/// 正文为什么不译成 Flutter 组件：这些通知是从 Word 里粘出来的公文，带表格、
/// 图片、加粗、缩进，还有一堆 `mso-` 私有属性。用 HTML 渲染器逐个翻译，表格与
/// 复杂内联样式必然走样；而这里需要的只有一件事——把门户那层外壳（校徽横幅、
/// 搜索框、导航条）去掉，让正文按我们自己的字体、颜色、行距排版。样式由
/// [_stylesheet] 与 [_normalize] 处理，深浅主题跟着走。
class NoticeDetailPage extends ConsumerWidget {
  const NoticeDetailPage({
    super.key,
    required this.id,
    required this.title,
  });

  final int id;

  /// 列表上已经知道的标题，正文到达之前先用它，避免顶栏空一下。
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(noticeDetailProvider(id));
    return Scaffold(
      // 标题只在顶栏里，不用二级页那种大标题：公文的正文里往往自带一遍大标题，页
      // 眉再放一次大字就是重复。
      body: RucPage(
        title: title,
        large: false,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        actions: [
          if (detail.value case final loaded?)
            RucBarAction(
              icon: Icons.add_task_rounded,
              tooltip: L10n.of(context).noticeAddTodo,
              onPressed: () => intake(context, noticeSource(loaded)),
            ),
        ],
        children: [
          RucAsync(
            value: detail,
            onRetry: () => ref.invalidate(noticeDetailProvider(id)),
            data: (detail) => _Article(detail: detail),
          ),
        ],
      ),
    );
  }
}

/// 交给 Remi 整理的原文。发布时间要写上：正文里的「本周五」从那天算起。
IntakeSource noticeSource(NoticeDetail detail) {
  String two(int n) => '$n'.padLeft(2, '0');
  final at = detail.publishedAt;
  return IntakeSource.text(
    '${detail.title}\n${detail.org}，发布于 ${at.year}-${two(at.month)}-${two(at.day)}\n\n${htmlToText(detail.contentHtml)}',
    origin: IntakeOrigin(kind: 'notice', id: 'notice:${detail.id}'),
  );
}

/// 正文的网页怎么开。
///
/// 用纹理合成：混合合成下滚动很卡，浮在上面的玻璃按钮也取不到背后的内容。
@visibleForTesting
InAppWebViewSettings noticeWebSettings() => InAppWebViewSettings(
      useHybridComposition: false,
      transparentBackground: true,
      // 竖向滚动交给外层列表，否则手指按在正文上时两边抢手势。
      disableVerticalScroll: true,
      supportZoom: false,
    );

/// 页眉、正文、附件三段排成一条滚动流。
///
/// 正文不再是一个自己滚动的独立区域：那样页眉会一直钉在上面，附件也只能塞到
/// 正文前面去，而附件本来就该跟在正文末尾。做法是让外层的列表滚整页，
/// 网页只跟着走，见 [TallWeb]。高度由页面里那段脚本
/// 量好回传，图片加载完尺寸变化也会再报一次。
class _Article extends StatefulWidget {
  const _Article({required this.detail});

  final NoticeDetail detail;

  @override
  State<_Article> createState() => _ArticleState();
}

class _ArticleState extends State<_Article> {
  /// 正文的实际高度。量出来之前先给一屏，免得一进来是一条缝。
  double _contentHeight = 480;
  Timer? _timer;
  InAppWebViewController? _controller;
  int _loads = 0;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// 图片一张张出来，高度会连着变好几次。攒到停下来再改：每改一次，网页都要重新排一遍。
  void _measured(double height) {
    if (height <= 0) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || (height - _contentHeight).abs() <= 2) return;
      setState(() => _contentHeight = height);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final detail = widget.detail;
    final c = context.colors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.m, pageInset, Gap.l),
          child: Row(
            children: [
              for (final category in detail.categories) ...[
                RucBadge(label: category),
                const SizedBox(width: Gap.s),
              ],
              Expanded(
                child: Text(
                  l10n.noticeDetailMeta(
                      detail.org,
                      formatMoment(l10n, detail.publishedAt),
                      detail.visitCount),
                  style: context.type.rowMeta.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          ),
        ),
        TallWeb(
          height: _contentHeight,
          loads: _loads,
          onScroll: (y) => scrollWebTo(context, _controller, y),
          child: InAppWebView(
            // 换主题必须换掉这个 WebView。`initialData` 只在创建时读一次，之后
            // 重建不会重新加载，于是深浅切换只改了原生那一半，正文仍是旧主题的
            // 样式——底色透明加深色页面，就是一片看不见的深色字。
            key: ValueKey(Theme.of(context).brightness),
            initialData: InAppWebViewInitialData(
              data: _document(context, detail.contentHtml),
              // 正文里的图片用的是相对地址，没有基地址就取不到；而且要落在门户
              // 这个源上，请求才带得上会话 Cookie。
              baseUrl: WebUri('https://my.ruc.edu.cn/'),
            ),
            initialSettings: noticeWebSettings(),
            onWebViewCreated: (controller) {
              _controller = controller;
              controller.addJavaScriptHandler(
                handlerName: _heightHandler,
                callback: (args) {
                  _measured((args.first as num).toDouble());
                  return null;
                },
              );
            },
            onLoadStop: (_, _) {
              if (mounted) setState(() => _loads++);
            },
            // 正文里的链接不在这一层跳走，另开一页，返回后正文还在。
            shouldOverrideUrlLoading: (controller, action) async {
              final url = action.request.url;
              if (url == null) return NavigationActionPolicy.CANCEL;
              await openInApp(
                  context, Uri.parse(url.toString()), detail.title);
              return NavigationActionPolicy.CANCEL;
            },
          ),
        ),
        if (detail.attachments.isNotEmpty) _Attachments(detail: detail),
      ],
    );
  }
}

class _Attachments extends ConsumerStatefulWidget {
  const _Attachments({required this.detail});

  final NoticeDetail detail;

  @override
  ConsumerState<_Attachments> createState() => _AttachmentsState();
}

class _AttachmentsState extends ConsumerState<_Attachments> {
  /// 正在下载的那些附件的下标。
  final _busy = <int>{};

  Future<void> _open(int index, NoticeAttachment attachment) async {
    if (!_busy.add(index)) return;
    setState(() {});

    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final (:file, :fresh) = await ref
          .read(portalRepositoryProvider)
          .downloadAttachment(
            attachment,
            noticeId: widget.detail.id,
            index: index,
          );
      // 第一次下载时另存一份进系统「下载」，以后在文件管理器里也找得到；应用里这份
      // 留作缓存，再点直接打开。另存失败不影响打开。
      if (fresh) {
        try {
          final saved = await PublicDownloads.save(
            file,
            name: PublicDownloads.safeName(attachment.name),
          );
          if (saved != null) {
            messenger.showRucSnackBar(l10n.webSavedToDownloads(saved.name));
          }
        } on PlatformException {
          // 留在应用目录里照样能打开。
        }
      }
      final result = await OpenFilex.open(file.path);
      // 装不下这个格式时系统不会有任何反应，得自己说一声，否则看起来像没点上。
      if (result.type != ResultType.done) {
        messenger.showRucSnackBar(l10n.attachmentCannotOpen(attachment.name));
      }
    } on Object catch (error) {
      messenger.showRucSnackBar(l10n.attachmentFailed('$error'));
    } finally {
      if (mounted) setState(() => _busy.remove(index));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
          child: Text(l10n.attachmentSection(widget.detail.attachments.length),
              style: context.type.label),
        ),
        for (final (index, attachment) in widget.detail.attachments.indexed)
          RucGroupedItem(
            first: index == 0,
            last: index == widget.detail.attachments.length - 1,
            child: InkWell(
              onTap: () => _open(index, attachment),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: Gap.l + 2, vertical: Gap.m),
                child: Row(
                  children: [
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: _busy.contains(index)
                          ? const RucSpinner(size: 20)
                          : Icon(Icons.attach_file_rounded,
                              size: 20, color: c.textSecondary),
                    ),
                    const SizedBox(width: Gap.m),
                    Expanded(
                      child: Text(attachment.name,
                          style: context.type.rowTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

String _hex(Color color) =>
    '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';

String _document(BuildContext context, String content) {
  final c = context.colors;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return '<!doctype html><html><head>'
      '<meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<style>${_stylesheet(context)}</style>'
      '</head><body>$content'
      '<script>${_normalize(dark: dark, foreground: _hex(c.textPrimary))}</script>'
      '<script>$_reportHeight</script>'
      '</body></html>';
}

/// 用令牌生成正文样式。
///
/// 关键一条是 `font-family: inherit !important`：正文把黑体、仿宋写死在每个
/// span 上，安卓上这两种字体都没有，落到系统兜底字体后与应用其余部分完全不搭。
/// 字号则不强行统一——公文靠字号区分标题与正文，压平会丢掉层次。
String _stylesheet(BuildContext context) {
  final c = context.colors;
  return '''
* { font-family: inherit !important; max-width: 100%; }
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0; padding: ${Gap.l}px ${Gap.l}px ${Gap.xxl}px;
  font: 16px/1.8 system-ui, -apple-system, "Noto Sans CJK SC", sans-serif;
  color: ${_hex(c.textPrimary)};
  background: transparent;
  word-wrap: break-word;
}
p { margin: 0 0 0.9em; }
a { color: ${_hex(c.brand)}; }
img { height: auto !important; }
table {
  border-collapse: collapse; width: 100% !important;
  display: block; overflow-x: auto;
}
td, th { border: 1px solid ${_hex(c.border)}; padding: 6px 8px; }
''';
}

/// 收拾正文里那些照 Word 页面写死、在手机上必然出问题的内联样式。
///
/// 三件事，都只动带 `style` 属性的元素——正文的其余部分本来就由样式表接管：
///
/// 1. **白底色。**Word 粘出来的段落常常自带 `background: white`。压在应用的
///    米白底上是一块块白斑，深色主题下更是直接刺眼。判定按「三个通道都不低于
///    240」，这样刻意标黄的重点不会被误伤。
/// 2. **深色主题下写死的黑字。**同理，按「三个通道都不高于 60」判定，改成主题
///    的正文色；刻意标红标蓝的字保留。
/// 3. **照 A4 页宽算的缩进。**落款那行实测是 `text-indent: 205.45pt`，在 Word
///    里是把文字推到右侧的土办法，手机上只剩六十来像素行宽，五个字被拆成两行。
///    CSS 表达不了「取缩进与 2em 的较小者」，只能读到计算值之后再改。阈值取版心
///    宽的四分之一：正常的中文首行缩进是两个字，远在此之下。
String _normalize({required bool dark, required String foreground}) => '''
const channels = (value) => (value.match(/\\d+/g) ?? []).slice(0, 3).map(Number);
const opaque = (value) => !/rgba\\(.*,\\s*0\\s*\\)/.test(value) && value !== 'transparent';

for (const el of document.querySelectorAll('[style]')) {
  const style = getComputedStyle(el);

  const bg = channels(style.backgroundColor);
  if (opaque(style.backgroundColor) && bg.length === 3 && bg.every((v) => v >= 240)) {
    el.style.background = 'transparent';
  }

  if ($dark) {
    const fg = channels(style.color);
    if (fg.length === 3 && fg.every((v) => v <= 60)) el.style.color = '$foreground';
  }
}

for (const el of document.querySelectorAll('p, div')) {
  const indent = parseFloat(getComputedStyle(el).textIndent);
  if (indent > document.body.clientWidth * 0.25) el.style.textIndent = '2em';
}
''';

/// 与 Dart 侧约定的通道名。
const _heightHandler = 'contentHeight';

/// 把正文的实际高度报给原生，好让外层把这个 WebView 撑到刚好那么高。
///
/// 报多次而不是一次：脚本执行时原生桥可能还没就绪，图片加载完之后高度还会变。
/// 少报一次的后果是正文被截断，或者底下空出一大片。
const _reportHeight = '''
const report = () => {
  const bridge = window.flutter_inappwebview;
  if (bridge && bridge.callHandler) {
    bridge.callHandler('$_heightHandler', document.documentElement.scrollHeight);
  }
};
window.addEventListener('flutterInAppWebViewPlatformReady', report);
window.addEventListener('load', report);
if (window.ResizeObserver) new ResizeObserver(report).observe(document.body);
report();
''';
