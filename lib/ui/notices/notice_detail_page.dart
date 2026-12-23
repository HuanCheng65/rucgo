import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:html/parser.dart' as html;
import 'package:open_filex/open_filex.dart';

import '../../design/motion.dart';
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
import '../intake/intake_actions.dart';
import '../intake/intake_sheet.dart';

/// 一条通知的正文。
///
/// 正文是门户给的一段 HTML，套上本应用的样式后渲染；页眉（分类、部门、时间、阅读量）
/// 与附件照原生组件的样子排在同一个网页里，见 [_Article]。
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
    final loaded = detail.value;
    return Scaffold(
      // 标题只在顶栏里，不用二级页那种大标题：公文的正文里往往自带一遍大标题，页
      // 眉再放一次大字就是重复。
      body: RucPage(
        title: title,
        large: false,
        actions: [
          if (loaded != null)
            RucBarAction(
              icon: Icons.add_task_rounded,
              tooltip: L10n.of(context).noticeAddTodo,
              onPressed: () => intake(context, noticeSource(loaded)),
            ),
        ],
        // 换主题要换掉整个网页：页面只在创建时排一次，颜色写在里面。
        scroller: loaded == null ? null : _Article(key: ValueKey(Theme.of(context).brightness), detail: loaded),
        children: loaded != null
            ? null
            : [
                RucAsync(
                  value: detail,
                  onRetry: () => ref.invalidate(noticeDetailProvider(id)),
                  data: (_) => const SizedBox.shrink(),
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

/// 页眉、正文、附件排成一个网页，由网页自己滚。
///
/// 不把网页嵌在 App 的列表里：嵌进去要么内容多高就画多高，长文超过显卡能画的上限，也太占内存；
/// 要么两边各滚各的再对齐，网页总慢一两帧，交接的地方会跳。整页只有一个东西在滚，就没有这些事。
class _Article extends ConsumerStatefulWidget {
  const _Article({super.key, required this.detail});

  final NoticeDetail detail;

  @override
  ConsumerState<_Article> createState() => _ArticleState();
}

class _ArticleState extends ConsumerState<_Article> {
  InAppWebViewController? _controller;
  bool _shown = false;
  EdgeInsets? _insets;

  /// 正在下载的那些附件的下标。
  final _busy = <int>{};

  double _y = 0;
  final _fingers = <int>{};
  Timer? _still;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final insets = _insetsOf(context);
    if (_insets == insets) return;
    final first = _insets == null;
    _insets = insets;
    if (!first) unawaited(_controller?.evaluateJavascript(source: "document.documentElement.style.cssText = '${_vars(insets)}'"));
  }

  @override
  void dispose() {
    _still?.cancel();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // 告诉页面滚到了哪里，顶栏跟着让开
  // ---------------------------------------------------------------------------

  void _onScroll(double y) {
    if (!mounted || y == _y) return;
    final delta = y - _y;
    _y = y;
    ScrollUpdateNotification(metrics: _metrics, context: context, scrollDelta: delta).dispatch(context);
    _settleSoon();
  }

  /// 网页不说什么时候停。手指离开、又有一会儿没动，就当停了。
  void _settleSoon() {
    _still?.cancel();
    if (_fingers.isNotEmpty) return;
    _still = Timer(const Duration(milliseconds: 120), () {
      if (mounted) ScrollEndNotification(metrics: _metrics, context: context).dispatch(context);
    });
  }

  ScrollMetrics get _metrics => FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: double.infinity,
        pixels: _y,
        viewportDimension: context.size?.height,
        axisDirection: AxisDirection.down,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      );

  void _lift(PointerEvent event) {
    _fingers.remove(event.pointer);
    _settleSoon();
  }

  // ---------------------------------------------------------------------------
  // 附件
  // ---------------------------------------------------------------------------

  void _mark(int index, {required bool busy}) => unawaited(
      _controller?.evaluateJavascript(source: "document.querySelectorAll('.file')[$index].classList.toggle('busy', $busy)"));

  Future<void> _openFile(int index) async {
    final attachment = widget.detail.attachments.elementAtOrNull(index);
    if (attachment == null || !mounted || !_busy.add(index)) return;
    _mark(index, busy: true);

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
      _busy.remove(index);
      if (mounted) _mark(index, busy: false);
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          Listener(
            onPointerDown: (event) => _fingers.add(event.pointer),
            onPointerUp: _lift,
            onPointerCancel: _lift,
            child: InAppWebView(
              initialData: InAppWebViewInitialData(
                data: _document(context, widget.detail),
                // 正文里的图片用的是相对地址，没有基地址就取不到；而且要落在门户
                // 这个源上，请求才带得上会话 Cookie。
                baseUrl: WebUri('https://my.ruc.edu.cn/'),
              ),
              initialSettings: InAppWebViewSettings(
                // 用纹理合成，与内置浏览器一样：混合合成下滚动很卡，浮在上面的玻璃按钮也取不到
                // 背后的内容。
                useHybridComposition: false,
                transparentBackground: true,
                verticalScrollBarEnabled: false,
                supportZoom: false,
              ),
              gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)},
              onWebViewCreated: (controller) {
                _controller = controller;
                controller.addJavaScriptHandler(
                  handlerName: _fileHandler,
                  callback: (args) {
                    unawaited(_openFile((args.first as num).toInt()));
                    return null;
                  },
                );
              },
              onPageCommitVisible: (_, _) => _show(),
              onLoadStop: (_, _) => _show(),
              onScrollChanged: (_, _, y) => _onScroll(y / MediaQuery.devicePixelRatioOf(context)),
              // 正文里的链接不在这一层跳走，另开一页，返回后正文还在。
              shouldOverrideUrlLoading: (controller, action) async {
                final url = action.request.url;
                if (url == null) return NavigationActionPolicy.CANCEL;
                await openInApp(
                    context, Uri.parse(url.toString()), widget.detail.title);
                return NavigationActionPolicy.CANCEL;
              },
            ),
          ),
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: _shown ? 0 : 1,
              duration: Motion.of(context, Motion.enter),
              child: ColoredBox(
                color: context.colors.background,
                child: _shown ? null : const Center(child: RucDelayedSpinner(size: 22)),
              ),
            ),
          ),
        ],
      );

  void _show() {
    if (mounted && !_shown) setState(() => _shown = true);
  }
}

String _hex(Color color) =>
    '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';

/// 网页铺满整屏，上面让出状态栏与顶栏，下面让出手势条。
EdgeInsets _insetsOf(BuildContext context) {
  final padding = MediaQuery.paddingOf(context);
  return EdgeInsets.only(top: padding.top + barHeight, bottom: padding.bottom + Gap.xxl);
}

String _vars(EdgeInsets insets) => '--top: ${insets.top}px; --bottom: ${insets.bottom}px';

String _document(BuildContext context, NoticeDetail detail) {
  final l10n = L10n.of(context);
  final c = context.colors;
  final dark = Theme.of(context).brightness == Brightness.dark;
  String text(String value) => const HtmlEscape().convert(value);
  // 先解析一遍再写出来：正文里没闭合的标签不会漏到后面的附件上。
  final content = html.parseFragment(detail.contentHtml).outerHtml;
  final meta = l10n.noticeDetailMeta(detail.org, formatMoment(l10n, detail.publishedAt), detail.visitCount);
  final rows = [
    for (final (i, file) in detail.attachments.indexed)
      '<button class="file" onclick="window.flutter_inappwebview.callHandler(\'$_fileHandler\', $i)">$_clip<i></i><span>${text(file.name)}</span></button>',
  ];
  final files = rows.isEmpty
      ? ''
      : '<h2 class="label">${text(l10n.attachmentSection(rows.length))}</h2><div class="files">${rows.join()}</div>';
  return '<!doctype html><html style="${_vars(_insetsOf(context))}"><head>'
      '<meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<style>${_stylesheet(context)}</style>'
      '</head><body>'
      '<header>${[for (final name in detail.categories) '<span class="badge">${text(name)}</span>'].join()}'
      '<span class="meta">${text(meta)}</span></header>'
      '<main>$content</main>'
      '$files'
      '<script>${_normalize(dark: dark, foreground: _hex(c.textPrimary))}</script>'
      '</body></html>';
}

/// 与 Dart 侧约定的通道名。
const _fileHandler = 'openFile';

/// Icons.attach_file_rounded。
const _clip = '<svg viewBox="0 0 24 24"><path d="M17.25 6c-.41 0-.75.34-.75.75v10.58c0 2.09-1.53 3.95-3.61 4.15-2.39.23-4.39-1.64-4.39-3.98V5.14c0-1.31.94-2.5 2.24-2.63 1.5-.15 2.76 1.02 2.76 2.49v10.5c0 .55-.45 1-1 1s-1-.45-1-1V6.75c0-.41-.34-.75-.75-.75s-.75.34-.75.75v8.61c0 1.31.94 2.5 2.24 2.63 1.5.15 2.76-1.02 2.76-2.49V5.17c0-2.09-1.53-3.95-3.61-4.15C9.01.79 7 2.66 7 5v12.27c0 2.87 2.1 5.44 4.96 5.71 3.29.3 6.04-2.26 6.04-5.48V6.75c0-.41-.34-.75-.75-.75z"/></svg>';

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
  margin: 0; padding: var(--top) 0 var(--bottom);
  font: 16px/1.8 system-ui, -apple-system, "Noto Sans CJK SC", sans-serif;
  color: ${_hex(c.textPrimary)};
  background: transparent;
  word-wrap: break-word;
  -webkit-tap-highlight-color: transparent;
}
header {
  display: flex; align-items: center; gap: ${Gap.s}px;
  padding: ${Gap.m}px ${pageInset}px ${Gap.l}px ${pageInset + Gap.xs}px;
}
.badge {
  flex: none; padding: 2px 5px; border-radius: ${Radii.mark}px;
  font: 500 11px/1.2 system-ui; letter-spacing: 0.2px;
  color: ${_hex(c.brandOnMuted)}; background: ${_hex(c.brandMuted)};
}
.meta { white-space: pre-wrap; font-size: 13px; line-height: 1.3; color: ${_hex(c.textSecondary)}; }
main { padding: ${Gap.l}px ${Gap.l}px ${Gap.xxl}px; overflow-x: auto; }
.label {
  margin: 0; padding: ${Gap.xl}px ${pageInset}px ${Gap.s}px ${pageInset + Gap.xs}px;
  font-size: 14px; font-weight: 500; line-height: 1.3; color: ${_hex(c.textSecondary)};
}
.files {
  margin: 0 ${pageInset}px; padding: ${Gap.s}px 0;
  border-radius: ${Radii.card}px; overflow: hidden; background: ${_hex(c.surface)};
}
.file {
  display: flex; align-items: center; gap: ${Gap.m}px; width: 100%;
  padding: ${Gap.m}px ${Gap.l + 2}px; border: 0; background: transparent;
  font-size: 15px; font-weight: 500; line-height: 1.45; text-align: left;
  color: ${_hex(c.textPrimary)};
}
.file:active { background: ${_hex(c.surfaceMuted)}; }
.file span {
  display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical;
  overflow: hidden; overflow-wrap: anywhere;
}
.file svg, .file i { flex: none; box-sizing: border-box; width: 20px; height: 20px; }
.file svg { fill: ${_hex(c.textSecondary)}; }
.file i {
  display: none; border: 2px solid ${_hex(c.textSecondary)}; border-top-color: transparent;
  border-radius: 50%; animation: spin 0.8s linear infinite;
}
.file.busy svg { display: none; }
.file.busy i { display: block; }
@keyframes spin { to { transform: rotate(1turn); } }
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

for (const el of document.querySelectorAll('main [style]')) {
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

for (const el of document.querySelectorAll('main p, main div')) {
  const indent = parseFloat(getComputedStyle(el).textIndent);
  if (indent > document.querySelector('main').clientWidth * 0.25) el.style.textIndent = '2em';
}
''';
