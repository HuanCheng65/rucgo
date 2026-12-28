import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../miniapp/user_apps.dart';
import '../../plugins/switches.dart';
import 'account_page.dart';
import 'settings_entries.dart';
import 'settings_widgets.dart';

/// 「设置」：账号与 App 怎么工作。从「今天」页右上角的头像进来。
///
/// 大标题下是搜索框，然后一张账号卡（换身份、登录状态、退出登录都在账号页里）。
/// 再往下**只放类别**，每类一行、带彩色方底的图标、右侧给出当前取值；具体的设置
/// 项都在各类的二级页里，二级页不带图标。iOS 设置、Android 设置都是这个分层：一
/// 级用来找，二级用来改。在搜索框里输入时，分组收起，直接列出各二级页里对得上的
/// 设置项。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _query = TextEditingController();

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final query = _query.text.trim();
    return Scaffold(
      body: RucPage(
        title: l10n.settingsTitle,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.xs, pageInset, 0),
            child: RucSearchField(
              controller: _query,
              hint: l10n.settingsSearchHint,
              onSubmitted: (_) {},
              onPage: true,
            ),
          ),
          RucSwitcher(
            fast: true,
            child: query.isEmpty ? const _Categories() : _Results(query: query),
          ),
        ],
      ),
    );
  }
}

/// 搜索的结果：一项一行，标题下面写它在哪一页。
class _Results extends ConsumerWidget {
  const _Results({required this.query});

  final String query;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final hits = [for (final e in settingsIndex(l10n, ref.watch)) if (e.matches(query)) e];
    // 每打一个字结果就变，逐行增减太吵：只在有与没有之间过渡。
    return RucSwitcher(
      fast: true,
      child: hits.isEmpty
          ? Padding(
              padding: const EdgeInsets.only(top: Gap.xxl),
              child: RucMessage(text: l10n.settingsSearchEmpty),
            )
          : SettingsGroup(children: [
              for (final e in hits)
                SettingsTile(
                  title: e.title,
                  subtitle: e.path.isEmpty ? null : e.path.join(' › '),
                  onTap: () => e.go(context),
                ),
            ]),
    );
  }
}

class _Categories extends ConsumerWidget {
  const _Categories();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final categories = ref.watch(settingsCategoriesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AccountCard(),
        for (final section in {for (final c in categories) c.section}.toList()..sort())
          SettingsGroup(
            children: [
              for (final c in categories)
                if (c.section == section)
                  // 应用装、删、停用不经 provider，跟着这两个通知重画。
                  ListenableBuilder(
                    listenable: Listenable.merge([UserApps.changes, PluginSwitches.changes]),
                    builder: (context, _) => Consumer(
                      builder: (context, ref, _) => SettingsCategoryRow(
                        icon: c.icon(context),
                        title: c.title(l10n),
                        value: c.value?.call(l10n, ref.watch),
                        valueColor: c.warns?.call(ref.watch) ?? false ? context.colors.warning : null,
                        dot: c.dot?.call(ref.watch) ?? false,
                        onTap: () => c.open(context),
                      ),
                    ),
                  ),
            ],
          ),
      ],
    );
  }
}
