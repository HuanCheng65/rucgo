import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassBackdropGroup;

import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../background/refresh_log.dart';
import '../../debug/frame_bench.dart';
import '../../debug/frame_recorder.dart';
import '../../debug/render_switches.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/authorization.dart' show FileAuthLog, authLogProvider;
import '../../state/dependencies.dart';
import '../../state/plugins.dart';
import '../../miniapp/demo_page.dart';
import '../../miniapp/builder/build_screen.dart';
import '../../miniapp/studio/studio_debug_page.dart';
import '../../miniapp_spike/spike_page.dart';
import '../../state/developer_mode.dart';
import '../../state/settings.dart' show appVersionProvider;
import '../../debug/python_probe_page.dart';
import '../card/exchange_log_page.dart';
import '../session_page.dart';
import '../welcome/welcome_page.dart';
import 'plugins_page.dart';
import 'settings_widgets.dart';

/// 排查问题用的两个工具。平时用不上，但出了问题要发给开发者的东西都在这里。
class DebugPage extends ConsumerWidget {
  const DebugPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    // 后台没有界面，最近一次的结果只在这里看得到。进页时读一次即可。
    final lastRun = RefreshRecord.read(ref.read(preferencesProvider));
    void push(Widget page) =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => page));
    return Scaffold(
      body: RucPage(
        title: l10n.settingsDebug,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            footer: l10n.developerModeFooter,
            children: [
              SettingsSwitchTile(
                title: l10n.developerMode,
                value: true,
                onChanged: (_) {
                  ref.read(developerModeProvider.notifier).set(false);
                  Navigator.of(context).pop();
                },
              ),
            ],
          ),
          SettingsGroup(
            footer: l10n.settingsDebugFooter,
            children: [
              SettingsTile(
                title: 'Python 测速',
                onTap: () => push(const PythonProbePage()),
              ),
              SettingsTile(
                title: l10n.actionSessionDebug,
                subtitle: l10n.settingsSessionDebugHint,
                onTap: () => push(
                  SessionPage(
                    store: ref.read(sessionStoreProvider),
                    manager: ref.read(sessionManagerProvider),
                  ),
                ),
              ),
              SettingsTile(
                title: l10n.exchangesTitle,
                subtitle: l10n.settingsExchangeLogHint,
                onTap: () => push(const ExchangeLogPage()),
              ),
              SettingsTile(
                title: l10n.debugAuthLogExport,
                subtitle: l10n.debugAuthLogExportHint,
                onTap: () => _exportAuthLog(context, ref),
              ),
              SettingsTile(
                title: '迷你应用组件目录',
                onTap: () => push(const MiniAppDemoPage()),
              ),
              SettingsTile(
                title: '插件',
                onTap: () => push(const PluginsPage()),
              ),
              SettingsTile(
                title: '写应用',
                onTap: () => BuildScreen.create(context, ref),
              ),
              SettingsTile(
                title: '写应用环境',
                onTap: () => push(const StudioDebugPage()),
              ),
              SettingsTile(
                title: '迷你应用渲染测试',
                onTap: () => push(const MiniAppSpikePage()),
              ),
              SettingsTile(
                title: l10n.debugFrames,
                onTap: () => push(const FrameTimingsPage()),
              ),
              SettingsTile(
                title: l10n.debugReplayOpening,
                onTap: () => Navigator.of(context).push(WelcomePage.replay()),
              ),
              SettingsTile(
                title: l10n.debugBackgroundTitle,
                subtitle: switch (lastRun) {
                  null => l10n.debugBackgroundNever,
                  final r => [
                    l10n.debugBackgroundOutcome(
                      DateFormat('MM-dd HH:mm').format(r.at),
                      r.outcome.name,
                    ),
                    ?r.error,
                  ].join('\n'),
                },
              ),
            ],
          ),
          // 插件试验放在最后，不挤动上面常用的几项。
          SettingsGroup(children: _pluginSwitches(ref)),
        ],
      ),
    );
  }

  /// 插件试验：装、撤示例插件和记忆插件，去课表、Remi 设置里看效果。
  List<Widget> _pluginSwitches(WidgetRef ref) {
    ref.watch(pluginGenerationProvider);
    final kernel = ref.watch(pluginKernelProvider);
    final demo = ref.watch(demoTimetablePluginProvider);
    return [
      SettingsSwitchTile(
        title: '插件试验：课表标出早八',
        value: kernel.isActive(demo.id),
        onChanged: (on) => kernel.setEnabled(demo, on),
      ),
      SettingsSwitchTile(
        title: '插件试验：记忆插件',
        value: kernel.isActive('remi.memory'),
        onChanged: (on) => kernel.setEnabled(ref.read(memoryPluginProvider), on),
      ),
    ];
  }

  /// 把打过码的一份授权日志交给系统的分享面板（见 [FileAuthLog.exportMasked]）。
  Future<void> _exportAuthLog(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    // App 里给的一定是落盘的那份（见 `AppServices`）。
    final log = ref.read(authLogProvider) as FileAuthLog;
    final file = await log.exportMasked(await getTemporaryDirectory());
    if (file == null) {
      messenger.showRucSnackBar(l10n.debugAuthLogEmpty);
      return;
    }
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
  }
}

/// 帧耗时记录：开着正常用，卡了以后把报告分享出去（见 [FrameRecorder]）。
class FrameTimingsPage extends ConsumerWidget {
  const FrameTimingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final recorder = FrameRecorder.instance;
    return Scaffold(
      body: ListenableBuilder(
        listenable: recorder,
        builder: (context, _) => RucPage(
          title: l10n.debugFrames,
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            SettingsGroup(
              first: true,
              footer: l10n.debugFramesFooter,
              children: [
                SettingsSwitchTile(
                  title: l10n.debugFramesRecord,
                  subtitle: l10n.debugFramesCount(
                    recorder.frameCount,
                    recorder.seconds,
                  ),
                  value: recorder.recording,
                  onChanged: (v) => recorder.recording = v,
                ),
                SettingsTile(
                  title: l10n.debugFramesShare,
                  onTap: recorder.frameCount == 0
                      ? null
                      : () async {
                          final version = ref
                              .read(appVersionProvider)
                              .value
                              ?.version;
                          await SharePlus.instance.share(
                            ShareParams(
                              text: recorder.report(version: version),
                            ),
                          );
                        },
                ),
                SettingsTile(
                  title: l10n.debugFramesClear,
                  onTap: recorder.frameCount == 0 ? null : recorder.clear,
                ),
              ],
            ),
            // 自动跑分：按脚本切标签、开关助手，几种开关组合轮流跑三轮。
            ListenableBuilder(
              listenable: FrameBench.instance,
              builder: (context, _) {
                final bench = FrameBench.instance;
                return SettingsGroup(
                  footer: l10n.debugBenchFooter,
                  children: [
                    SettingsTile(
                      title: bench.running
                          ? bench.progress
                          : l10n.debugBenchRun,
                      onTap: bench.running || bench.driver == null
                          ? null
                          : bench.run,
                    ),
                    if (bench.result case final result?)
                      SettingsTile(
                        title: l10n.debugBenchShare,
                        onTap: () =>
                            SharePlus.instance.share(ShareParams(text: result)),
                      ),
                  ],
                );
              },
            ),
            // 临时关掉某样效果再记一次，比出它在这台手机上占多少帧时间。只在这里改，
            // 不存，App 重开就恢复；开关状态写进报告。
            ListenableBuilder(
              listenable: Listenable.merge([
                DebugRender.blur,
                DebugRender.premiumGlass,
                DebugRender.premiumLens,
                DebugRender.frostGhost,
                DebugRender.glassSharing,
              ]),
              builder: (context, _) => SettingsGroup(
                children: [
                  SettingsSwitchTile(
                    title: l10n.debugFramesBlur,
                    value: DebugRender.blur.value,
                    onChanged: (v) => DebugRender.blur.value = v,
                  ),
                  SettingsSwitchTile(
                    title: l10n.debugFramesPremiumGlass,
                    value: DebugRender.premiumGlass.value,
                    onChanged: (v) => DebugRender.premiumGlass.value = v,
                  ),
                  SettingsSwitchTile(
                    title: l10n.debugFramesPremiumLens,
                    value: DebugRender.premiumLens.value,
                    onChanged: (v) => DebugRender.premiumLens.value = v,
                  ),
                  SettingsSwitchTile(
                    title: l10n.debugFramesFrostGhost,
                    value: DebugRender.frostGhost.value,
                    onChanged: (v) => DebugRender.frostGhost.value = v,
                  ),
                  SettingsSwitchTile(
                    title: l10n.debugFramesGlassSharing,
                    value: DebugRender.glassSharing.value,
                    onChanged: (v) {
                      DebugRender.glassSharing.value = v;
                      GlassBackdropGroup.distinctFilters = v;
                      // 磨砂的滤镜在玻璃重画时才换：把所有东西都标记重画一次。
                      void repaint(RenderObject o) {
                        o.markNeedsPaint();
                        o.visitChildren(repaint);
                      }

                      for (final view in RendererBinding.instance.renderViews) {
                        repaint(view);
                      }
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
