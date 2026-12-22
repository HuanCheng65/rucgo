/// 从别的应用分享过来时的那一层：透明的窗口，只有「整理成待办」的面板，盖在那个应用上。
///
/// 由安卓的 ShareActivity 起，与 App 本身是两个 isolate。只用本机的东西：课表读存着的，
/// 不去学校的系统取数（Cookie 罐归 App 那一边管，两边同时写会互相盖掉）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/theme.dart';
import '../../l10n/l10n.dart';
import '../../reminders/reminder_observer.dart';
import '../../reminders/reminder_plan.dart';
import '../../services.dart';
import '../../state/academic.dart';
import '../../state/agenda.dart';
import '../../state/booking.dart';
import '../../state/portal.dart';
import '../../state/settings.dart';
import '../../widgets/widget_snapshot.dart';
import 'intake_sheet.dart';

/// 与 ShareActivity 说话。
class ShareWindow {
  const ShareWindow();

  static const _channel = MethodChannel('rucgo/share');

  /// 分享来的内容；既没有文字也没有图片时为 null。
  Future<IntakeSource?> read() async {
    final got = (await _channel.invokeMapMethod<String, Object?>('read'))!;
    final images = (got['images'] as List?)?.cast<Uint8List>() ?? const [];
    if (images.isNotEmpty) return IntakeSource.images(images);
    final text = (got['text'] as String?)?.trim() ?? '';
    return text.isEmpty ? null : IntakeSource.text(text);
  }

  /// 打开 App 去 [target]，这个窗口随之关掉。
  Future<void> open(ReminderTarget target) => _channel.invokeMethod('open',
      Uri(scheme: 'rucgo', host: 'open', queryParameters: {'to': target.encode()}).toString());

  Future<void> close() => _channel.invokeMethod('close');
}

Future<void> runShareApp() async {
  WidgetsFlutterBinding.ensureInitialized();
  const window = ShareWindow();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final preferences = await openPreferences();
  final userAgent = preferences.getString(SettingKeys.userAgent);
  // 还没打开过 App、没登录：先去 App 里。
  if (userAgent == null) return window.open(const OpenTodos());
  final services = await AppServices.open(preferences: preferences, userAgent: userAgent, webView: false);
  if (!await services.portal.hasAccount()) return window.open(const OpenTodos());
  runApp(ProviderScope(
    retry: (_, _) => null,
    // 在这里添加的，截止前的提醒与桌面小组件当场就排好，不必等下次打开 App。
    observers: [
      ReminderObserver(services.reminders, classesChanged: (_) async {}),
      const WidgetSnapshotObserver(),
    ],
    overrides: [...services.overrides, ...localOnly],
    child: const ShareApp(window: window),
  ));
}

/// 要联网取的几样在这里一律当作取不到，「下次课前」按存着的课表算。
final localOnly = [
  scheduleOutlookProvider.overrideWith((ref) => throw const _NotHere()),
  examsProvider.overrideWith((ref) => throw const _NotHere()),
  myReservationsProvider.overrideWith((ref) => throw const _NotHere()),
];

class _NotHere implements Exception {
  const _NotHere();

  @override
  String toString() => '分享窗口里不取学校的数据';
}

class ShareApp extends ConsumerWidget {
  const ShareApp({super.key, required this.window});

  final ShareWindow window;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (theme, locale) = ref.watch(settingsProvider.select((s) => (s.theme, s.locale)));
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: locale,
      themeMode: theme,
      theme: rucTheme(Brightness.light),
      darkTheme: rucTheme(Brightness.dark),
      color: Colors.transparent,
      home: _ShareHome(window: window),
    );
  }
}

class _ShareHome extends ConsumerStatefulWidget {
  const _ShareHome({required this.window});

  final ShareWindow window;

  @override
  ConsumerState<_ShareHome> createState() => _ShareHomeState();
}

class _ShareHomeState extends ConsumerState<_ShareHome> {
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_run()));
  }

  Future<void> _run() async {
    keepStoredAgenda(ProviderScope.containerOf(context, listen: false)).ignore();
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final IntakeSource? source;
    try {
      source = await widget.window.read();
    } on PlatformException {
      if (mounted) await _say(messenger, l10n.intakeImageUnreadable);
      return;
    }
    if (source == null) return _leave();
    if (!mounted) return;
    var settings = false;
    final result = await IntakeSheet.open(
      context,
      source,
      onSettings: () => settings = true,
    );
    if (settings) return widget.window.open(const OpenModelSettings());
    if (result.count == 0) {
      // 等面板滑下去再关窗口。
      await Future<void>.delayed(Motion.exit);
      return _leave();
    }
    await _say(
      messenger,
      l10n.intakeAddedCount(result.count),
      action: SnackBarAction(
        label: l10n.intakeView,
        onPressed: () {
          _leaving = true;
          unawaited(widget.window.open(result.kind.view));
        },
      ),
    );
  }

  /// 说完就走。
  Future<void> _say(ScaffoldMessengerState messenger, String text, {SnackBarAction? action}) async {
    await messenger.showRucSnackBar(text, replace: true, action: action).closed;
    await _leave();
  }

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    await widget.window.close();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.transparent,
        // 提示条还在时点别处：马上把下面的应用还给用户。
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(_leave()),
          child: const SizedBox.expand(),
        ),
      );
}
