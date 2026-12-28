/// 把迷你应用的界面树画成 RUCGo 自己的组件（组件目录 v1，2026-12-11 Echo 定）。
///
/// 两层：
/// - 语义组件：Page、Section、Row、Field、Stat、Button、Toggle、Slider、Chips、Progress、
///   Checklist、Chart、Badge、Message、Menu、AskRemi。写的是「这里是什么」，样式全由 App 定。
/// - 布局积木：Stack、Grid、Box、Text、Icon、Image、Spacer、Scroll。颜色、字号、圆角、
///   间距只收令牌名。
///
/// 每个节点画成一个 [_NodeView]，按节点对象缓存：节点没变（补丁里没有它和它的子孙），
/// 就还是同一个 widget 实例，Flutter 不再往下建。样式在 [_NodeView.build] 里按 context
/// 取，深浅色切换照常生效。
///
/// 点、选、提交交给 JS；拖动、滑动、滚动由原生组件自己处理，JS 只拿最终值。
library;

import 'dart:async';
import 'dart:io';

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../design/components.dart';
import '../design/dialogs.dart';
import '../design/floating.dart';
import '../design/menu.dart';
import '../design/motion.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/sheet.dart';
import '../design/tokens.dart';
import '../ui/settings/settings_widgets.dart' show SettingsChoiceTile, SettingsSwitchTile, SettingsTile;
import 'gestures.dart';
import 'motion_values.dart';
import 'motion_view.dart';
import 'animated_children.dart';
import 'canvas.dart';
import 'time_text.dart';
import 'tree.dart';

typedef MiniEventSink = void Function(int handler, [Object? value]);

class MiniRenderer {
  MiniRenderer({
    required this.send,
    this.controller,
    this.onAskRemi,
    this.bottomInset = 0,
    this.media,
    this.original,
    this.rowInset,
    MiniMotions? motions,
  }) : motions = motions ?? MiniMotions(still: true);

  /// 应用里会动的数。没给就都停在原处（截图）。
  final MiniMotions motions;

  /// 插件包住原生组件时（见 lib/plugins/ui.dart），`Original` 节点画成它。
  final Widget Function(MiniNode n)? original;

  /// `Original` 是列表里的一行时，行里的字离左边多远；和它竖着排在一起的小块照这个对齐。
  final double? rowInset;

  /// 把事件交给 JS。
  final MiniEventSink send;

  /// 应用选过的图：`<Image src="media:编号" />` 找文件用。不给就不画这种图。
  final MediaFiles? media;
  final ScrollController? controller;

  /// AskRemi 被点了：带上应用给的问题与上下文去问 Remi。没给就不显示这个组件。
  final void Function(String prompt, Object? context)? onAskRemi;

  /// 整页底部留出的空白（比如调试栏的高度）。
  final double bottomInset;

  final _cache = Expando<Widget>();

  /// 建过多少个空白占位行（长列表里 JS 还没交来的行）。
  int blanks = 0;

  /// 换应用时加一，旧树上排着的「要行」就不再发。
  int epoch = 0;
  (int, int)? _asked;

  Widget build(MiniNode n) => _cache[n] ??= _NodeView(n, this, key: _key(n));

  List<Widget> children(MiniNode n) => [for (final c in n.children) build(c)];

  /// 放进详情时照一行画的。
  static const _rows = {'Row', 'Toggle'};

  /// 放进 App 里的几块：拆开一次交回的几块、`Original` 和它的位置，丢掉空的。
  static Iterable<MiniNode> _loose(MiniNode n) sync* {
    if (n.type == 'Pieces' || n.type == 'Original' || n.type.startsWith('Original.')) {
      for (final c in n.children) {
        yield* _loose(c);
      }
    } else if (n.type != 'Empty') {
      yield n;
    }
  }

  /// 放进 App 空位里的一块（见 plugins/ui.dart 的 SlotPoint）：行自成一组，分组照所在的面板或页面画，
  /// 积木留出边距。
  Widget pieces(MiniNode root, {required bool sheet}) {
    final items = [..._loose(root)];
    if (items.isEmpty) return const SizedBox.shrink();
    Widget group(String? title, List<MiniNode> kids) => sheet
        ? RucSheetGroup(
            label: title,
            children: [
              for (final k in kids)
                _isBlock(k) && !_isRowButton(k)
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                        child: _At(place: _Place.nested, child: build(k)),
                      )
                    : _At(place: _Place.card, child: build(k)),
            ],
          )
        : Padding(
            padding: const EdgeInsets.only(top: Gap.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final (i, k) in kids.indexed) _item(k, i == 0, i == kids.length - 1, this)],
            ),
          );
    final out = <Widget>[];
    var rows = <MiniNode>[];
    void flush() {
      if (rows.isEmpty) return;
      out.add(group(null, rows));
      rows = [];
    }

    for (final n in items) {
      if (_rows.contains(n.type)) {
        rows.add(n);
        continue;
      }
      flush();
      if (!sheet) {
        out.add(_pageChild(n));
      } else if (n.type == 'Section' && n.handler('onMove') == null) {
        final kids = [for (final k in n.children) if (k.type != 'Empty') k];
        if (kids.isNotEmpty) out.add(group(n.str('title'), kids));
      } else {
        out.add(Padding(
          padding: const EdgeInsets.only(bottom: Gap.m),
          child: _At(place: _Place.nested, child: build(n)),
        ));
      }
    }
    flush();
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: out);
  }

  /// 放进一张卡片里的空位：行照卡片里的行画，别的留出边距。
  Widget inCard(MiniNode root) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final n in _loose(root))
            if (_rows.contains(n.type))
              _At(place: _Place.card, child: build(n))
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
                child: _At(place: _Place.nested, child: build(n)),
              ),
        ],
      );

  /// 放进一条里面的一个位置（课程块、列表项）：[across] 横着排，否则竖着排、靠左，都只占自己的大小。
  Widget small(MiniNode root, {required bool across}) {
    final kids = [
      for (final n in _loose(root)) _At(place: _Place.inline, child: build(n)),
    ];
    if (kids.length == 1) return kids.single;
    return across
        ? Wrap(spacing: Gap.xs, runSpacing: Gap.xs, crossAxisAlignment: WrapCrossAlignment.center, children: kids)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Gap.xs,
            children: kids,
          );
  }

  static Key? _key(MiniNode n) => switch (n.key) {
        null => null,
        final Object k => ValueKey(k),
      };

  /// 有处理函数就给一个回调。
  VoidCallback? tap(MiniNode n, [String k = 'onPress']) => switch (n.handler(k)) {
        final int id => () => send(id),
        null => null,
      };

  ValueChanged<T>? change<T>(MiniNode n, [String k = 'onChange']) => switch (n.handler(k)) {
        final int id => (T v) => send(id, v),
        null => null,
      };

  /// 整页。Page 必须是应用的根。Page 里套的 Page 是压在上面的下一页（见 [MiniPages]），
  /// 不画在这一页里。
  static const _blocks = {'Stack', 'Grid', 'Box', 'Text', 'Image', 'Button', 'Ring', 'Canvas', 'AskRemi'};

  /// 放在卡片里时画成一行的：清空、删除按钮。
  static bool _isRowButton(MiniNode n) => n.type == 'Button' && n.flag('danger');

  /// 积木要留页边距；Motion、Layers、跟手的 Gesture 看里面放的是什么。
  static bool _isBlock(MiniNode n) {
    if (n.type != 'Motion' && n.type != 'Layers' && !(n.type == 'Gesture' && MiniHandGesture.needed(n))) {
      return _blocks.contains(n.type);
    }
    return n.children.isEmpty || _isBlock(n.children.first);
  }

  /// [banner] 是 App 加在标题下面的一条（见 permission_banner.dart）。
  Widget page(MiniNode root, {List<Widget> extra = const [], double bottom = 0, Widget? banner}) {
    // 运行时的根是页面栈：这里只画首页，压上去的页见 [MiniPages]。
    if (root.type == 'Pages') {
      return root.children.isEmpty ? const SizedBox.shrink() : page(root.children.first, extra: extra, banner: banner);
    }
    // 最外层的标签栏：当前那一格的页，底部浮着标签栏。
    if (root.type == 'Tabs') return _MiniTabs(n: root, r: this, extra: extra, banner: banner);
    // 面板单独截图时（调试工具）：照面板的样子画在空页上。
    if (root.type == 'Sheet') {
      return Builder(
        builder: (context) => SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(floatGap),
              child: Material(
                color: context.colors.surface,
                shape: rucShape(Radii.sheet),
                clipBehavior: Clip.antiAlias,
                child: sheet(root),
              ),
            ),
          ),
        ),
      );
    }
    // App 原来的整页：它自己管安全区。
    if (root.type == 'Original') return build(root);
    if (root.type != 'Page') return Scaffold(body: SafeArea(child: build(root)));
    final actions = (root.props['actions'] as List<Object?>?) ?? const [];
    refreshing.value = root.flag('refreshing');
    final refresh = root.handler('onRefresh');
    // 行的长按菜单打开时，同一页上其余各项变淡。
    final scroll = motions.cellOf(root.props['scroll']);
    Widget scrolled(Widget page) =>
        scroll == null ? page : MiniScrollValue(motions: motions, cell: scroll, child: page);
    return RucMenuFocus(
      child: scrolled(RucPage(
        bottomBar: _footer(root),
        title: root.str('title') ?? '',
        controller: controller,
        onRefresh: refresh == null ? null : () => _refresh(refresh),
        actions: [
          for (final a in actions.cast<Map<String, Object?>>())
            RucBarAction(
              icon: miniIcon(a['icon'] as String?) ?? Icons.more_horiz,
              tooltip: a['label'] as String? ?? '',
              onPressed: switch (a['onPress']) {
                {r'$h': final int id} => () => send(id),
                _ => null,
              },
            ),
          ...extra,
        ],
        slivers: [
          if (banner != null) SliverToBoxAdapter(key: const ValueKey('banner'), child: banner),
          // 长列表各自是一段 sliver；其余连着的放进一列，增删、显隐都有过渡（见 MiniAnimatedColumn）。
          for (final (i, run) in _runs(root.children).indexed)
            if (run.single?.type == 'VList')
              _virtual(run.single!)
            else
              SliverToBoxAdapter(
                key: ValueKey('run$i'),
                child: MiniAnimatedColumn(items: run.nodes, build: (c, _, _) => _pageChild(c)),
              ),
          SliverToBoxAdapter(child: SizedBox(height: Gap.xxl + bottomInset + bottom)),
        ],
      )),
    );
  }

  /// 页面底部固定的主按钮（Page 的 footer）。
  Widget? _footer(MiniNode page) {
    final f = page.props['footer'];
    if (f is! Map) return null;
    final id = switch (f['onPress']) {
      {r'$h': final int id} => id,
      _ => null,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
      child: RucButton(
        label: f['label'] as String? ?? '',
        primary: true,
        busy: f['busy'] == true,
        onPressed: f['disabled'] == true || id == null ? null : () => send(id),
      ),
    );
  }

  /// 从底部弹出的面板（open 时给了 sheet）：里面那个 Page 的标题是面板标题，孩子照分组卡片
  /// 那样排，footer 是面板底部的主按钮。
  Widget sheet(MiniNode node) {
    final page = node.type == 'Page' ? node : node.children.where((c) => c.type == 'Page').firstOrNull;
    if (page == null) return const SizedBox.shrink();
    final f = _footer(page);
    return RucMenuFocus(
      child: RucSheetFrame(
        title: page.str('title'),
        action: f,
        children: [
          for (final c in page.children)
            if (c.type != 'Page' && c.type != 'Empty') _pageChild(c),
        ],
      ),
    );
  }

  /// 页面的 refreshing：应用在下拉刷新的那件事做完之前为真。
  final refreshing = ValueNotifier(false);

  /// 下拉刷新：交给应用，等它的 refreshing 先变真再变假（最多等 15 秒）。应用一直没
  /// 置真（没用 resource 之类的）就当作立即做完。
  Future<void> _refresh(int handler) async {
    send(handler);
    final started = Completer<void>();
    final done = Completer<void>();
    void listen() {
      if (refreshing.value && !started.isCompleted) started.complete();
      if (!refreshing.value && started.isCompleted && !done.isCompleted) done.complete();
    }

    refreshing.addListener(listen);
    try {
      await started.future.timeout(const Duration(milliseconds: 400));
      await done.future.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      // 没等到：收起转圈，结果到了界面自己会更新。
    } finally {
      refreshing.removeListener(listen);
    }
  }

  /// 页面上直接放的一个孩子。积木和分组卡片左右对齐，作者不用知道页边距。
  Widget _pageChild(MiniNode c) => _isBlock(c)
      ? Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, Gap.s),
          child: _At(place: _Place.nested, child: build(c)),
        )
      : build(c);

  /// 把页面的孩子按长列表切开：长列表单独一段，其余连着的一段。压上去的页与空位不画。
  static List<({List<MiniNode> nodes, MiniNode? single})> _runs(List<MiniNode> children) {
    final runs = <({List<MiniNode> nodes, MiniNode? single})>[];
    var current = <MiniNode>[];
    for (final c in children) {
      if (c.type == 'Page' || c.type == 'Empty') continue;
      if (c.type == 'VList') {
        runs.add((nodes: current, single: null));
        runs.add((nodes: const [], single: c));
        current = [];
      } else {
        current.add(c);
      }
    }
    runs.add((nodes: current, single: null));
    return runs;
  }

  /// 长列表：JS 只交了 from 起的一段行。建到这段边上或段外时请 JS 挪窗口；段外的行先
  /// 用同高的空白占位，JS 交回来就换上。
  Widget _virtual(MiniNode n) {
    final count = n.number('count')!.toInt();
    final from = n.number('from')!.toInt();
    final rows = n.children;
    final handler = n.handler('onRange');
    void ask(int i) {
      if (handler == null || _asked == (handler, from)) return;
      _asked = (handler, from);
      final e = epoch;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (e == epoch) send(handler, i);
      });
    }

    return SliverList.builder(
      itemCount: count,
      itemBuilder: (context, i) {
        final k = i - from;
        if (k < 0 || k >= rows.length) {
          ask(i);
          blanks++;
          return const SizedBox(height: 64);
        }
        if ((k >= rows.length - 15 && from + rows.length < count) || (k < 15 && from > 0)) ask(i);
        return build(rows[k]);
      },
    );
  }
}

// ---- 令牌 ----

double miniGap(String? name) => switch (name) {
      'xs' => Gap.xs,
      's' => Gap.s,
      'm' => Gap.m,
      'l' => Gap.l,
      'xl' => Gap.xl,
      'xxl' => Gap.xxl,
      _ => 0,
    };

double miniRadius(String? name) => switch (name) {
      'card' => Radii.card,
      'control' => Radii.control,
      'inner' => Radii.inner,
      'mark' => Radii.mark,
      'pill' => Radii.pill,
      _ => 0,
    };

Color? miniColor(RucColors c, String? name) => switch (name) {
      'primary' => c.textPrimary,
      'secondary' => c.textSecondary,
      'tertiary' => c.textTertiary,
      'surface' => c.surface,
      'surfaceMuted' => c.surfaceMuted,
      'background' => c.background,
      'positive' => c.positive,
      'warning' => c.warning,
      'accent' => c.brand,
      'onAccent' => c.surface,
      _ => switch (courseTone(name)) {
          final int i => c.courses[i % c.courses.length].surface,
          null => null,
        },
    };

/// 课程的颜色 `course0`～`course19`：色板里第几个。别的名字为 null。
int? courseTone(Object? name) =>
    name is String && name.startsWith('course') ? int.tryParse(name.substring('course'.length))?.abs() : null;

/// 有底色的一块（课程块、考试）里默认的字色与字号：应用加的字没写就用这个，才和原来的字是一套。
class MiniInk extends InheritedWidget {
  const MiniInk({super.key, this.ink, this.role = MiniInkRole.body, required super.child});

  /// 为 null 时照平常的颜色。
  final Color? ink;
  final MiniInkRole role;

  static MiniInk? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<MiniInk>();

  /// 写着的颜色：深浅几档的字在有底色的地方照 [ink] 取。
  Color? tone(RucColors c, String? name) {
    final ink = this.ink;
    if (ink == null) return miniColor(c, name);
    return switch (name) {
      null || 'primary' => ink,
      'secondary' => ink.withValues(alpha: 0.75),
      'tertiary' => ink.withValues(alpha: 0.6),
      _ => miniColor(c, name),
    };
  }

  @override
  bool updateShouldNotify(MiniInk old) => ink != old.ink || role != old.role;
}

/// 没写 role 的字多大。
enum MiniInkRole { body, meta, cell }

/// Material 3 的文字角色对到 RucTypography。
TextStyle miniRole(RucTypography t, String? role) => switch (role) {
      'displayLarge' || 'displayMedium' => t.figureXL,
      'displaySmall' => t.figureL,
      'headlineLarge' => t.pageTitle,
      'headlineMedium' => t.figureM,
      'headlineSmall' || 'titleLarge' => t.heading,
      'titleMedium' => t.rowTitle,
      'titleSmall' => t.label,
      'bodySmall' || 'labelMedium' => t.rowMeta,
      'labelLarge' => t.button,
      'labelSmall' => t.badge,
      _ => t.body,
    };

/// 应用能用的图标：Material Symbols 里常用的一组（描边样式），名字统一成小驼峰。只开放这一组，
/// 风格才一致；要加就在这里和 sdk/ui.ts 的 IconName 一起加。
const _icons = <String, IconData>{
  'add': Icons.add,
  'remove': Icons.remove,
  'check': Icons.check,
  'close': Icons.close,
  'edit': Icons.edit_outlined,
  'delete': Icons.delete_outline,
  'copy': Icons.content_copy,
  'share': Icons.ios_share,
  'more': Icons.more_horiz,
  'search': Icons.search,
  'filter': Icons.tune,
  'sort': Icons.sort,
  'settings': Icons.settings_outlined,
  'refresh': Icons.refresh,
  'sync': Icons.sync,
  'undo': Icons.undo,
  'redo': Icons.redo,
  'paste': Icons.content_paste,
  'chevronRight': Icons.chevron_right,
  'chevronLeft': Icons.chevron_left,
  'chevronDown': Icons.expand_more,
  'chevronUp': Icons.expand_less,
  'arrowUp': Icons.arrow_upward,
  'arrowDown': Icons.arrow_downward,
  'arrowForward': Icons.arrow_forward,
  'openInNew': Icons.open_in_new,
  'download': Icons.download,
  'upload': Icons.upload,
  'send': Icons.send_outlined,
  'login': Icons.login,
  'logout': Icons.logout,
  'home': Icons.home_outlined,
  'list': Icons.list,
  'grid': Icons.grid_view,
  'dashboard': Icons.dashboard_outlined,
  'inbox': Icons.inbox_outlined,
  'history': Icons.history,
  'bookmark': Icons.bookmark_border,
  'favorite': Icons.favorite_border,
  'star': Icons.star_outline,
  'flag': Icons.outlined_flag,
  'tag': Icons.sell_outlined,
  'pin': Icons.push_pin_outlined,
  'lock': Icons.lock_outline,
  'unlock': Icons.lock_open,
  'key': Icons.key_outlined,
  'visibility': Icons.visibility_outlined,
  'visibilityOff': Icons.visibility_off_outlined,
  'info': Icons.info_outline,
  'help': Icons.help_outline,
  'warning': Icons.warning_amber,
  'error': Icons.error_outline,
  'block': Icons.block,
  'done': Icons.check_circle_outline,
  'task': Icons.task_alt,
  'checklist': Icons.checklist,
  'pending': Icons.pending_outlined,
  'calendar': Icons.calendar_today_outlined,
  'today': Icons.today_outlined,
  'event': Icons.event,
  'clock': Icons.schedule,
  'alarm': Icons.alarm,
  'timer': Icons.timer_outlined,
  'hourglass': Icons.hourglass_empty,
  'repeat': Icons.repeat,
  'notifications': Icons.notifications_none,
  'notificationsOff': Icons.notifications_off_outlined,
  'campaign': Icons.campaign_outlined,
  'place': Icons.place_outlined,
  'map': Icons.map_outlined,
  'navigation': Icons.navigation_outlined,
  'directions': Icons.directions_walk,
  'run': Icons.directions_run,
  'bike': Icons.pedal_bike,
  'bus': Icons.directions_bus_outlined,
  'car': Icons.directions_car_outlined,
  'train': Icons.train_outlined,
  'flight': Icons.flight,
  'parking': Icons.local_parking,
  'building': Icons.apartment,
  'room': Icons.meeting_room_outlined,
  'store': Icons.storefront_outlined,
  'restaurant': Icons.restaurant,
  'coffee': Icons.local_cafe_outlined,
  'shopping': Icons.shopping_bag_outlined,
  'cart': Icons.shopping_cart_outlined,
  'laundry': Icons.local_laundry_service_outlined,
  'shower': Icons.shower_outlined,
  'hospital': Icons.local_hospital_outlined,
  'medical': Icons.medical_services_outlined,
  'health': Icons.health_and_safety_outlined,
  'fitness': Icons.fitness_center,
  'sports': Icons.sports_basketball_outlined,
  'sleep': Icons.bedtime_outlined,
  'sun': Icons.wb_sunny_outlined,
  'moon': Icons.dark_mode_outlined,
  'cloud': Icons.cloud_outlined,
  'umbrella': Icons.umbrella_outlined,
  'thermometer': Icons.thermostat,
  'bolt': Icons.bolt,
  'water': Icons.water_drop_outlined,
  'eco': Icons.eco_outlined,
  'pets': Icons.pets,
  'package': Icons.inventory_2_outlined,
  'locker': Icons.grid_view_outlined,
  'card': Icons.credit_card,
  'wallet': Icons.account_balance_wallet_outlined,
  'payments': Icons.payments_outlined,
  'receipt': Icons.receipt_long_outlined,
  'gift': Icons.card_giftcard,
  'trendingUp': Icons.trending_up,
  'trendingDown': Icons.trending_down,
  'chart': Icons.bar_chart,
  'pie': Icons.pie_chart_outline,
  'timeline': Icons.timeline,
  'book': Icons.menu_book_outlined,
  'library': Icons.local_library_outlined,
  'school': Icons.school_outlined,
  'grade': Icons.grade_outlined,
  'assignment': Icons.assignment_outlined,
  'quiz': Icons.quiz_outlined,
  'science': Icons.science_outlined,
  'computer': Icons.computer,
  'article': Icons.article_outlined,
  'newspaper': Icons.newspaper,
  'description': Icons.description_outlined,
  'folder': Icons.folder_outlined,
  'attach': Icons.attach_file,
  'link': Icons.link,
  'print': Icons.print_outlined,
  'qrCode': Icons.qr_code,
  'scan': Icons.qr_code_scanner,
  'image': Icons.image_outlined,
  'camera': Icons.photo_camera_outlined,
  'video': Icons.videocam_outlined,
  'music': Icons.music_note,
  'mic': Icons.mic_none,
  'volume': Icons.volume_up_outlined,
  'play': Icons.play_arrow,
  'pause': Icons.pause,
  'stop': Icons.stop,
  'skipNext': Icons.skip_next,
  'sms': Icons.sms_outlined,
  'chat': Icons.chat_bubble_outline,
  'mail': Icons.mail_outline,
  'phone': Icons.phone_outlined,
  'wifi': Icons.wifi,
  'person': Icons.person_outline,
  'group': Icons.group_outlined,
  'id': Icons.badge_outlined,
  'celebration': Icons.celebration_outlined,
  'trophy': Icons.emoji_events_outlined,
  'lightbulb': Icons.lightbulb_outline,
  'palette': Icons.palette_outlined,
  'translate': Icons.translate,
  'language': Icons.language,
  'sparkle': Icons.auto_awesome_outlined,
};

IconData? miniIcon(String? name) => _icons[name];

/// 节点的文字：text 参数，没有就把子节点里的文字连起来（JSX 里写在标签中间的字）。
String miniText(MiniNode n, [String prop = 'text']) =>
    n.str(prop) ?? n.str('label') ?? n.children.where((c) => c.type == 'Text').map((c) => c.str('text') ?? '').join();

const _tabular = [FontFeature.tabularFigures()];

/// 换了图标（播放变成暂停）：在原处交替。
Widget _swapIcon(Icon icon) =>
    RucSwitcher(fast: true, scale: true, glass: true, alignment: Alignment.center, child: icon);

/// 一个值：带数字的变了滚过去，别的（「晴」变成「多云」）交替。
class MiniValueText extends StatelessWidget {
  const MiniValueText(this.text, {super.key, this.style, this.suffix, this.suffixStyle});

  final String text;
  final TextStyle? style;

  /// 紧跟在后面的单位。
  final String? suffix;
  final TextStyle? suffixStyle;

  static final _digit = RegExp(r'\d');

  @override
  Widget build(BuildContext context) => RucSwitcher(
        fast: true,
        glass: true,
        alignment: Alignment.centerLeft,
        child: _digit.hasMatch(text)
            ? RucNumberText(text, key: const ValueKey(true), style: style, suffix: suffix, suffixStyle: suffixStyle)
            : Text.rich(
                TextSpan(children: [
                  TextSpan(text: text, style: style),
                  if (suffix case final s?) TextSpan(text: s, style: suffixStyle),
                ]),
                key: ValueKey(text),
              ),
      );
}

// ---- 节点 ----

/// 只有一个孩子就直接用它，几个就竖着排。
Widget _only(MiniNode n, MiniRenderer r) => n.children.length == 1
    ? r.build(n.children.single)
    : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: r.children(n));

class _NodeView extends StatelessWidget {
  const _NodeView(this.n, this.r, {super.key, this.scrolling = false});

  /// 外面已经接上 scroll。
  final bool scrolling;

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final n = this.n;
    if (n.type == 'Text' && MiniMotionProps.needed(n)) {
      return MiniMotionProps(
        motions: r.motions,
        nodes: [n],
        builder: (_, now) => _NodeView(now.single, r),
      );
    }
    switch (n.type) {
      // ---- 语义组件 ----
      case 'Section':
        return _Section(n, r);
      // wrap 交回并排的几个（<>…</>）。
      case 'Pieces':
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: r.children(n),
        );
      case 'Row':
        final value = n.str('value');
        final valueText = value == null
            ? null
            // 值变了交替。长列表里一行滚出去、换成别的一行时标题跟着换，那不是变化，不交替。
            : RucSwitcher(
                key: ValueKey(n.str('title')),
                fast: true,
                glass: true,
                alignment: Alignment.centerRight,
                child: Text(
                  value,
                  key: ValueKey(value),
                  style: t.body.copyWith(color: miniColor(c, n.str('valueTone')) ?? c.textSecondary),
                ),
              );
        // 给了 selected（真或假）就是可选的一行：行尾一个勾选圈，同 Checklist。
        final selectable = n.props.containsKey('selected');
        final selected = n.flag('selected');
        final status = n.str('status');
        final statusTag = status == null ? null : RucStatusTag(label: status, tone: miniColor(c, n.str('statusTone')));
        Widget row = RucListRow(
          title: n.str('title') ?? miniText(n),
          meta: n.str('meta'),
          badge: n.str('badge'),
          marked: n.flag('marked'),
          trailing: !selectable && statusTag == null
              ? valueText
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: Gap.m,
                  children: [
                    ?statusTag,
                    ?valueText,
                    if (selectable) RucTick(on: selected),
                  ],
                ),
          onTap: r.tap(n),
        );
        final menu = _menuItems(n.props['menu'], r);
        if (menu.isNotEmpty) {
          final inner = row;
          row = RucLongPressMenu(
            groups: () => menu,
            semanticLabel: n.str('title') ?? '更多',
            builder: (context, open) => GestureDetector(onLongPress: open, child: inner),
          );
        }
        final swipe = MiniSwipeAction.of(n);
        if (swipe.isNotEmpty) row = MiniSwipeRow(actions: swipe, onAction: (id) => r.send(id), child: row);
        return row;
      case 'Gesture':
        final child = _only(n, r);
        return MiniHandGesture.needed(n)
            ? MiniHandGesture(n: n, motions: r.motions, send: r.send, child: child)
            : MiniGesture(n: n, send: r.send, child: child);
      case 'Motion':
        return MiniMotion(n, r.motions, child: n.children.isEmpty ? null : _only(n, r));
      case 'Layers':
        return MiniLayers(n, r.children(n));
      case 'Field':
        return switch (n.str('type')) {
          'text' || 'number' || 'password' => _InputField(n, r),
          _ => _Field(n, r),
        };
      case 'Search':
        return _Search(n, r);
      case 'Choice':
        return _Choice(n, r);
      case 'Segmented':
        final options = _options(n.props['options']);
        final onChange = r.change<Object?>(n);
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: _side(context), vertical: Gap.s),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: RucSegmented(
              labels: [for (final o in options) o.$2],
              selected: options.indexWhere((o) => o.$1 == n.props['value']),
              onChanged: (i) => onChange?.call(options[i].$1),
              onSurface: _At.of(context) != _Place.page,
            ),
          ),
        );
      case 'IconButton':
        return _IconButton(n, r);
      case 'LoadMore':
        return RucLoadMore(
          hasMore: n.flag('hasMore'),
          busy: n.flag('busy'),
          label: n.str('label') ?? '加载更多',
          onLoadMore: r.tap(n) ?? () {},
          buttonPadding: EdgeInsets.fromLTRB(_side(context), Gap.l, _side(context), 0),
          children: const [],
        );
      case 'Stat':
        return _Stat(n);
      case 'Button' when n.flag('danger') && _At.of(context) == _Place.card:
        return SettingsTile(
          title: miniText(n),
          destructive: true,
          onTap: n.flag('disabled') || n.flag('busy') ? null : r.tap(n),
        );
      case 'Button':
        return RucButton(
          label: miniText(n),
          icon: miniIcon(n.str('icon')),
          primary: n.flag('primary'),
          muted: n.flag('muted'),
          danger: n.flag('danger'),
          busy: n.flag('busy'),
          hug: _At.of(context) == _Place.inline,
          onPressed: n.flag('disabled') ? null : r.tap(n),
        );
      case 'Toggle':
        final onChange = r.change<bool>(n);
        return SettingsSwitchTile(
          title: n.str('label') ?? '',
          subtitle: n.str('detail'),
          value: n.flag('value'),
          onChanged: onChange,
        );
      case 'Link':
        return SettingsTile(
          title: n.str('label') ?? '',
          subtitle: n.str('detail'),
          value: n.str('value'),
          onTap: r.tap(n),
        );
      case 'Slider':
        return _Slider(n, r);
      case 'Chips':
        return _Chips(n, r);
      case 'Progress':
        return _Progress(n);
      case 'Loading':
        // 进度未知的等待：300 毫秒后才出转圈，快的时候不闪一下。
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: Gap.xxl),
          child: Center(child: RucDelayedSpinner(size: 24)),
        );
      case 'Checklist':
        return _Checklist(n, r);
      case 'Chart':
        return _Chart(n);
      case 'Ring':
        final parts = miniRingParts(n.props, c);
        final kids = r.children(n);
        // 只占环自己的大小：放在居中的 Stack 里就居中，放在页面上靠左。
        return Align(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: 1,
          heightFactor: 1,
          child: MiniRing(
            parts: parts,
            max: miniRingMax(n.props, parts),
            // 浅色下 surfaceMuted 与页面底色相同，放在页面上看不见底圈。
            track: c.border,
            size: n.number('size')?.toDouble() ?? 72,
            thickness: n.number('thickness')?.toDouble(),
            child: kids.isEmpty
                ? null
                : _At(
                    place: _Place.nested,
                    child: kids.length == 1 ? kids.single : Column(mainAxisSize: MainAxisSize.min, children: kids),
                  ),
          ),
        );
      case 'Canvas':
        return MiniCanvas(n, r, key: ValueKey(n.id));
      case 'Badge':
        return _Badge(n);
      case 'Message':
        final kind = n.str('kind');
        return RucMessage(
          text: n.str('text') ?? miniText(n),
          detail: n.str('detail'),
          icon: miniIcon(n.str('icon')) ??
              switch (kind) {
                'error' => Icons.error_outline,
                'empty' => Icons.inbox_outlined,
                _ => null,
              },
          actionLabel: n.str('actionLabel'),
          onAction: r.tap(n, 'onAction'),
        );
      case 'Menu':
        return _Menu(n, r);
      case 'AskRemi':
        final ask = r.onAskRemi;
        if (ask == null) return const SizedBox.shrink();
        return RucButton(
          label: n.str('label') ?? '问 Remi',
          icon: Icons.auto_awesome_outlined,
          muted: true,
          onPressed: () => ask(n.str('prompt') ?? '', n.props['context']),
        );

      // 什么都不画的组件（Notification、Reminder 等）。
      case 'Empty':
        return const SizedBox.shrink();

      case 'Original':
        return r.original?.call(n) ?? const SizedBox.shrink();

      // 多节点组件的外层，平时已在树里摊平；只有当了整棵树的根时才走到这里。
      case 'Group':
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final c in n.children) r.build(c)]);

      // ---- 布局积木 ----
      case 'Stack':
        return _Stack(n, r);
      case 'Grid':
        return _Grid(n, r);
      case 'Box':
        return _Box(n, r);
      case 'Text':
        final ink = MiniInk.of(context);
        var style = switch (ink?.role) {
          MiniInkRole.meta when n.str('role') == null => t.rowMeta,
          MiniInkRole.cell when n.str('role') == null => t.cellMeta,
          _ => miniRole(t, n.str('role')),
        };
        if (ink?.tone(c, n.str('tone')) ?? miniColor(c, n.str('tone')) case final Color color) {
          style = style.copyWith(color: color);
        } else if (_OnAccent.of(context)) {
          style = style.copyWith(color: c.surface);
        }
        if (n.flag('numeric')) style = style.copyWith(fontFeatures: _tabular);
        if (n.flag('strike')) style = style.copyWith(decoration: TextDecoration.lineThrough);
        final lines = n.number('maxLines')?.toInt();
        Widget text(String value) => Text(
              value,
              style: style,
              maxLines: lines,
              overflow: lines == null ? null : TextOverflow.ellipsis,
              textAlign: switch (n.str('align')) {
                'center' => TextAlign.center,
                'end' => TextAlign.end,
                _ => null,
              },
            );
        if (miniTime(n.props['time']) case final at?) {
          return MiniTimeText(at: at, format: n.str('format'), past: n.str('past'), builder: text);
        }
        return Text(
          n.str('text') ?? miniText(n),
          style: style,
          maxLines: lines,
          overflow: lines == null ? null : TextOverflow.ellipsis,
          textAlign: switch (n.str('align')) {
            'center' => TextAlign.center,
            'end' => TextAlign.end,
            _ => null,
          },
        );
      case 'Icon':
        return _swapIcon(
          Icon(miniIcon(n.str('name')) ?? Icons.help_outline,
              key: ValueKey(n.str('name')),
              size: n.number('size')?.toDouble() ??
                  switch (MiniInk.of(context)?.role) { MiniInkRole.cell => 12, MiniInkRole.meta => 16, _ => 20 },
              color: MiniInk.of(context)?.tone(c, n.str('tone')) ?? miniColor(c, n.str('tone')) ?? c.textSecondary),
        );
      case 'Image':
        final src = Uri.tryParse(n.str('src') ?? '');
        final radius = miniRadius(n.str('radius'));
        final height = n.number('height')?.toDouble();
        if ((src, r.media) case (final src?, final media?) when src.isScheme('media')) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: _MediaImage(media, src.path, height: height ?? 160),
          );
        }
        if (src == null || !(src.isScheme('https') || src.isScheme('http'))) return const SizedBox.shrink();
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: RucNetworkImage(src, height: height ?? 160, keep: false),
        );
      case 'Spacer':
        return SizedBox.square(dimension: miniGap(n.str('size') ?? 'm'));
      case 'Scroll' when r.motions.cellOf(n.props['scroll']) != null && !scrolling:
        return MiniScrollValue(
          motions: r.motions,
          cell: r.motions.cellOf(n.props['scroll'])!,
          child: _NodeView(n, r, scrolling: true),
        );
      case 'Scroll':
        final horizontal = n.str('dir') != 'column';
        final gap = miniGap(n.str('gap'));
        return SingleChildScrollView(
          scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
          padding: EdgeInsets.symmetric(horizontal: horizontal ? pageInset : 0),
          child: horizontal
              ? Row(spacing: gap, crossAxisAlignment: CrossAxisAlignment.start, children: r.children(n))
              : Column(spacing: gap, crossAxisAlignment: CrossAxisAlignment.stretch, children: r.children(n)),
        );
      case 'VList':
        // 不在页面最外层的长列表（比如放在 Section 里）：不按需，直接全画。
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: r.children(n));
      default:
        return Padding(
          padding: const EdgeInsets.all(Gap.s),
          child: Text('不认识的组件 ${n.type}', style: t.rowMeta.copyWith(color: c.warning)),
        );
    }
  }
}

class _Section extends StatelessWidget {
  const _Section(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final title = n.str('title');
    final more = r.tap(n, 'more');
    final kids = [for (final k in n.children) if (k.type != 'Empty') k];
    if (kids.isEmpty && title == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: Gap.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null || more != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.l, 0, pageInset + Gap.xs, Gap.s),
              child: Row(
                children: [
                  Expanded(child: Text(title ?? '', style: t.label.copyWith(color: c.textSecondary))),
                  if (more != null) RucTextButton(label: n.str('moreLabel') ?? '全部', onPressed: more),
                ],
              ),
            ),
          if (r.change<Object?>(n, 'onMove') case final ValueChanged<Object?> move)
            _Reorder(kids: kids, r: r, onMove: move)
          else
            MiniAnimatedColumn(items: kids, build: (k, first, last) => _item(k, first, last, r)),
          RucMaybe(
            child: switch (n.str('note')) {
              final note? => Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(pageInset + Gap.l, Gap.s, pageInset + Gap.l, 0),
                  child: Text(note, style: t.rowMeta.copyWith(color: c.textTertiary)),
                ),
              null => null,
            },
          ),
        ],
      ),
    );
  }
}

/// 分组卡片里的一项。左滑的行自己吃掉首末行的留白（见 [MiniRowPad]）。
Widget _item(MiniNode n, bool first, bool last, MiniRenderer r) {
  if (n.type != 'Row' || MiniSwipeAction.of(n).isEmpty) {
    // 积木在卡片里和行的文字左右对齐；行、输入框这类自己带着行的内边距。
    final child = MiniRenderer._isBlock(n) && !MiniRenderer._isRowButton(n)
        ? Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
            child: _At(place: _Place.nested, child: r.build(n)),
          )
        : _At(place: _Place.card, child: r.build(n));
    return RucGroupedItem(first: first, last: last, child: child);
  }
  return Builder(builder: (context) {
    const radius = Radius.circular(Radii.card);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      decoration: ShapeDecoration(
        color: context.colors.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: first ? radius : Radius.zero, bottom: last ? radius : Radius.zero),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: MiniRowPad(padding: EdgeInsets.only(top: first ? Gap.s : 0, bottom: last ? Gap.s : 0), child: r.build(n)),
    );
  });
}

/// Section 给了 onMove：长按一行拖动排序。拖的时候全在原生这边，松手把 [从, 到] 交给
/// JS；JS 交回新的树之前先按拖完的顺序摆着，不闪回去。
class _Reorder extends StatefulWidget {
  const _Reorder({required this.kids, required this.r, required this.onMove});

  final List<MiniNode> kids;
  final MiniRenderer r;
  final ValueChanged<Object?> onMove;

  @override
  State<_Reorder> createState() => _ReorderState();
}

class _ReorderState extends State<_Reorder> {
  late List<MiniNode> _order = widget.kids;

  @override
  void didUpdateWidget(_Reorder old) {
    super.didUpdateWidget(old);
    if (old.kids != widget.kids) _order = widget.kids;
  }

  @override
  Widget build(BuildContext context) {
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      buildDefaultDragHandles: false,
      itemCount: _order.length,
      // 拎起来时影子长出来，放下时收掉。
      proxyDecorator: (child, _, animation) => AnimatedBuilder(
        animation: animation,
        builder: (context, child) => Material(
          color: Colors.transparent,
          elevation: 6 * Motion.enterCurve.transform(animation.value),
          borderRadius: BorderRadius.circular(Radii.card),
          child: child,
        ),
        child: child,
      ),
      onReorderItem: (from, to) {
        if (to == from) return;
        setState(() {
          _order = [..._order];
          _order.insert(to, _order.removeAt(from));
        });
        widget.onMove([from, to]);
      },
      itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
        key: ValueKey(_order[i].key ?? _order[i].id),
        index: i,
        child: _item(_order[i], i == 0, i == _order.length - 1, widget.r),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.n);

  final MiniNode n;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final delta = n.number('delta');
    final caption = n.str('caption');
    final unit = n.str('unit');
    final label = n.str('label');
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _side(context), vertical: Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (label != null) Text(label, style: t.label.copyWith(color: c.textSecondary)),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              MiniValueText(n.str('value') ?? '', style: t.figureL.copyWith(fontFeatures: _tabular)),
              if (unit != null) ...[
                const SizedBox(width: Gap.xs),
                Text(unit, style: t.unit),
              ],
              RucSwitcher(
                fast: true,
                glass: true,
                alignment: Alignment.centerLeft,
                child: delta == null || delta == 0
                    // 空的字，不用空盒子：这一行按基线对齐，放在 Grid 里要量高，没有基线会报错。
                    ? const Text('')
                    : Padding(
                        key: ValueKey(delta),
                        padding: const EdgeInsets.only(left: Gap.s),
                        child: Text(
                          '${delta > 0 ? '+' : '−'}${_trim(delta.abs())}',
                          style: t.rowMeta.copyWith(
                            color: delta > 0 ? c.positive : c.warning,
                            fontFeatures: _tabular,
                          ),
                        ),
                      ),
              ),
            ],
          ),
          if (caption != null) Text(caption, style: t.rowMeta),
        ],
      ),
    );
  }

  static String _trim(num v) => v is int || v == v.roundToDouble() ? '${v.round()}' : '$v';
}

/// 拖动时只在原生这边动，松手才把值交给 JS。
class _Slider extends StatefulWidget {
  const _Slider(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  State<_Slider> createState() => _SliderState();
}

class _SliderState extends State<_Slider> {
  double? _dragging;

  /// 松手后等 JS 交回新值。等的时候又拖起来就不等了，不然拖到一半被放回旧值。
  Timer? _answer;

  @override
  void dispose() {
    _answer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final n = widget.n;
    final min = n.number('min')?.toDouble() ?? 0;
    final max = n.number('max')?.toDouble() ?? 100;
    final step = n.number('step')?.toDouble() ?? 1;
    final value = (_dragging ?? n.number('value')?.toDouble() ?? min).clamp(min, max);
    final onChange = widget.r.change<num>(n);
    final number = step >= 1 ? '${value.round()}' : value.toStringAsFixed(1);
    final shown = switch (n.str('unit')) {
      null => number,
      '%' => '$number%',
      final unit => '$number $unit',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(n.str('label') ?? '', style: t.rowTitle)),
              Text(shown, style: t.body.copyWith(color: c.textSecondary, fontFeatures: _tabular)),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: c.textPrimary,
              inactiveTrackColor: c.surfaceMuted,
              thumbColor: c.textPrimary,
              overlayColor: c.textPrimary.withValues(alpha: .08),
              trackHeight: 4,
              activeTickMarkColor: Colors.transparent,
              inactiveTickMarkColor: Colors.transparent,
            ),
            child: Slider(
              value: value,
              min: min,
              max: max,
              divisions: step > 0 ? math.max(1, ((max - min) / step).round()) : null,
              onChanged: onChange == null
                  ? null
                  : (v) {
                      _answer?.cancel();
                      setState(() => _dragging = v);
                    },
              onChangeEnd: onChange == null
                  ? null
                  : (v) {
                      onChange(step >= 1 ? v.round() : v);
                      // JS 交回新值之前先停在松手的位置，不跳回旧值。
                      _answer?.cancel();
                      _answer = Timer(const Duration(milliseconds: 300), () => setState(() => _dragging = null));
                    },
            ),
          ),
        ],
      ),
    );
  }
}

/// 选项：字符串，或 {value, label}。
List<(Object?, String)> _options(Object? raw) => [
      for (final o in (raw as List<Object?>?) ?? const [])
        switch (o) {
          {'value': final v, 'label': final String l} => (v, l),
          final Object o => (o, '$o'),
          null => (null, ''),
        },
    ];

class _Chips extends StatelessWidget {
  const _Chips(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final onChange = r.change<Object?>(n);
    final value = n.props['value'];
    final multiple = n.flag('multiple');
    final picked = multiple ? [...?(value as List<Object?>?)] : const <Object?>[];
    void toggle(Object? v) {
      if (onChange == null) return;
      if (!multiple) return onChange(v);
      onChange(
        picked.contains(v)
            ? [
                for (final x in picked)
                  if (x != v) x,
              ]
            : [...picked, v],
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: _side(context), vertical: Gap.xs),
      child: Row(
        spacing: Gap.s,
        children: [
          for (final (v, label) in _options(n.props['options']))
            RucChip(
              label: label,
              selected: multiple ? picked.contains(v) : v == value,
              muted: _At.of(context) != _Place.page,
              onPressed: () => toggle(v),
            ),
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.n);

  final MiniNode n;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final value = n.number('value')?.toDouble() ?? 0;
    final max = n.number('max')?.toDouble() ?? 1;
    final label = n.str('label');
    final fraction = max <= 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
    String fmt(double v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _side(context), vertical: Gap.s),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Gap.s,
        children: [
          Row(
            children: [
              Expanded(child: Text(label ?? '', style: t.rowTitle)),
              RucNumberText('${fmt(value)} / ${fmt(max)}',
                  value: value, style: t.rowMeta.copyWith(fontFeatures: _tabular)),
            ],
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.pill),
            child: SizedBox(
              height: 6,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: c.surfaceMuted),
                  TweenAnimationBuilder<double>(
                    tween: Tween(end: fraction),
                    duration: Motion.reduced(context) ? Duration.zero : Motion.enter,
                    curve: Motion.enterCurve,
                    builder: (_, f, _) => FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: f,
                      child: ColoredBox(color: miniColor(c, n.str('tone')) ?? c.textPrimary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Checklist extends StatelessWidget {
  const _Checklist(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final onChange = r.change<List<Object?>>(n);
    final done = ((n.props['value'] as List<Object?>?) ?? const []).toSet();
    final items = _options(n.props['items']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (v, label) in items)
          InkWell(
            onTap: onChange == null
                ? null
                : () => onChange([
                      for (final (x, _) in items)
                        if (x == v ? !done.contains(v) : done.contains(x)) x,
                    ]),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
              child: Row(
                spacing: Gap.m,
                children: [
                  RucTick(on: done.contains(v)),
                  Expanded(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: done.contains(v) ? 1 : 0),
                      duration: Motion.press,
                      curve: Motion.pressCurve,
                      builder: (context, at, _) => Text(
                        label,
                        style: t.rowTitle.copyWith(
                          color: Color.lerp(t.rowTitle.color ?? c.textPrimary, c.textTertiary, at),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 图表的一组数：名字、颜色、按标签排好的值（这一组没有的标签为空）。
typedef _Series = ({String name, Color color, List<double?> values});

/// 参考线：一个值、说明、颜色。
typedef _Mark = ({double y, String? label, Color color});

/// 图表：柱状或折线。data 是一组数；series 是几组（折线画几条、柱子并排），横轴标签按
/// 出现的先后合起来。marks 是横着的参考线（如「提醒线」），算范围时也算进去。
class _Chart extends StatelessWidget {
  const _Chart(this.n);

  final MiniNode n;

  static List<(String, double)> _points(Object? list) => [
        for (final d in (list as List<Object?>?) ?? const [])
          if (d case {'label': final Object label, 'value': final num value}) ('$label', value.toDouble()),
      ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final palette = [c.textPrimary, c.brand, c.positive, c.warning, c.textTertiary];
    final raw = <(String, Color?, List<(String, double)>)>[
      if (n.props['series'] case final List<Object?> list) ...[
        for (final m in list.whereType<Map<Object?, Object?>>())
          ('${m['name'] ?? ''}', miniColor(c, m['tone'] as String?), _points(m['data'])),
      ] else
        ('', miniColor(c, n.str('tone')), _points(n.props['data'])),
    ];
    final labels = <String>{
      for (final (_, _, points) in raw)
        for (final (label, _) in points) label,
    }.toList();
    final series = <_Series>[
      for (final (i, (name, color, points)) in raw.indexed)
        (
          name: name,
          color: color ?? palette[i % palette.length],
          values: [
            for (final l in labels) points.where((p) => p.$1 == l).firstOrNull?.$2,
          ],
        ),
    ];
    final marks = <_Mark>[
      for (final m in ((n.props['marks'] as List<Object?>?) ?? const []).whereType<Map<Object?, Object?>>())
        if (m['y'] case final num y)
          (y: y.toDouble(), label: m['label'] as String?, color: miniColor(c, m['tone'] as String?) ?? c.warning),
    ];
    final label = DefaultTextStyle.of(context).style.merge(t.rowMeta).copyWith(fontFeatures: _tabular);
    final chart = SizedBox(
      height: n.number('height')?.toDouble() ?? 160,
      child: _ChartBody(
        labels: labels,
        series: series,
        marks: marks,
        line: n.str('kind') == 'line',
        muted: c.surfaceMuted,
        // CustomPaint 里的字不继承 DefaultTextStyle，字体要自己并进来。
        label: label,
      ),
    );
    final legend = series.length > 1 && series.any((s) => s.name.isNotEmpty);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _side(context), vertical: Gap.m),
      child: legend
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              chart,
              const SizedBox(height: Gap.s),
              Wrap(spacing: Gap.m, runSpacing: Gap.xs, children: [
                for (final s in series)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: Gap.xs),
                    Text(s.name, style: label.copyWith(color: c.textSecondary)),
                  ]),
              ]),
            ])
          : chart,
    );
  }
}

/// 换了数据：还是那几个标签、那几组，柱子、折线从此刻的样子长到新的高度；标签都换了（翻到
/// 另一周）就整张交替，拿两组不相干的数对着变形只会看错。
class _ChartBody extends StatefulWidget {
  const _ChartBody({
    required this.labels,
    required this.series,
    required this.marks,
    required this.line,
    required this.muted,
    required this.label,
  });

  final List<String> labels;
  final List<_Series> series;
  final List<_Mark> marks;
  final bool line;
  final Color muted;
  final TextStyle label;

  @override
  State<_ChartBody> createState() => _ChartBodyState();
}

class _ChartBodyState extends State<_ChartBody> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter, value: 1);

  /// 从这一刻的样子出发。
  late List<List<double?>> _from = [for (final s in widget.series) s.values];
  late List<double> _fromMarks = [for (final m in widget.marks) m.y];

  /// 换了一张：图的 key 跟着换。
  int _sheet = 0;

  @override
  void didUpdateWidget(_ChartBody old) {
    super.didUpdateWidget(old);
    if (!_alike(old)) {
      _sheet++;
      _land();
      return;
    }
    if (_same(old)) return;
    if (Motion.reduced(context)) return _land();
    final t = Motion.enterCurve.transform(_controller.value);
    _from = [for (final (i, s) in old.series.indexed) _mix(_from[i], s.values, t)];
    _fromMarks = [for (final (i, m) in old.marks.indexed) _fromMarks[i] + (m.y - _fromMarks[i]) * t];
    _controller.forward(from: 0);
  }

  void _land() {
    _from = [for (final s in widget.series) s.values];
    _fromMarks = [for (final m in widget.marks) m.y];
    _controller.value = 1;
  }

  /// 结构一样，只是数不同：哪里缺数也得一样，线才能一段对一段。
  bool _alike(_ChartBody old) {
    final a = old.series, b = widget.series;
    if (old.line != widget.line || a.length != b.length || old.marks.length != widget.marks.length) return false;
    if (!listEquals(old.labels, widget.labels)) return false;
    for (var i = 0; i < a.length; i++) {
      for (var k = 0; k < widget.labels.length; k++) {
        if ((a[i].values[k] == null) != (b[i].values[k] == null)) return false;
      }
    }
    return true;
  }

  bool _same(_ChartBody old) {
    for (final (i, s) in widget.series.indexed) {
      if (!listEquals(old.series[i].values, s.values)) return false;
    }
    for (final (i, m) in widget.marks.indexed) {
      if (old.marks[i].y != m.y) return false;
    }
    return true;
  }

  static List<double?> _mix(List<double?> a, List<double?> b, double t) => [
        for (var i = 0; i < b.length; i++)
          if ((a[i], b[i]) case (final x?, final y?)) x + (y - x) * t else null,
      ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RucSwitcher(
        glass: true,
        child: CustomPaint(
          key: ValueKey(_sheet),
          painter: _ChartPainter(
            turn: _controller,
            from: _from,
            fromMarks: _fromMarks,
            labels: widget.labels,
            to: widget.series,
            toMarks: widget.marks,
            line: widget.line,
            muted: widget.muted,
            label: widget.label,
          ),
        ),
      );
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.turn,
    required this.from,
    required this.fromMarks,
    required this.labels,
    required this.to,
    required this.toMarks,
    required this.line,
    required this.muted,
    required this.label,
  }) : super(repaint: turn);

  /// 从 [from] 变到 [to]，走到哪了。
  final Animation<double> turn;
  final List<List<double?>> from;
  final List<double> fromMarks;

  final List<String> labels;
  final List<_Series> to;
  final List<_Mark> toMarks;
  final bool line;
  final Color muted;
  final TextStyle label;

  /// 横轴的字动的时候不变，排一次就够。
  late final _labels = [
    for (final l in labels)
      TextPainter(text: TextSpan(text: l, style: label), textDirection: TextDirection.ltr, maxLines: 1)..layout(),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (labels.isEmpty) return;
    final t = Motion.enterCurve.transform(turn.value);
    final series = t >= 1
        ? to
        : [
            for (final (i, s) in to.indexed)
              (name: s.name, color: s.color, values: _ChartBodyState._mix(from[i], s.values, t)),
          ];
    final marks = t >= 1
        ? toMarks
        : [
            for (final (i, m) in toMarks.indexed)
              (y: fromMarks[i] + (m.y - fromMarks[i]) * t, label: m.label, color: m.color),
          ];
    const labelHeight = 20.0;
    final h = size.height - labelHeight;
    final all = [
      for (final s in series) ...s.values.nonNulls,
      for (final m in marks) m.y,
    ];
    if (all.isEmpty) return;
    final top = all.reduce(math.max);
    // 柱子从 0 起；折线看的是走势，按最低到最高铺满。
    final bottom = line ? all.reduce(math.min) : math.min(0.0, all.reduce(math.min));
    final span = top - bottom <= 0 ? (top == 0 ? 1.0 : top.abs()) : top - bottom;
    double yOf(double v) => line ? 8 + (1 - (v - bottom) / span) * (h - 16) : h - (v - bottom) / span * (h - 4);
    final slot = size.width / labels.length;

    // 横轴的字只占一行：放不下时隔几个写一个，从最后一个往前数（最近的那个总在）。
    final painters = _labels;
    final widest = painters.map((p) => p.width).reduce(math.max) + 6;
    final step = math.max(1, (widest / slot).ceil());
    for (var i = 0; i < labels.length; i++) {
      if ((labels.length - 1 - i) % step != 0) continue;
      final x = slot * i + slot / 2;
      final tp = painters[i];
      final left = (x - tp.width / 2).clamp(0.0, math.max(0.0, size.width - tp.width)).toDouble();
      tp.paint(canvas, Offset(left, h + 4));
    }

    if (line) {
      canvas.drawLine(Offset(0, h), Offset(size.width, h), Paint()..color = muted);
      for (final s in series) {
        final path = Path();
        Offset? last;
        var pen = false;
        for (var i = 0; i < labels.length; i++) {
          final v = s.values[i];
          if (v == null) {
            pen = false;
            continue;
          }
          final p = Offset(slot * i + slot / 2, yOf(v));
          pen ? path.lineTo(p.dx, p.dy) : path.moveTo(p.dx, p.dy);
          pen = true;
          last = p;
        }
        canvas.drawPath(
            path,
            Paint()
              ..color = s.color
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..strokeJoin = StrokeJoin.round);
        if (last != null) canvas.drawCircle(last, 3.5, Paint()..color = s.color);
      }
    } else {
      // 几组并排：一个标签的位置分给各组。
      final group = math.min(slot * .64, 28.0 * series.length);
      final w = group / series.length;
      for (final (k, s) in series.indexed) {
        for (var i = 0; i < labels.length; i++) {
          final v = s.values[i];
          if (v == null) continue;
          final left = slot * i + slot / 2 - group / 2 + w * k;
          final inset = series.length > 1 ? 1.0 : 0.0;
          canvas.drawRRect(
            RRect.fromRectAndCorners(Rect.fromLTRB(left + inset, yOf(v), left + w - inset, yOf(math.max(bottom, 0))),
                topLeft: const Radius.circular(Radii.mark), topRight: const Radius.circular(Radii.mark)),
            Paint()..color = s.color,
          );
        }
      }
    }

    // 参考线：虚线横穿，说明写在右端线上方。
    for (final m in marks) {
      final y = yOf(m.y);
      final paint = Paint()
        ..color = m.color
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 8) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + 4, size.width), y), paint);
      }
      if (m.label case final text? when text.isNotEmpty) {
        final tp = TextPainter(text: TextSpan(text: text, style: label.copyWith(color: m.color)), textDirection: TextDirection.ltr)
          ..layout(maxWidth: size.width / 2);
        tp.paint(canvas, Offset(size.width - tp.width, math.max(0, y - tp.height - 2)));
      }
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.line != line ||
      old.label != label ||
      old.muted != muted ||
      !listEquals(old.labels, labels) ||
      old.to.length != to.length ||
      [for (var i = 0; i < to.length; i++) old.to[i].color != to[i].color || !listEquals(old.to[i].values, to[i].values)]
          .any((x) => x) ||
      !listEquals(old.toMarks, toMarks);
}

class _Badge extends StatelessWidget {
  const _Badge(this.n);

  final MiniNode n;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tone = n.str('tone');
    // 课程、考试那样有底色的块里，橙绿红的字看不清，用那一块的字色。
    final ink = switch (MiniInk.of(context)?.ink) { final i? when i != c.textPrimary => i, _ => null };
    final fg = switch (tone) {
      _ when ink != null => ink,
      'warning' => c.warning,
      'positive' => c.positive,
      'neutral' => c.textSecondary,
      _ => c.brandOnMuted,
    };
    final bg = switch (tone) {
      _ when ink != null => ink.withValues(alpha: .12),
      'warning' || 'positive' => fg.withValues(alpha: .12),
      'neutral' => c.surfaceMuted,
      _ => c.brandMuted,
    };
    return Align(
      alignment: AlignmentDirectional.centerStart,
      // 放在一条里面（标题后面、说明下面）时只占自己的大小。
      widthFactor: _At.of(context) == _Place.inline ? 1 : null,
      heightFactor: _At.of(context) == _Place.inline ? 1 : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: ShapeDecoration(color: bg, shape: rucShape(Radii.mark)),
        child: Text(miniText(n), style: context.type.badge.copyWith(color: fg)),
      ),
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    return RucMenu(
      groups: _menuItems(n.props['items'], r),
      semanticLabel: n.str('label') ?? '更多',
      triggerBuilder: (context, toggle) => IconButton(
        icon: Icon(miniIcon(n.str('icon')) ?? Icons.more_horiz, color: context.colors.textSecondary),
        onPressed: toggle,
      ),
    );
  }
}

/// 菜单的几项（Menu 的 items、Row 的 menu）：删除这类单独成最后一组。
List<List<RucMenuItem>> _menuItems(Object? list, MiniRenderer r) {
  final items = ((list as List<Object?>?) ?? const []).whereType<Map<Object?, Object?>>().toList();
  RucMenuItem item(Map<Object?, Object?> m) => RucMenuItem(
    icon: miniIcon(m['icon'] as String?),
    label: m['label'] as String? ?? '',
    destructive: m['destructive'] == true,
    onTap: switch (m['onPress']) {
      {r'$h': final int id} => () => r.send(id),
      _ => null,
    },
  );
  final normal = [
    for (final m in items)
      if (m['destructive'] != true) item(m),
  ];
  final destructive = [
    for (final m in items)
      if (m['destructive'] == true) item(m),
  ];
  return [if (normal.isNotEmpty) normal, if (destructive.isNotEmpty) destructive];
}

/// 输入框里的字与应用交回的值对齐：用户正在输入时不拿应用的值盖掉（光标会跳），失去焦点
/// 或应用改成别的值（清空、填建议）时跟上。
mixin _SyncedText<T extends StatefulWidget> on State<T> {
  late final controller = TextEditingController(text: shownValue);
  late final focus = FocusNode();

  /// 应用此刻的值，写成输入框里的字。
  String get shownValue;

  /// 最近一次交给应用的字。
  String? _sent;

  void sent(String text) => _sent = text;

  @override
  void didUpdateWidget(covariant T old) {
    super.didUpdateWidget(old);
    final v = shownValue;
    if (v == controller.text) return;
    // 应用交回的正是用户刚输的：不动。用户在输入、应用只是还没跟上：也不动。
    if (focus.hasFocus && (_sent == null || v == _sent)) return;
    controller.value = TextEditingValue(
      text: v,
      selection: TextSelection.collapsed(offset: v.length),
    );
  }

  @override
  void dispose() {
    controller.dispose();
    focus.dispose();
    super.dispose();
  }
}

/// 表单里文字、数字那一项：名字在左、就在行里输入；多行的名字在上、输入框在下。每改一个字
/// 交一次 onChange；数字交数，空着交 null。
class _InputField extends StatefulWidget {
  const _InputField(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  State<_InputField> createState() => _InputFieldState();
}

class _InputFieldState extends State<_InputField> with _SyncedText<_InputField> {
  MiniNode get n => widget.n;
  bool get _number => n.str('type') == 'number';

  /// 口令现在看得见。
  var _revealed = false;

  @override
  String get shownValue => switch (n.props['value']) {
    null => '',
    final num v when v == v.roundToDouble() && v.abs() < 1e15 => '${v.toInt()}',
    final Object v => '$v',
  };

  void _changed(String text) {
    sent(text);
    final onChange = widget.r.change<Object?>(n);
    if (onChange == null) return;
    onChange(_number ? num.tryParse(text.trim()) : text);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final secret = n.str('type') == 'password';
    final lines = secret ? 1 : (n.number('lines') ?? 1).toInt().clamp(1, 12);
    final unit = n.str('unit');
    final error = n.str('error');
    final onSubmit = widget.r.change<Object?>(n, 'onSubmit');
    final input = RucTextField.inline(
      controller: controller,
      focusNode: focus,
      hint: n.str('placeholder'),
      enabled: n.handler('onChange') != null || onSubmit != null,
      obscureText: secret && !_revealed,
      minLines: lines,
      maxLines: lines > 1 ? lines * 2 : 1,
      keyboardType: _number
          ? const TextInputType.numberWithOptions(decimal: true, signed: true)
          : lines > 1
          ? TextInputType.multiline
          : null,
      textInputAction: lines > 1 ? TextInputAction.newline : TextInputAction.done,
      padding: const EdgeInsets.symmetric(vertical: Gap.m),
      onChanged: _changed,
      onSubmitted: onSubmit == null
          ? null
          : (text) {
              onSubmit(text);
              // 应用不管这一项的值（只收提交）：交出去就清空，好填下一条。
              if (!n.props.containsKey('value')) controller.clear();
            },
    );
    final label = Text(n.str('label') ?? '', style: t.rowTitle);
    final body = lines > 1
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: Gap.m),
                child: label,
              ),
              input,
            ],
          )
        : ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Row(
              children: [
                ConstrainedBox(constraints: const BoxConstraints(minWidth: 84, maxWidth: 140), child: label),
                const SizedBox(width: Gap.m),
                Expanded(child: input),
                if (secret)
                  IconButton(
                    icon: _swapIcon(
                      Icon(
                        _revealed ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                        key: ValueKey(_revealed),
                        size: 20,
                        color: c.textSecondary,
                      ),
                    ),
                    tooltip: _revealed ? '隐藏' : '显示',
                    onPressed: () => setState(() => _revealed = !_revealed),
                  ),
                if (unit != null) ...[
                  const SizedBox(width: Gap.s),
                  Text(unit, style: t.body.copyWith(color: c.textSecondary)),
                ],
              ],
            ),
          );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _side(context) == 0 ? 0 : Gap.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          body,
          RucMaybe(
            child: error == null
                ? null
                : Container(
                    width: double.infinity,
                    padding: const EdgeInsets.only(bottom: Gap.m),
                    child: Text(error, style: t.rowMeta.copyWith(color: c.warning)),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 搜索框（RucSearchField）。按「搜索」交 onSubmit，清除键交 onSubmit('')；onChange 每个字都交。
class _Search extends StatefulWidget {
  const _Search(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> with _SyncedText<_Search> {
  @override
  String get shownValue => widget.n.str('value') ?? '';

  @override
  Widget build(BuildContext context) {
    final n = widget.n;
    final onSubmit = widget.r.change<Object?>(n, 'onSubmit');
    final onChange = widget.r.change<Object?>(n);
    final place = _At.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _side(context),
        place == _Place.page ? Gap.s : Gap.xs,
        _side(context),
        place == _Place.page ? Gap.s : Gap.xs,
      ),
      child: Focus(
        focusNode: focus,
        child: RucSearchField(
          controller: controller,
          hint: n.str('placeholder') ?? '搜索',
          busy: n.flag('busy'),
          onPage: place == _Place.page,
          onChanged: (text) {
            sent(text);
            onChange?.call(text);
          },
          onSubmitted: (text) {
            sent(text);
            onSubmit?.call(text);
          },
        ),
      ),
    );
  }
}

/// 从几项里选一项或几项（SettingsChoiceTile）：选中的右边打勾。
class _Choice extends StatelessWidget {
  const _Choice(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final onChange = r.change<Object?>(n);
    final list = ((n.props['options'] as List<Object?>?) ?? const []).whereType<Map<Object?, Object?>>();
    final multiple = n.flag('multiple');
    final chosen = switch (n.props['value']) {
      final List<Object?> several when multiple => several.toSet(),
      final one => {one},
    };
    // 交回去的几项照选项的先后排。
    List<Object?> toggled(Object? v) => [
      for (final o in list)
        if (o['value'] == v ? !chosen.contains(v) : chosen.contains(o['value'])) o['value'],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final o in list)
          SettingsChoiceTile(
            title: o['label'] as String? ?? '${o['value']}',
            subtitle: o['detail'] as String?,
            selected: chosen.contains(o['value']),
            onTap: onChange == null ? null : () => onChange(multiple ? toggled(o['value']) : o['value']),
          ),
      ],
    );
  }
}

/// 放在行里、卡片里的小圆钮。
class _IconButton extends StatelessWidget {
  const _IconButton(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final onTap = r.tap(n);
    return Tooltip(
      message: n.str('label') ?? '',
      child: RucPressScale(
        scale: 0.92,
        child: Material(
          color: _At.of(context) == _Place.page ? c.surface : c.surfaceMuted,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox.square(
              dimension: 40,
              child: _swapIcon(
                Icon(
                  miniIcon(n.str('icon')) ?? Icons.circle_outlined,
                  key: ValueKey(n.str('icon')),
                  size: 20,
                  color: c.textPrimary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 应用最外层的标签栏（Tabs）：上面是当前那一格的页，底部浮着和 App 底栏同一种玻璃的标签栏。
class _MiniTabs extends StatelessWidget {
  const _MiniTabs({required this.n, required this.r, required this.extra, this.banner});

  final MiniNode n;
  final MiniRenderer r;
  final List<Widget> extra;
  final Widget? banner;

  static const barHeight = 62.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final media = MediaQuery.of(context);
    final items = ((n.props['items'] as List<Object?>?) ?? const []).whereType<Map<Object?, Object?>>().toList();
    final value = n.props['value'];
    final onChange = r.change<Object?>(n);
    final current = n.children.where((k) => k.type == 'Page').firstOrNull;
    final bottom = media.padding.bottom + floatGap;
    return Stack(
      children: [
        Positioned.fill(
          child: current == null
              ? const SizedBox.shrink()
              : r.page(current, extra: extra, banner: banner, bottom: barHeight + floatGap),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: bottom + barHeight + Gap.xxl,
          child: const IgnorePointer(child: RucBottomFade()),
        ),
        Positioned(
          left: floatInset,
          right: floatInset,
          bottom: bottom,
          height: barHeight,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: maxSheetWidth),
              child: GlassTabBar.bottom(
                quality: floatingGlassQuality,
                settings: floatingGlassSettings(context),
                selectedIndex: math.max(0, items.indexWhere((i) => i['value'] == value)),
                onTabSelected: (i) => onChange?.call(items[i]['value']),
                horizontalPadding: 0,
                verticalPadding: 0,
                barHeight: barHeight,
                iconSize: 23,
                labelFontSize: 11.5,
                selectedIconColor: c.textPrimary,
                unselectedIconColor: c.textSecondary,
                selectedLabelColor: c.textPrimary,
                unselectedLabelColor: c.textSecondary,
                tabs: [
                  for (final i in items)
                    GlassTab(
                      icon: Icon(miniIcon(i['icon'] as String?) ?? Icons.circle_outlined),
                      label: i['label'] as String? ?? '',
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

class _Field extends StatelessWidget {
  const _Field(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final type = n.str('type') ?? 'text';
    final value = n.props['value'];
    final options = _options(n.props['options']);
    final shown = switch (type) {
      'select' => options.where((o) => o.$1 == value).map((o) => o.$2).firstOrNull ?? '',
      _ => value == null ? '' : '$value',
    };
    final unit = n.str('unit');
    final onChange = r.change<Object?>(n);
    return RucFieldRow(
      label: n.str('label') ?? '',
      value: unit == null || shown.isEmpty ? shown : '$shown $unit',
      placeholder: n.str('placeholder'),
      onTap: onChange == null ? null : () => _edit(context, type, value, options, onChange),
    );
  }

  Future<void> _edit(BuildContext context, String type, Object? value, List<(Object?, String)> options,
      ValueChanged<Object?> onChange) async {
    switch (type) {
      case 'time':
        final parts = '${value ?? ''}'.split(':');
        final picked = await showRucTimePicker(
          context,
          initialTime: TimeOfDay(
              hour: int.tryParse(parts.first) ?? 9, minute: int.tryParse(parts.length > 1 ? parts[1] : '') ?? 0),
          confirm: '确定',
          dismiss: '取消',
        );
        if (picked != null) {
          onChange('${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}');
        }
      case 'date':
        final now = DateTime.now();
        final picked = await showRucDatePicker(
          context,
          initialDate: DateTime.tryParse('${value ?? ''}') ?? now,
          firstDate: DateTime(now.year - 5),
          lastDate: DateTime(now.year + 5),
          confirm: '确定',
          dismiss: '取消',
        );
        if (picked != null) onChange(picked.toIso8601String().substring(0, 10));
      case 'select':
        final picked = await showRucSheet<(Object?, String)>(
          context: context,
          builder: (sheet) => RucSheetFrame(
            title: n.str('label'),
            children: [
              for (final o in options)
                RucSheetOption(
                  label: o.$2,
                  selected: o.$1 == value,
                  onTap: () => Navigator.of(sheet).pop(o),
                ),
            ],
          ),
        );
        if (picked != null) onChange(picked.$1);
      default:
        final text = await showRucSheet<String>(
          context: context,
          builder: (sheet) => _TextEditor(
            label: n.str('label') ?? '',
            initial: value == null ? '' : '$value',
            number: type == 'number',
          ),
        );
        if (text != null) onChange(type == 'number' ? num.tryParse(text) : text);
    }
  }
}

class _TextEditor extends StatefulWidget {
  const _TextEditor({required this.label, required this.initial, required this.number});

  final String label;
  final String initial;
  final bool number;

  @override
  State<_TextEditor> createState() => _TextEditorState();
}

class _TextEditorState extends State<_TextEditor> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    void done() => Navigator.of(context).pop(_controller.text);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: RucSheetFrame(
        title: widget.label,
        action: RucButton(label: '完成', primary: true, onPressed: done),
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l),
          child: TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: widget.number ? const TextInputType.numberWithOptions(decimal: true) : null,
            onSubmitted: (_) => done(),
          ),
        ),
      ),
    );
  }
}

class _Stack extends StatelessWidget {
  const _Stack(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    // 包着 App 里高度固定的一块：原来的样子会占满整块，加在它下面的就被挤出去看不见。
    // 没写 flex 的让它只占剩下的。
    if (n.children.any((k) => k.type == 'Original' && k.number('flex') == null)) {
      return LayoutBuilder(builder: (context, box) => _build(context, fixed: box.hasTightHeight));
    }
    return _build(context);
  }

  Widget _build(BuildContext context, {bool fixed = false}) {
    final row = switch (n.str('dir')) {
      'row' || 'h' => true,
      _ => false,
    };
    final gap = miniGap(n.str('gap'));
    final inset = !row && n.children.any((k) => k.type == 'Original') ? r.rowInset : null;
    final kids = [
      for (final k in n.children)
        if (k.type == 'Spacer' && k.str('size') == null)
          const Spacer()
        else if (k.number('flex') case final num f)
          Expanded(flex: f.toInt(), child: r.build(k))
        else if (k.type == 'Original' && (row || fixed))
          Expanded(child: r.build(k))
        // 横排里要占满宽度的（竖排的 Stack、图表、进度条等）分剩下的宽度，不然没有宽度上限会撑爆；
        // 字放得下就按自己的宽，放不下折行。
        else if (row && _fills(k))
          Expanded(child: r.build(k))
        else if (row && k.type == 'Text')
          Flexible(child: r.build(k))
        // 不撑满宽度的按钮按字的宽，自己带左右留白。
        else if (k.type == 'Button' && (row || const {'start', 'center', 'end'}.contains(n.str('align'))))
          _At(place: _Place.inline, child: r.build(k))
        else if (inset != null && k.type != 'Original' && k.type != 'Row')
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 0, Gap.l, identical(k, n.children.last) ? Gap.m : 0),
            child: r.build(k),
          )
        else
          r.build(k),
    ];
    final align = n.str('align');
    final justify = switch (n.str('justify')) {
      'center' => MainAxisAlignment.center,
      'end' => MainAxisAlignment.end,
      'between' => MainAxisAlignment.spaceBetween,
      _ => MainAxisAlignment.start,
    };
    final Widget flex = row
        ? Row(
            spacing: gap,
            mainAxisAlignment: justify,
            crossAxisAlignment: switch (align) {
              'start' => CrossAxisAlignment.start,
              'end' => CrossAxisAlignment.end,
              'baseline' => CrossAxisAlignment.baseline,
              _ => CrossAxisAlignment.center,
            },
            textBaseline: align == 'baseline' ? TextBaseline.alphabetic : null,
            children: kids,
          )
        : Column(
            spacing: gap,
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: justify,
            crossAxisAlignment: switch (align) {
              'center' => CrossAxisAlignment.center,
              'end' => CrossAxisAlignment.end,
              'start' => CrossAxisAlignment.start,
              _ => CrossAxisAlignment.stretch,
            },
            children: kids,
          );
    final pad = miniGap(n.str('pad'));
    final placed = _At(place: _Place.nested, child: flex);
    return pad == 0 ? placed : Padding(padding: EdgeInsets.all(pad), child: placed);
  }

  static bool _fills(MiniNode k) => switch (k.type) {
        'Stack' => k.str('dir') != 'row' && k.str('dir') != 'h',
        'Grid' || 'Chart' || 'Progress' || 'Chips' || 'Field' || 'Message' || 'Section' || 'Row' => true,
        _ => false,
      };
}

class _Grid extends StatelessWidget {
  const _Grid(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final columns = math.max(1, n.number('columns')?.toInt() ?? 2);
    final gap = miniGap(n.str('gap') ?? 's');
    final kids = r.children(n);
    final rows = <Widget>[];
    for (var i = 0; i < kids.length; i += columns) {
      rows.add(IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap,
          children: [
            for (var j = i; j < i + columns; j++) Expanded(child: j < kids.length ? kids[j] : const SizedBox()),
          ],
        ),
      ));
    }
    final pad = miniGap(n.str('pad'));
    return Padding(
      padding: EdgeInsets.all(pad),
      child: _At(
        place: _Place.nested,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: gap, children: rows),
      ),
    );
  }
}

class _Box extends StatelessWidget {
  const _Box(this.n, this.r);

  final MiniNode n;
  final MiniRenderer r;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bg = miniColor(c, n.str('bg'));
    final radius = miniRadius(n.str('radius'));
    final onPress = r.tap(n);
    final kids = r.children(n);
    final child = Padding(
      padding: EdgeInsets.all(miniGap(n.str('pad'))),
      child: _At(place: _Place.nested, child: kids.length == 1
          ? kids.single
          : Column(
              spacing: miniGap(n.str('gap') ?? 'xs'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: kids,
            )),
    );
    // 放在强调色上的字默认用反色。
    final onAccent = n.str('bg') == 'accent';
    final course = courseTone(n.str('bg'));
    Widget box = Material(
      color: bg ?? Colors.transparent,
      shape: rucShape(radius),
      clipBehavior: radius > 0 ? Clip.antiAlias : Clip.none,
      child: onPress == null ? child : InkWell(onTap: onPress, child: child),
    );
    // 自己有底色的里面不再照外面那一块的字色；课程的颜色带着它那一套字色。
    if (course != null) {
      box = MiniInk(ink: c.courses[course % c.courses.length].text, child: box);
    } else if (bg != null && MiniInk.of(context)?.ink != null) {
      box = MiniInk(role: MiniInk.of(context)!.role, child: box);
    }
    return _OnAccent(on: onAccent, child: box);
  }
}

/// 强调色底上：里面没写 tone 的字用反色。
class _OnAccent extends InheritedWidget {
  const _OnAccent({required this.on, required super.child});

  final bool on;

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_OnAccent>()?.on ?? false;

  @override
  bool updateShouldNotify(_OnAccent old) => on != old.on;
}

/// 找应用选过的图：先试不用等的，再等。
typedef MediaFiles = ({File? Function(String id) now, Future<File?> Function(String id) find});

class _MediaImage extends StatefulWidget {
  const _MediaImage(this.media, this.id, {required this.height});

  final MediaFiles media;
  final String id;
  final double height;

  @override
  State<_MediaImage> createState() => _MediaImageState();
}

class _MediaImageState extends State<_MediaImage> {
  File? _file;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(_MediaImage old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) _resolve();
  }

  void _resolve() {
    _file = widget.media.now(widget.id);
    if (_file != null) return;
    final id = widget.id;
    widget.media.find(id).then((f) {
      if (mounted && widget.id == id) setState(() => _file = f);
    });
  }

  @override
  Widget build(BuildContext context) => switch (_file) {
        final f? => Image.file(
            f,
            height: widget.height,
            width: double.infinity,
            fit: BoxFit.cover,
            // 要等的才淡入，内存里现成的直接画。
            frameBuilder: (context, child, frame, synchronous) => synchronous
                ? child
                : AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: Motion.enter,
                    curve: Motion.enterCurve,
                    child: child,
                  ),
          ),
        null => SizedBox(height: widget.height),
      };
}

/// 一个组件放在哪：页面上、分组卡片里，还是别的积木（Stack、Grid、Box、Ring）里。
/// 自己带左右留白的组件（Stat、Chart、Progress、Chips）按这个定留多少，作者不用管页边距。
/// inline 是积木里按自己的宽放的按钮。
enum _Place { page, card, nested, inline }

class _At extends InheritedWidget {
  const _At({required this.place, required super.child});

  final _Place place;

  static _Place of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_At>()?.place ?? _Place.page;

  @override
  bool updateShouldNotify(_At old) => old.place != place;
}

/// 左右留白：页面上与分组卡片对齐，卡片里与行的文字对齐，积木里由积木自己管。
double _side(BuildContext context) => switch (_At.of(context)) {
      _Place.page => pageInset,
      _Place.card => Gap.l,
      _Place.nested || _Place.inline => 0,
    };
