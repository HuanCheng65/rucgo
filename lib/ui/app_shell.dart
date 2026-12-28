import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show HapticFeedback, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:home_widget/home_widget.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../plugins/open_routes.dart';
import 'entries.dart';
import '../miniapp/hosts.dart';
import '../miniapp/manage/app_page.dart';
import '../miniapp/manage/manage_parts.dart' show pushManage;
import '../state/campus_actions.dart' show rootNavigatorProvider;
import '../auth/topology.dart';
import '../background/refresh.dart';
import '../background/due_jobs.dart';
import '../background/foreground.dart';
import '../background/worker.dart';
import '../design/floating.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../design/motion.dart';
import '../l10n/l10n.dart';
import '../plugins/points.dart';
import '../plugins/ui.dart';
import '../mail/mail_client.dart' show MailSummary;
import '../mail/mail_tidy.dart' show MailTidyStore;
import '../miniapp/permissions.dart' show AppPermissions;
import '../miniapp/user_apps.dart' show UserApps;
import '../plugins/switches.dart' show PluginSwitches;
import '../reminders/reminder_plan.dart';
import 'assistant/usage_page.dart';
import '../state/handin.dart' show handinBookProvider;
import '../state/obe_book.dart' show obeBookProvider;
import 'courses/obe_pages.dart';
import '../state/agenda_book.dart';
import '../state/dependencies.dart';
import '../state/mail.dart' show mailAccountsProvider;
import '../state/mailbox.dart';
import '../state/mcp.dart';
import '../state/smartcard.dart';
import '../state/voice.dart';
import '../voice/voice_session.dart';
import '../state/sources.dart';
import '../update/update_provider.dart';
import '../update/update_state.dart';
import 'activities/activity_page.dart';
import 'assistant/assistant_page.dart';
import 'assistant/spawned_page.dart' show SpawnedPage;
import 'assistant/assistant_model_page.dart' show ModelSettingsPage;
import 'assistant/voice_dock.dart';
import 'assistant/voice_widgets.dart';
import 'browser/browser_pill.dart';
import 'async_view.dart';
import 'card/card_page.dart';
import 'card/pay_code_page.dart';
import 'card/scan_flow.dart';
import 'card/water_code_sheet.dart';
import 'card/electricity_page.dart';
import 'card/fee_sheets.dart';
import 'mail/mail_page.dart';
import 'reminder_prompt.dart';
import 'services/services_page.dart';
import 'settings/settings_page.dart';
import 'timetable/timetable_page.dart';
import 'today/tiles/tile_specs.dart';
import 'today/today_page.dart';
import 'update/update_sheet.dart';
import '../debug/frame_recorder.dart';
import '../debug/frame_bench.dart';
import '../agent/live_status.dart';
import '../miniapp/apps.dart';
import '../state/plugins.dart' show pluginKernelProvider, stopFailedApps;
import '../design/motion_kit.dart';
import '../miniapp/builder/build_screen.dart';
import 'live_updates.dart';
import '../miniapp/background.dart';
import '../miniapp/tiles.dart';
import '../state/assistant_prefill.dart';
import '../state/shared.dart';
import '../state/capabilities.dart';
import '../state/shell_tabs.dart';
import '../state/tasks.dart' show TaskChanges, taskChangesProvider, taskListProvider;
import '../state/plugged.dart';
import 'news/news_feed_page.dart';
import '../debug/render_switches.dart';
import '../widgets/widget_snapshot.dart';

/// 四个标签页：今天 / 课表 / 校园卡 / 服务。
///
/// 前三个各回答一个问题：今天要做什么、这学期每周什么样、我的卡和钱怎么样。服务是
/// 兜底，按惯例放最后。今天与服务的分界线是**有无时间属性**，不是部门归属：「我
/// 预约了明天 15:00 的研讨室」属于今天，「我要订研讨室」属于服务。
///
/// 校园卡单占一个标签，是因为它是一整块能原生做的内容（余额、流水、账单、用水、
/// 电费），而且用得最勤。付款码本身不是标签页，是从这里弹出、用完就关的一页。
///
/// 标签页只给本应用自己原生渲染的界面。预约、办事这类学校已经做过移动端适配的
/// 系统不单独占一个标签页——那等于给 WebView 套了个标签页的壳，正是原门户「快捷
/// 导航」的错误。
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

/// 启动 App 的那次小组件点击处理过了没有。整个进程只有一次启动。
bool _widgetLaunchTaken = false;

/// 悬浮底栏本身的高度。
const _barHeight = 62.0;

class _AppShellState extends ConsumerState<AppShell>
    with SingleTickerProviderStateMixin {
  /// 当前这一页：today、services、底栏中间放的（见 [shellTabsProvider]），或 remi。
  String _tab = 'today';

  /// Remi 是外壳的一页（底栏右边的圆钮），不占底栏的格子。
  static const _remi = 'remi';

  /// 最近一个底栏上的标签：在 Remi 页按返回回到它。
  String _lastTab = 'today';

  /// 底栏上的标签，从左到右。
  List<String> get _tabs => ['today', ...ref.read(shellTabsProvider), 'services'];

  /// 已经点进过的标签页。未访问的标签页不提前挂载，避免冷启动首帧同时拉取校园卡
  /// 流水、服务目录与整学期课表；点进去之后常驻 IndexedStack 保留滚动位置与数据。
  final _visited = <String>{'today'};

  /// 圆钮上的「语音提问」（读屏）：Remi 页收到就开始轻点录音。
  final _listenRequests = ValueNotifier<int>(0);

  bool get _onRemi => _tab == _remi;

  /// 每个标签页一个，由外壳持有：再点一次当前标签时用它滚回顶部。
  final _controllers = <String, TabScrollController>{};
  TabScrollController _controller(String tab) => _controllers[tab] ??= TabScrollController();

  /// 底栏此刻往下让开了多少。只由当前标签页的滚动决定，与顶栏同一种跟手方式。
  /// 让开的距离要连同手势条一起算，在 build 里按当时的边距定。
  late final _bar = ScrollFollower(vsync: this, extent: _barHeight);

  /// 点开提醒通知。
  late final StreamSubscription<ReminderTarget> _taps;

  /// 点开桌面小组件。
  late final StreamSubscription<Uri?> _widgetTaps;

  late final ValueNotifier<bool> _promptDue;

  /// 查到了没被「稍后」过的新版本，还没弹面板。
  bool _updateDue = false;

  /// 「今天」页正在排磁贴。
  bool _editingTiles = false;

  /// 后台到点时把那一次取数交到这里，见 [ForegroundJobs]。
  late final ForegroundJobs _foregroundJobs;
  late final TaskChanges _taskChanges;
  Timer? _rescheduling;

  /// 后台收到短信、点了迷你应用通知按钮时交到这里，见 [MiniAppForeground]。
  late final MiniAppForeground _miniApps;
  late final LiveUpdates _live;
  late final StreamSubscription<LiveTap> _liveTaps;

  /// 回到前台时，看得见的数据里过期的各补一次，见 [SourceLedger.revalidate]。
  late final AppLifecycleListener _lifecycle;

  /// 语音输入：底栏圆钮长按与助手页的输入条共用一个，见 [VoiceSession]。
  late final VoiceSession _voice = ref.read(voiceSessionProvider);

  /// 底栏长按录下的那一段已经交给助手页了几次：多了一次就从圆钮展开助手页。
  int _handoffs = 0;

  /// 底栏上的录音条在助手页展开、盖住它之前一直留着，展开完再收。
  final _pillHeld = ValueNotifier<bool>(false);

  /// 圆钮的位置：助手页从这里展开。量的是没跟手位移的那一层。
  final _buttonKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    DebugRender.premiumGlass.addListener(_onDebugRender);
    DebugRender.frostGhost.addListener(_onDebugRender);
    DebugRender.premiumLens.addListener(_onDebugRender);
    DebugRender.tabMasking.addListener(_onDebugRender);
    DebugRender.lensOptics.addListener(_onDebugRender);
    FrameBench.instance.driver = _benchDriver;
    // 自动测试用：带 --dart-define=AUTO_BENCH=true 打的包，开到外壳后自己跑一遍自动
    // 跑分，结果逐行写进日志（logcat 里以 BENCH| 开头）。
    if (const bool.fromEnvironment('AUTO_BENCH')) {
      Future<void>.delayed(const Duration(seconds: 8), () async {
        if (!mounted) return;
        debugPrint('BENCH| start');
        await FrameBench.instance.run();
        for (final line in (FrameBench.instance.result ?? '').split('\n')) {
          debugPrint('BENCH| $line');
        }
        debugPrint('BENCH| done');
      });
    }
    final taps = ref.read(reminderTapsProvider);
    _taps = taps.taps.listen(_openReminder);
    _widgetTaps = HomeWidget.widgetClicked.listen(_openWidget);
    _foregroundJobs =
        ForegroundJobs.start(() => ProviderScope.containerOf(context, listen: false), foregroundJobs);
    _miniApps = MiniAppForeground.start(() => ref.read(capabilityRegistryProvider));
    _live = LiveUpdates.start(ref);
    final liveChannel = ref.read(liveChannelProvider);
    _liveTaps = liveChannel.taps.listen((tap) => _openReminder(tap.target, action: tap.action));
    openTabbedMiniApp = _openTabbedApp;
    openRemiTab = _openAssistant;
    _lifecycle = AppLifecycleListener(
        onResume: () {
          _checkIdleSoon();
          ref.read(sourceLedgerProvider.notifier).revalidate();
          // App 没开着时后台跑过的迷你应用可能交了新磁贴。
          ref.invalidate(miniAppTileProvider);
          // 应用在后台整理过的邮件，管理页上要看得到。
          MailTidyStore.changes.value++;
          // 后台办过的任务，列表和件数要跟上。
          if (ref.read(taskListProvider.exists)) ref.invalidate(taskListProvider);
          // 任务也可能改了待办与日程。读不出时页面上自有说明。
          if (ref.read(agendaBookProvider.exists)) {
            ref.read(agendaBookProvider.notifier).reread().ignore();
          }
          if (ref.read(handinBookProvider.exists)) {
            ref.read(handinBookProvider.notifier).reread().ignore();
          }
          if (ref.read(obeBookProvider.exists)) {
            ref.read(obeBookProvider.notifier).reread().ignore();
          }
          // 不在前台时到点了、没做成的，现在做。刚试过的不算，来回切换时不会几下就试满。
          unawaited(checkDue(
            ProviderScope.containerOf(context, listen: false),
            again: DateTime.now().subtract(const Duration(minutes: 5)),
          ));
        },
        // 切走了：在录的不要了（后台也录不了）；在识别的照常识别。已建立的外部 MCP
        // 长连接也一并释放（保留工具清单缓存），避免后台空耗电。
        onHide: () {
          unawaited(keepDueAlive());
          // 删除、移动等着撤销的几秒里切走，马上做掉：应用可能就此被收走。
          if (ref.read(mailboxProvider.exists)) unawaited(ref.read(mailboxProvider.notifier).settle());
          if (_voice.listening) _voice.cancel();
          if (ref.read(mcpHubProvider.exists)) ref.read(mcpHubProvider).disconnectAll();
        });
    _handoffs = _voice.handoffs;
    _voice.addListener(_onVoice);
    _taskChanges = ref.read(taskChangesProvider)..addListener(_onTaskChanged);
    _promptDue = ref.read(reminderSchedulerProvider).permissionPromptDue
      ..addListener(_whenIdle);
    // 每天第一次进前台时静默检查更新（见 UpdateNotifier）；查到没被「稍后」过的新版本
    // 就弹面板，正忙着就等闲下来（见 [_whenIdle]）。
    // 邮箱增减、等新邮件的迷你应用变了时，后台查新邮件跟着登记或撤掉。
    ref.listenManual(mailAccountsProvider, fireImmediately: true, (_, _) => _scheduleMailWatch());
    _mailApps.addListener(_scheduleMailWatch);
    ref.listenManual(updateProvider, (previous, next) {
      if (!mounted) return;
      if (next case UpdateAvailable(announce: true)) {
        _updateDue = true;
        _whenIdle();
      }
      sayDownloaded(context, ref, previous, next);
    });
    // 应用替用户检查一件要办的事时，权限弹窗开在最外层。
    MiniAppHosts.rootContext = () => ref.read(rootNavigatorProvider).currentContext;
    // 应用改 App 的部分连续出错、被停用了：记下来，告诉用户。
    stopFailedApps(ref.read(pluginKernelProvider), (app) {
      // 可能正在画这一帧，提示放到之后。
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showRucSnackBar(
              L10n.of(context).appChangesFailed(app.name),
              action: SnackBarAction(
                label: L10n.of(context).appChangesFailedView,
                onPressed: () => pushManage(context, MiniAppManagePage(id: app.id)),
              ),
            );
        })
        ..scheduleFrame();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (taps.takeLaunchTarget() case final target?) _openReminder(target);
      unawaited(liveChannel.takeLaunchTap().then((tap) {
        if (tap != null) _openReminder(tap.target, action: tap.action);
      }));
      // 启动 App 的那次点击只处理一次：换身份时外壳整个重建，再问一遍会得到同一个
      // 地址，又打开一遍那一页。
      if (!_widgetLaunchTaken) {
        _widgetLaunchTaken = true;
        unawaited(
          HomeWidget.initiallyLaunchedFromHomeWidget()
              .then(_openWidget)
              .catchError((Object _) {}),
        );
      }
      _whenIdle();
      // 冷启动时把「此刻」替没放的磁贴说话要用的几样取一遍，放在第一帧之后：「今天」
      // 页先按自己要的去取，这一遍遇到正在取的就等它，不另起请求。
      warmUp(ProviderScope.containerOf(context, listen: false));
    });
  }

  /// 任务有变动：重新约下一次叫醒。一次改动要存几回，等停下来再算。
  void _onTaskChanged() {
    _rescheduling?.cancel();
    _rescheduling = Timer(const Duration(seconds: 1), () {
      if (mounted) unawaited(rescheduleDue(ProviderScope.containerOf(context, listen: false)));
    });
  }

  void _openWidget(Uri? uri) {
    if (uri == null) return;
    _openReminder(widgetTarget(uri));
  }

  void _onDebugRender() => setState(() {});

  late final _benchDriver = _ShellBenchDriver(this);

  static final _mailApps = Listenable.merge([UserApps.changes, PluginSwitches.changes, AppPermissions.changes]);

  void _scheduleMailWatch() {
    if (ref.read(mailAccountsProvider).value case final accounts?) {
      ref.read(mailWatchSchedulerProvider)(ref.read(mailPrefsProvider), accounts).ignore();
    }
  }

  @override
  void dispose() {
    _mailApps.removeListener(_scheduleMailWatch);
    _taskChanges.removeListener(_onTaskChanged);
    _rescheduling?.cancel();
    DebugRender.premiumGlass.removeListener(_onDebugRender);
    DebugRender.frostGhost.removeListener(_onDebugRender);
    DebugRender.premiumLens.removeListener(_onDebugRender);
    DebugRender.tabMasking.removeListener(_onDebugRender);
    DebugRender.lensOptics.removeListener(_onDebugRender);
    if (identical(FrameBench.instance.driver, _benchDriver)) FrameBench.instance.driver = null;
    _taps.cancel();
    _widgetTaps.cancel();
    _foregroundJobs.stop();
    _miniApps.stop();
    _live.stop();
    unawaited(_liveTaps.cancel());
    if (openTabbedMiniApp == _openTabbedApp) openTabbedMiniApp = null;
    if (openRemiTab == _openAssistant) openRemiTab = null;
    _lifecycle.dispose();
    _voice.removeListener(_onVoice);
    _pillHeld.dispose();
    _listenRequests.dispose();
    _promptDue.removeListener(_whenIdle);
    for (final c in _controllers.values) {
      c.dispose();
    }
    _bar.dispose();
    super.dispose();
  }

  /// 底栏长按松手、录音交给了助手页：助手页从圆钮展开，输入条一出现就是「正在识
  /// 别」；底栏的录音条等展开盖住以后再收。
  void _onVoice() {
    if (_voice.handoffs == _handoffs || !mounted) return;
    _handoffs = _voice.handoffs;
    // 底栏的录音条留到 Remi 页画出输入条（正在识别）再收，中间不闪回标签栏。
    _pillHeld.value = true;
    _openAssistant();
    SchedulerBinding.instance.addPostFrameCallback((_) => _pillHeld.value = false);
  }

  /// 切到 Remi 页。上面压着二级页时先回到外壳这一层。
  void _openAssistant({bool listen = false}) {
    Navigator.of(context).popUntil((route) => route.isFirst);
    final mounted = _visited.contains(_remi);
    _select(_remi);
    if (!listen) return;
    // 第一次进 Remi 页时它这一帧才挂上：等它挂好开始听，再发请求。
    if (mounted) {
      _listenRequests.value++;
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) => _listenRequests.value++);
    }
  }

  /// 去某个功能：在底栏上就切过去，不在就压一个二级页（2026-12-11 Echo 定）。
  void _go(String tab, Widget Function() page) {
    final nav = Navigator.of(context);
    if (_tabs.contains(tab)) {
      nav.popUntil((route) => route.isFirst);
      _select(tab);
    } else {
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => page())));
    }
  }

  late final _nav = TodayNav(
    openTimetable: () => _go('timetable', () => AppPages.agenda(const TimetablePage())),
    openCard: () => _go('card', () => AppPages.card(const CardPage(active: true))),
    openAssistant: _openAssistant,
  );

  /// 迷你应用放在底栏上时，打开它就是切到那一格（见 [openMiniApp]）。
  bool _openTabbedApp(MiniAppManifest app, String? action) {
    // 它自己的一格，或它代替的那一格。
    final tab = _tabs.where((t) => _choice(t)?.app?.id == app.id).firstOrNull;
    if (!mounted || tab == null) return false;
    Navigator.of(context).popUntil((route) => route.isFirst);
    _select(tab);
    if (action != null) {
      // 第一次切过去时应用才开始建，等它开起来再交按钮。
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!deliverToOpenMiniApp(app, action)) pendingMiniAppActions[app.id] = action;
      });
    }
    return true;
  }

  static const _system = MethodChannel('rucgo/system');

  void _onHintAction(VoiceHint hint) {
    _voice.dismissHint();
    switch (hint) {
      case VoicePermissionHint():
        _system.invokeMethod<void>('openAppSettings');
      case VoiceNotConfiguredHint():
        ModelSettingsPage.open(context);
      case _:
        break;
    }
  }

  /// 手上没有别的事：没压着页面或面板，没在打字、录音、排磁贴，也不在 Remi 页。
  bool get _idle =>
      (ModalRoute.isCurrentOf(context) ?? true) &&
      View.of(context).viewInsets.bottom == 0 &&
      !_voice.active &&
      !_editingTiles &&
      !_onRemi;

  /// 要主动弹的面板（新版本、通知权限）只在闲着时弹，一次一张。正忙着就先记着，回到外壳、
  /// 换标签、排完磁贴、回到前台时再看一次。
  void _whenIdle() {
    if (!mounted || !(_updateDue || _promptDue.value) || !_idle) return;
    if (_updateDue) {
      _updateDue = false;
      // 等着的这会儿在关于页点过了「稍后」、已经在下载的，不再弹。
      if (ref.read(updateProvider) case UpdateAvailable(announce: true)) {
        unawaited(showUpdateSheet(context));
        return;
      }
    }
    if (_promptDue.value) unawaited(askNotificationsOnce(context, ref));
  }

  void _checkIdleSoon() => WidgetsBinding.instance.addPostFrameCallback((_) => _whenIdle());

  /// 上面的页面、面板关掉，外壳重新在最上面时也会走到这里。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) ?? true) _checkIdleSoon();
  }

  /// 别的应用分享来的，放进 Remi 的输入条。
  Future<void> _ask(String id, String text) async {
    final files = await sharedFiles(id);
    if (!mounted || (files.isEmpty && text.isEmpty)) return;
    ref.read(assistantPrefillProvider.notifier).ask(text, files: files);
  }

  /// 点开提醒通知或桌面小组件，去对应的那一页。没登录时那一页自己会给登录入口。
  ///
  /// 是二级页的就压在当前页上面：人可能正填着一张表，退回来还在。是标签页的只能先
  /// 回到外壳这一层。
  /// [action]：从进行中通知的按钮打开时那个按钮的编号（见 [OpenBuild]）。
  void _openReminder(ReminderTarget target, {String? action}) {
    if (!mounted) return;
    final nav = Navigator.of(context);
    void push(Widget page) => nav.push(MaterialPageRoute<void>(builder: (_) => page));

    // App 里的功能与服务页走同一份：被应用代替了，点开的就是那个应用。
    void feature(String id) => unawaited(ref.read(appEntriesProvider).feature(id)!.open(context));

    switch (target) {
      // 登记它的插件停用了：停在 App 首页。
      case OpenRoute(:final id, :final data):
        final routes = ref.read(pluginKernelProvider).get(openRoutes, null);
        if (routes.where((r) => r.id == id).firstOrNull case final route?) unawaited(route.open(context, data));
      case OpenMiniApp(:final caller, :final action):
        if (miniAppByCaller(caller) case final app?) unawaited(openMiniApp(context, app, action: action));
      case OpenBuild(:final project):
        unawaited(BuildScreen.open(context, ref, project, action: action ?? target.action));
      case OpenRemi():
        _openAssistant();
      case OpenAsk(:final files, :final text):
        nav.popUntil((route) => route.isFirst);
        _openAssistant();
        unawaited(_ask(files, text));
      case OpenCourses(:final homework):
        feature('myCourses');
        if (homework != null) unawaited(ObeHomeworkPage.open(context, homework));
      case OpenTodos():
        feature('todos');
      case OpenMail(:final mail):
        feature('mail');
        if (mail != null) {
          unawaited(MailPage.open(context, MailSummary.fromJson(jsonDecode(mail) as Map<String, dynamic>)));
        }
      case OpenModelSettings():
        ModelSettingsPage.open(context);
      case OpenUsage():
        unawaited(UsagePage.open(context));
      case OpenTimetable():
        _nav.openTimetable();
      case OpenCard():
        _nav.openCard();
      case OpenReservations():
        feature('reservations');
      case OpenElectricity():
        feature('power');
      case OpenActivity(:final id, :final name):
        push(ActivityPage(id: id, name: name));
      case OpenGrades():
        feature('grades');
      case OpenExams():
        feature('exams');
      // 付款码、扫一扫照常过验证：从桌面点进来与在 App 里点一样。
      case OpenPayCode():
        unawaited(PayCodePage.open(context));
      case OpenScan():
        unawaited(ScanFlow.open(context));
      case OpenWaterCode():
        unawaited(WaterCodeSheet.open(context));
      case OpenApplications():
        feature('applications');
      case OpenRepairs():
        feature('repair');
      case OpenLibrary():
        feature('library');
      case OpenTopUp():
        _nav.openCard();
        unawaited(TopUpSheet.open(context));
      case OpenHospital():
        feature('hospital');
      case OpenPayElectricity():
        push(AppPages.power(const ElectricityPage()));
        unawaited(_payElectricity());
      case OpenTask(:final id):
        unawaited(SpawnedPage.open(context, id, nav: _nav));
      case OpenSignIn():
        // 余额、电量、日程都在统一身份认证之后，按门户登录。
        unawaited(signIn(context, ref, portalSystem));
    }
  }

  /// 电量低的通知上点「缴电费」：电费页之上直接弹出缴费面板。没绑宿舍就停在电费页，
  /// 那一页自己会让人去绑。
  Future<void> _payElectricity() async {
    final DormPower power;
    try {
      power = await ref.container.readSettled(dormPowerProvider.future);
    } on Object {
      // 取数失败由电费页自己展示与重试，这里不冒出未捕获异步异常。
      return;
    }
    final dorm = power.dorm;
    final electricity = power.power;
    if (dorm == null || electricity == null || !mounted) return;
    await ElectricityPaySheet.open(context, dorm, electricity);
  }

  void _select(String index) {
    if (index != _tab) FrameRecorder.instance.mark('切标签 $_tab→$index');
    if (index == _tab && index == _remi) return;
    if (index == _tab) {
      // 再点一次当前标签：回到顶部，大标题展开；日程页回到今天。
      final controller = _controller(index);
      if (controller.home case final home?) {
        home();
      } else if (controller.hasClients) {
        if (Motion.reduced(context)) {
          controller.jumpTo(0);
        } else {
          controller.animateTo(
            0,
            duration: Motion.page,
            curve: Motion.pageCurve,
          );
        }
      }
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _tab = index;
      _visited.add(index);
      if (index != _remi) _lastTab = index;
    });
    _checkIdleSoon();
    // 换到别的标签，底栏一定在：刚点完它就消失，等于没给反馈。
    _bar.show();
  }

  /// 往下读时底栏跟着让开，往回滚时立刻跟着出来，按滚动的距离走。
  ///
  /// 只认最外一层的纵向滚动：页面里横着滚的胶囊条不算。滚不了
  /// 多少的页面（不到两屏的余量）、回到顶部、到了底部时都显示——内容就这么点，把
  /// 底栏藏起来只会让人找不到它。
  bool _onScroll(ScrollNotification n) {
    // Remi 页的输入条压在底栏上方：底栏不跟着滚动让开，否则输入条下面空出一块。
    if (_onRemi) return false;
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final m = n.metrics;
    final room = m.maxScrollExtent < 240 || m.fromTop < 40
        ? 0.0
        : double.infinity;
    switch (n) {
      case ScrollUpdateNotification() when m.extentAfter < 2:
        _bar.show();
      case ScrollUpdateNotification(:final scrollDelta?):
        _bar.follow(scrollDelta, room: room);
      case ScrollEndNotification():
        _bar.settle(room: room);
      default:
    }
    return false;
  }

  /// 底栏上的一格。在 Remi 页时都用未选中的图标。
  GlassTab _glassTab(String tab, L10n l10n) {
    final choice = _choice(tab);
    final (icon, active, label) = switch (tab) {
      _ when choice?.app != null => (choice!.icon, choice.activeIcon, choice.label),
      'today' => (Icons.today_outlined, Icons.today, l10n.tabToday),
      'services' => (Icons.apps_outlined, Icons.apps, l10n.tabServices),
      'timetable' => (Icons.calendar_view_week_outlined, Icons.calendar_view_week, l10n.tabTimetable),
      'card' => (Icons.credit_card_outlined, Icons.credit_card, l10n.tabCard),
      _ => (choice?.icon ?? Icons.circle_outlined, choice?.activeIcon ?? Icons.circle, choice?.label ?? tab),
    };
    return GlassTab(icon: Icon(icon), activeIcon: Icon(_onRemi ? icon : active), label: label);
  }

  ShellTabChoice? _choice(String tab) => ref.read(shellTabChoicesProvider).named(tab);

  void _onEditing(bool on) {
    _editingTiles = on;
    if (!on) _checkIdleSoon();
  }

  /// 外壳里的一页。
  Widget _page(String tab, MediaQueryData media) => switch (tab) {
        // 应用的一格，或代替了自带的一格。
        _ when _choice(tab)?.app != null => _appPage(_choice(tab)!.app!),
        'today' => AppPages.today(TodayPage(controller: _controller(tab), nav: _nav, onEditing: _onEditing), controller: _controller(tab)),
        'timetable' => AppPages.agenda(TimetablePage(controller: _controller(tab)), controller: _controller(tab)),
        'card' => AppPages.card(CardPage(active: _tab == tab, controller: _controller(tab)), controller: _controller(tab)),
        'news' => AppPages.news(const NewsFeedPage()),
        'services' => AppPages.services(ServicesPage(controller: _controller(tab), nav: _nav), controller: _controller(tab)),
        // Remi 页的输入条与底栏隔一个浮层间距，和底栏与屏幕底边一样。键盘弹起时外壳的
        // Scaffold 把正文缩到键盘上方，这一页就只有那么高；键盘升过底栏以前，输入条不动。
        _remi => MediaQuery(
            data: media.copyWith(
              size: Size(media.size.width, media.size.height - media.viewInsets.bottom),
              padding: media.padding.copyWith(
                bottom: math.max(0, media.viewPadding.bottom + floatGap + _barHeight - media.viewInsets.bottom),
              ),
              viewInsets: EdgeInsets.zero,
            ),
            child: AppPages.remi.of(
              AssistantPage(nav: _nav, active: _onRemi, listenRequests: _listenRequests),
              data: RemiPageProps(
                active: _onRemi,
                openCard: _nav.openCard,
                openTimetable: _nav.openTimetable,
                listenRequests: _listenRequests,
              ),
            ),
          ),
        _ => const SizedBox.shrink(),
      };

  Widget _appPage(MiniAppManifest app) =>
      MiniAppScreen(key: ValueKey(app.caller), app: app, action: pendingMiniAppActions.remove(app.id));

  @override
  Widget build(BuildContext context) {
    _bar.reduced = Motion.reduced(context);
    final l10n = L10n.of(context);
    final c = context.colors;
    final media = MediaQuery.of(context);
    ref.listen(assistantPrefillProvider, (_, text) {
      if (text != null) _openAssistant();
    });
    ref.watch(shellTabChoicesProvider);
    final tabs = ['today', ...ref.watch(shellTabsProvider), 'services'];
    final pages = [...tabs, _remi];
    // 底栏上拿掉了当前这一格（在设置里改的）：回到今天。
    if (!pages.contains(_tab)) {
      _tab = 'today';
      _lastTab = 'today';
    }
    if (!tabs.contains(_lastTab)) _lastTab = 'today';
    // 键盘弹起时底栏让开，免得夹在键盘与搜索结果之间；开着读屏导航时一直显示，
    // 藏起来的东西读屏找不到。
    final forced = media.accessibleNavigation
        ? false
        : media.viewInsets.bottom > 0
        ? true
        : null;
    // 各页面列表底部的留白：手势条、底栏与两者之间的距离，由外壳一次给足，页面不
    // 自己算。
    final reserved = media.padding.bottom + floatGap + _barHeight + Gap.s;

    // 底栏连同与底边的距离一起滑出屏幕，再多走一小段，阴影也不留在屏幕边上。
    _bar.extent = media.padding.bottom + floatGap + _barHeight + Gap.m;

    // 顶部吸顶区后面和底栏后面的两块渐进模糊共用一次背景读取，每帧少拷一遍整屏
    // （见 [ProgressiveBlurGroup]）。两块不重叠，中间画的东西（顶栏的字和按钮）
    // 也不落在底部那块里；浮在底栏上方的浏览器胶囊、语音提示画在底部模糊之后。
    // 在 Remi 页按返回：回到刚才那个标签，和以前从圆钮展开的页按返回收回去一样。
    return PopScope(
      canPop: !_onRemi,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(_lastTab);
      },
      child: ProgressiveBlurGroup(
      child: Scaffold(
        // 底栏放在 bottomNavigationBar 的位置、内容延伸到它后面：提示条（复制错误、
        // 固定到「今天」）这样才浮在底栏上方，而不是压在它上面。
        extendBody: true,
        body: Stack(
          children: [
            Positioned.fill(
              child: MediaQuery(
                data: media.copyWith(
                  padding: media.padding.copyWith(bottom: reserved),
                ),
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  // 用 IndexedStack 而非按下标重建：切回来时滚动位置与已取到的数据都
                  // 还在，否则每次切页都要重新请求一遍各系统。
                  child: IndexedStack(
                    index: pages.indexOf(_tab).clamp(0, pages.length - 1),
                    // 看不见的标签页停掉动画：IndexedStack 只是不画它们，转圈、过渡
                    // 照样每帧重建，应用一直闲不下来。按标签编 key：底栏换了中间几格、
                    // 顺序变了，各页的状态还跟着自己走。
                    children: [
                      for (final tab in pages)
                        KeyedSubtree(
                          key: ValueKey(tab),
                          child: RepaintBoundary(
                            child: TickerMode(
                              enabled: tab == _tab,
                              child: _visited.contains(tab) ? _page(tab, media) : const SizedBox.shrink(),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            // 底栏后面那一段渐隐的底：内容滚到底栏后面时不是被一条直线切开。画在
            // 浮层下面、和顶部模糊共用读取，所以放在这里，不放进底栏那一层。
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: media.padding.bottom + floatGap + _barHeight + Gap.xxl,
              child: ListenableBuilder(
                listenable: _bar,
                builder: (context, _) {
                  // 1 是完全露出。渐隐的底跟着底栏一起淡出：底栏让开以后，内容一直
                  // 读到屏幕底边。
                  final away = switch (forced) {
                    true => _bar.extent,
                    false => 0.0,
                    null => _bar.value,
                  };
                  final t = 1 - away / _bar.extent;
                  // Remi 页自己在输入条后面画了一段，一直铺到屏幕底边：这里再叠一段会把输入条
                  // 的下沿也糊进去。
                  return t > 0 && !_onRemi ? RucBottomFade(t: t) : const SizedBox.shrink();
                },
              ),
            ),
            // 收起的浏览器浮在底栏上方，底栏让开时跟着往下走。
            ListenableBuilder(
              listenable: _bar,
              builder: (context, child) => Positioned(
                left: pageInset,
                right: pageInset,
                // 底栏整个让开以后停在导航条上方，不跟着沉到屏幕底边。
                bottom: math.max(
                  media.padding.bottom + Gap.s,
                  reserved + Gap.xs - _bar.value,
                ),
                child: child!,
              ),
              // Remi 页上这个位置是输入条：收起的浏览器回别的标签再找。
              child: Offstage(offstage: _onRemi, child: const Center(child: BrowserPill())),
            ),
            // 插件放在底栏上方的一小条，跟着底栏往下走、让开。
            if (!_onRemi)
              ListenableBuilder(
                listenable: _bar,
                builder: (context, child) => Positioned(
                  left: pageInset,
                  right: pageInset,
                  bottom: media.padding.bottom + floatGap + _barHeight + Gap.m - _bar.value,
                  child: child!,
                ),
                child: PluginWrap(
                  point: aboveBar,
                  data: AboveBarProps(tab: _tab),
                  child: const SizedBox.shrink(),
                ),
              ),
            // 底栏长按时的提示：底栏上方居中一颗玻璃胶囊。松手交给助手页以后由那边显示。
            Positioned(
              left: floatInset,
              right: floatInset,
              bottom: media.padding.bottom + floatGap + _barHeight + Gap.m,
              child: Center(
                child: ListenableBuilder(
                  listenable: _voice,
                  builder: (context, _) => VoiceHintPill(
                    hint: _voice.origin == VoiceOrigin.dock ? _voice.hint : null,
                    onAction: _onHintAction,
                  ),
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: _FloatingBar(
          shift: _bar,
          forced: forced,
          bottom: media.padding.bottom + floatGap,
          // 液态玻璃只用在这一层浮在内容上的东西上，列表与卡片保持实色。选中
          // 靠实心图标、加粗的字与那块滑动的透镜表示，不用人大红：红色留给钱。
          // 助手圆钮与底栏并排，在同一层里一起跟着滚动让开、键盘弹起时一起藏起来。
          child: AssistantDock(
            height: _barHeight,
            voice: _voice,
            held: _pillHeld,
            buttonKey: _buttonKey,
            onOpen: ({bool listen = false}) => _openAssistant(listen: listen),
            tabBar: GlassTabBar.bottom(
              quality: DebugRender.premiumGlass.value && DebugRender.premiumLens.value ? null : GlassQuality.standard,
              backgroundQuality: DebugRender.premiumGlass.value ? null : GlassQuality.standard,
              maskingQuality: DebugRender.tabMasking.value ? MaskingQuality.high : MaskingQuality.off,
              indicatorLens: DebugRender.lensOptics.value ? null : IndicatorLensOptics.disabled,
              settings: floatingGlassSettings(context),
              // 在 Remi 页时底栏上哪一格都不算选中：透镜收起，图标都用未选中的样子。
              selectedIndex: tabs.indexOf(_onRemi ? _lastTab : _tab),
              showIndicator: !_onRemi,
              // 点下就报，点的是当前那个也报：再点一次回顶部靠的就是它。
              onTabSelected: (i) => _select(tabs[i]),
              horizontalPadding: 0,
              verticalPadding: 0,
              barHeight: _barHeight,
              iconSize: 23,
              labelFontSize: 11.5,
              selectedIconColor: _onRemi ? c.textSecondary : c.textPrimary,
              unselectedIconColor: c.textSecondary,
              selectedLabelColor: _onRemi ? c.textSecondary : c.textPrimary,
              unselectedLabelColor: c.textSecondary,
              tabs: [for (final tab in tabs) _glassTab(tab, l10n)],
            ),
          ),
        ),
    ),
    ),
    );
  }
}

/// 底栏外面那一圈：底栏随滚动滑出、滑回。底栏后面那段渐隐的底在外壳的正文层里
/// 画（和顶部模糊共用读取），见 [_AppShellState.build]。
class _FloatingBar extends StatelessWidget {
  const _FloatingBar({
    required this.shift,
    required this.forced,
    required this.bottom,
    required this.child,
  });

  /// 跟着滚动让开了多少。
  final ScrollFollower shift;

  /// 不看滚动、直接定死：true 让开（键盘弹起），false 露出（读屏导航）。
  final bool? forced;

  /// 底栏下缘离屏幕底边多远。
  final double bottom;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final fade = bottom + _barHeight + Gap.xxl;
    return SizedBox(
      height: fade,
      child: ListenableBuilder(
        listenable: shift,
        builder: (context, child) {
          final away = switch (forced) {
            true => shift.extent,
            false => 0.0,
            null => shift.value,
          };
          final hidden = away >= shift.extent;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: floatInset,
                right: floatInset,
                bottom: bottom,
                height: _barHeight,
                child: Offstage(
                  offstage: hidden,
                  child: Transform.translate(
                    offset: Offset(0, away),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: maxSheetWidth),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        child: child,
      ),
    );
  }
}

/// 调试页的自动跑分借外壳切标签、打开助手。
class _ShellBenchDriver implements ShellDriver {
  _ShellBenchDriver(this._state);

  final _AppShellState _state;

  @override
  int get tab => _state._onRemi ? 4 : _state._tabs.indexOf(_state._tab);

  @override
  void selectTab(int index) {
    final tabs = _state._tabs;
    if (index < tabs.length) _state._select(tabs[index]);
  }

  @override
  ScrollController? scrollController(int index) {
    final tabs = _state._tabs;
    return index >= 0 && index < tabs.length ? _state._controller(tabs[index]) : null;
  }

  @override
  Route<void> openSecondary() {
    final route = MaterialPageRoute<void>(builder: (_) => const SettingsPage());
    unawaited(navigator.push(route));
    return route;
  }

  @override
  void openAssistant() => _state._openAssistant();

  @override
  void closeAssistant() => _state._select(_state._lastTab);

  @override
  NavigatorState get navigator => Navigator.of(_state.context);
}
