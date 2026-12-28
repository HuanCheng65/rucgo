/// 迷你应用管理各页共用的：数据、应用行、权限行、时间写法。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../plugins/switches.dart';
import '../../ui/async_view.dart';
import '../../ui/settings/settings_widgets.dart';
import '../apps.dart';
import '../builder/app_look.dart';
import '../exports.dart' show loadMiniAppManifest;
import '../permissions.dart';
import '../user_apps.dart';

/// 装着的每个应用编译时收的清单，按调用方编号。
final miniAppManifestsProvider = FutureProvider.autoDispose<Map<String, Map<String, Object?>>>((ref) async {
  UserApps.changes.addListener(ref.invalidateSelf);
  ref.onDispose(() => UserApps.changes.removeListener(ref.invalidateSelf));
  final out = <String, Map<String, Object?>>{};
  for (final app in allMiniApps) {
    out[app.caller] = await loadMiniAppManifest(app) ?? const {};
  }
  return out;
}, name: 'miniAppManifests');

final _manageChanges = Listenable.merge([UserApps.changes, PluginSwitches.changes, AppPermissions.changes]);

/// 一页管理界面：装删、开关、权限变了就重画，清单读好以后才画 [builder]。
class ManagePage extends ConsumerWidget {
  const ManagePage({super.key, required this.title, this.largeTitle, this.header, required this.builder});

  final String title;
  final Widget? largeTitle;
  final Widget? header;
  final List<Widget> Function(BuildContext context, Map<String, Map<String, Object?>> manifests) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manifests = ref.watch(miniAppManifestsProvider);
    return Scaffold(
      body: ListenableBuilder(
        listenable: _manageChanges,
        builder: (context, _) => _Arrive(
          ready: manifests.showsValue,
          builder: (context, arrive) => RucPage(
            title: title,
            largeTitle: largeTitle,
            header: header,
            padding: const EdgeInsets.only(bottom: Gap.xxl),
            children: manifests.showsValue
                ? [for (final w in builder(context, manifests.requireValue)) FadeTransition(opacity: arrive, child: w)]
                : [
                    RucAsync(
                      value: manifests,
                      onRetry: () => ref.invalidate(miniAppManifestsProvider),
                      data: (_) => const SizedBox.shrink(),
                    ),
                  ],
          ),
        ),
      ),
    );
  }
}

/// 内容读好了：各组一起淡入。各组仍是列表里各自的一项、按需建，所以不拿 RucSwitcher 整个包住。
/// 一打开就有的直接显示。
class _Arrive extends StatefulWidget {
  const _Arrive({required this.ready, required this.builder});

  final bool ready;
  final Widget Function(BuildContext context, Animation<double> arrive) builder;

  @override
  State<_Arrive> createState() => _ArriveState();
}

class _ArriveState extends State<_Arrive> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: Motion.enter, value: widget.ready ? 1 : 0);
  late final _opacity = CurvedAnimation(parent: _controller, curve: Motion.enterCurve);

  @override
  void didUpdateWidget(_Arrive old) {
    super.didUpdateWidget(old);
    if (widget.ready == old.ready) return;
    widget.ready ? _controller.forward(from: 0) : _controller.value = 0;
  }

  @override
  void dispose() {
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _opacity);
}

void pushManage(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

/// 停用的图标变淡。
Widget manageIcon(MiniAppManifest app, double size, {bool faded = true}) => AnimatedOpacity(
  opacity: faded && !PluginSwitches.isOn(app.caller) ? 0.45 : 1,
  duration: Motion.press,
  curve: Motion.pressCurve,
  child: MiniAppIcon(id: app.id, icon: app.iconName, size: size),
);

/// 一项权限一行：图标、名字、现在的选择。
class PermissionRow extends StatelessWidget {
  const PermissionRow({super.key, required this.icon, required this.title, this.value, required this.onTap});

  final IconData icon;
  final String title;
  final String? value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SettingsTile(
    leading: Icon(icon, size: 22, color: context.colors.textPrimary),
    title: title,
    value: value,
    onTap: onTap,
  );
}

/// 标题下面写是哪个应用。
class AppLine extends StatelessWidget {
  const AppLine({super.key, required this.app});

  final MiniAppManifest app;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.l),
    child: Row(
      spacing: Gap.s,
      children: [
        manageIcon(app, 24, faded: false),
        Text(app.name, style: context.type.body.copyWith(color: context.colors.textSecondary)),
      ],
    ),
  );
}

/// 图标加一句话，不能点。
class ManageLine extends StatelessWidget {
  const ManageLine({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 52),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      child: Row(
        spacing: Gap.m,
        children: [
          Icon(icon, size: 22, color: context.colors.textPrimary),
          Expanded(child: Text(text, style: context.type.body)),
        ],
      ),
    ),
  );
}

/// 今天、昨天、12月21日。
String dayName(DateTime at, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final days = DateTime.utc(today.year, today.month, today.day).difference(DateTime.utc(at.year, at.month, at.day)).inDays;
  return switch (days) {
    0 => '今天',
    1 => '昨天',
    _ => '${at.month}月${at.day}日',
  };
}

String clockTime(DateTime at) => '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
