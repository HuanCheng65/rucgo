/// 写应用的模型看应用在 App 页面上改成了什么样：在后台画出真的那一页，数据是用户的，只装着正在制作的
/// 这个应用（rucgo page，见 devtool.dart）。
///
/// 页面用的状态另起一份（state/page_trial.dart），应用存的数据是预览里那份，正在用的 App 不受影响。
/// 每次现画，画完就撤。
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../capabilities/general/store.dart' show CallerStores;
import '../../courses/my_course.dart';
import '../../plugins/action_services.dart';
import '../../plugins/agenda_services.dart';
import '../../plugins/data_services.dart';
import '../../plugins/js_plugin.dart';
import '../../plugins/kernel.dart';
import '../../plugins/miniapp_plugin.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../../state/campus_actions.dart' show rootNavigatorProvider;
import '../../state/obe.dart' show obeMatchedProvider;
import '../../state/plugins.dart' show miniAppHookCodecs;
import '../../ui/courses/course_page.dart';
import '../../ui/entries.dart';
import '../../ui/services/features.dart';
import '../apps.dart';
import '../render.dart' show MiniEventSink;
import '../tree.dart';
import 'outline.dart';
import 'snapshot.dart';

/// 每个包装点在哪一页看：服务页的功能编号；详情另外写着先点开哪一种（[_items]）。
const _pageOf = <String, String>{
  'agenda.lesson@1': 'timetable',
  'agenda.event@1': 'timetable',
  'agenda.todo@1': 'todos',
  'card.balance@1': 'card',
  'card.power@1': 'card',
  'card.trade@1': 'card',
  'grades.course@1': 'grades',
  'exams.exam@1': 'exams',
  'notices.item@1': 'notices',
  'activities.item@1': 'activities',
  'bookings.item@1': 'reservations',
  'spaces.item@1': 'reservations',
  'hall.application@1': 'applications',
  'repair.ticket@1': 'repair',
  'visitor.booking@1': 'visitor',
  'courses.homework@1': 'myCourses',
  _courseware: 'myCourses',
  'news.item@1': 'news',
  'rooms.building@1': 'freeRooms',
  'canteen.place@1': 'canteen',
  'sports.venue@1': 'sports',
};

/// 课件在一门课的页面里，要从「我的课程」再点开一门有课件的课。
const _courseware = 'courses.file@1';

/// 详情 → 列表里点开它的那一种。
const _items = <String, String>{
  'agenda.lesson.detail@1': 'agenda.lesson@1',
  'agenda.event.detail@1': 'agenda.event@1',
  'agenda.todo.detail@1': 'agenda.todo@1',
  'grades.course.detail@1': 'grades.course@1',
  'notices.detail@1': 'notices.item@1',
  'activities.detail@1': 'activities.item@1',
  'hall.application.detail@1': 'hall.application@1',
  'repair.ticket.detail@1': 'repair.ticket@1',
  'visitor.booking.detail@1': 'visitor.booking@1',
  'courses.homework.detail@1': 'courses.homework@1',
  // 展开一栋楼才有。
  'rooms.free@1': 'rooms.building@1',
};

/// 应用在页面上的一处。
typedef PageSpot = ({PluginMark mark, Object? props});

/// 应用自己加的、能点的一个：[label] 是给模型看的说法。
typedef PageButton = ({PluginMark mark, MiniNode node, MiniEventSink send, int handler, String label});

/// 后台画着的一页。
class PageTrial {
  PageTrial._(this.app, this._kernel, this._container, this._tree, this._navigator, this.failures);

  /// 要试的应用，编号只在这里用。
  final MiniAppManifest app;
  final Kernel _kernel;
  final ProviderContainer _container;
  final OffscreenTree _tree;
  final GlobalKey<NavigatorState> _navigator;

  /// 应用画的时候出的错。
  final List<String> failures;

  /// [point] 能不能这样看。整页的由 rucgo check 画；圆钮、底栏上方、Remi 设置不在页面里；
  /// 邮件的两处不画，用户的邮件不交给制作的模型。
  static bool supports(String point) => _pageOf.containsKey(point) || _items.containsKey(point);

  /// 会打开哪些页面、点开哪些列表里的。
  @visibleForTesting
  static Set<String> get pages => {..._pageOf.values};
  @visibleForTesting
  static Set<String> get items => {..._items.values, ..._items.keys};

  /// 现在画得了：App 在后台时没有帧，动画走不完，列表也出不来。
  static bool get ready => SchedulerBinding.instance.framesEnabled;

  /// 打开 [point] 所在的那一页。[declared] 是应用声明的 wraps 与 hooks，[stored] 是它存着的数据，[send] 收
  /// 按钮（`wrap:…`）与 after / before / provide（`hook:…`）。
  static Future<PageTrial> open(
    String point, {
    required ProviderContainer Function(Kernel kernel) container,
    required String appId,
    required Map<String, Object?> declared,
    required (String runtime, String bundle) code,
    required Map<String, Object?> stored,
    required Future<void> Function(MiniAppManifest app, String action) send,
  }) async {
    final app = MiniAppManifest(id: 'trial-$appId', name: appId, icon: Icons.apps, scopes: const {});
    final kernel = Kernel();
    final failures = <String>[];
    kernel.onFailure = (id, e) => failures.add('$e');
    for (final p in [...entryPlugins(), SchoolDataPlugin(), SchoolActionsPlugin(), BuiltinAgendaPlugin()]) {
      await kernel.install(p);
    }
    final host = JsHost();
    // 整页由 rucgo check 画，这里只要页面里的。
    final wraps = [...?(declared['wraps'] as List<Object?>?)?.whereType<String>().where((w) => !isPagePoint(w))];
    await kernel.install(
      MiniAppPlugin(
        app: app,
        manifest: {...declared, 'wraps': wraps},
        code: () async => code,
        snapshot: () async => stored,
        host: host,
        points: miniAppWrapPoints,
        codecs: miniAppHookCodecs,
        send: (action) => send(app, action),
      ),
    );
    final state = container(kernel);
    final navigator = state.read(rootNavigatorProvider);
    final tree = OffscreenTree(
      UncontrolledProviderScope(
        container: state,
        child: PluginHost(
          kernel: kernel,
          child: ScaffoldMessenger(
            child: HeroControllerScope.none(
              child: Navigator(
                key: navigator,
                onGenerateInitialRoutes: (_, _) => [
                  PageRouteBuilder<void>(pageBuilder: (_, _, _) => const Scaffold(), transitionDuration: Duration.zero),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final trial = PageTrial._(app, kernel, state, tree, navigator, failures).._host = host;
    try {
      // 本地化读好以后导航才在。
      await trial._until(() => navigator.currentState != null, const Duration(seconds: 2));
      final feature = builtinFeatures.firstWhere((f) => f.id == (_pageOf[point] ?? _pageOf[_items[point]]));
      unawaited(feature.open(navigator.currentContext!));
      if (point == _courseware) {
        MyCourse? course() => state
            .read(obeMatchedProvider)
            .value
            ?.where((m) => m.content.documents.isNotEmpty)
            .firstOrNull
            ?.course;
        await trial._until(() => course() != null, _load);
        if (course() case final course?) unawaited(CoursePage.open(navigator.currentContext!, course));
      }
      if (_items[point] case final item?) {
        await trial._until(() => trial._marks(item).isNotEmpty, _load);
        await trial._openDetail(point, item);
      } else {
        await trial._until(() => trial._marks(point).isNotEmpty, _load);
      }
      await trial.settle();
      return trial;
    } on Object {
      await trial.close();
      rethrow;
    }
  }

  late final JsHost _host;

  static const _load = Duration(seconds: 12);

  Iterable<PluginMark> _marks(String point) => pluginMarks(_tree.root).where((m) => m.point.name == point);

  Future<bool> _until(bool Function() done, Duration limit) async {
    final clock = Stopwatch()..start();
    while (!done()) {
      if (clock.elapsed > limit) return false;
      await _tree.next();
    }
    return true;
  }

  /// 动画走完、应用的 after 也算完，再看。
  Future<void> settle() async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(milliseconds: 800)) {
      await _tree.next();
    }
  }

  /// 逐个点开列表里的，直到打开的那一个有 [point]：有的点开是别的页面（如学校系统列的待办）。
  Future<void> _openDetail(String point, String item) async {
    final count = _marks(item).length;
    final page = switch (_marks(item).firstOrNull) {
      final mark? => ModalRoute.of(mark.element),
      null => null,
    };
    for (var i = 0; i < count && i < 5; i++) {
      final mark = _marks(item).elementAtOrNull(i);
      if (mark == null) return;
      if (mark.onOpen case final open?) {
        open();
      } else if (mark.element.renderObject case final RenderBox box when box.hasSize) {
        _tree.tap(box);
      }
      if (await _until(() => _marks(point).isNotEmpty, const Duration(seconds: 6))) return;
      _navigator.currentState!.popUntil((r) => r == page);
      await settle();
    }
  }

  /// 页面上现在有的 [point]。
  List<PageSpot> spots(String point) => [for (final m in _marks(point)) (mark: m, props: m.props)];

  /// 应用在 [point] 上加的、能点的，从上到下。
  List<PageButton> buttons(String point) => [
    for (final m in _marks(point))
      for (final l in m.layers) ..._pressable(m, l.tree, l.send),
  ];

  static Iterable<PageButton> _pressable(PluginMark mark, MiniNode n, MiniEventSink send) sync* {
    for (final key in n.props.keys) {
      final h = n.handler(key);
      // Original.open 是 App 自己的详情。
      if (h == null || h == originalOpen) continue;
      yield (mark: mark, node: n, send: send, handler: h, label: describeNode(n));
    }
    for (final c in n.children) {
      yield* _pressable(mark, c, send);
    }
  }

  /// 预览里存的数据变了：应用在页面上的部分跟着重画。
  Future<void> stored(Map<String, Object?> data) async {
    CallerStores.changes.add((app.caller, data));
    await settle();
  }

  Future<Uint8List> shoot() => _tree.jpeg();

  Future<void> close() async {
    await _tree.dispose();
    _container.dispose();
    await _kernel.uninstall(app.caller);
    _host.dispose();
  }
}
