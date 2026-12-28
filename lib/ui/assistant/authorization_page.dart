import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/authorization.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/authorization.dart';
import '../async_view.dart';
import '../settings/plugin_settings.dart';
import '../settings/settings_widgets.dart';
import 'assistant_labels.dart';

/// 「办理方式」在设置里的入口与搜索项。
const authorizationSettings = PluginSettingsPage(id: 'mode', title: _title, value: _value, page: AuthorizationPage.new, rows: _rows);

String _title(L10n l10n) => l10n.authModeGroup;

String? _value(L10n l10n, Watch watch) => switch (watch(authSettingsProvider)) {
  AsyncData(:final value) => authModeName(l10n, value.mode),
  _ => null,
};

List<String> _rows(L10n l10n, Watch watch) => switch (watch(authSettingsProvider).value?.mode) {
  null => const [],
  final mode => [
    for (final m in AuthMode.values) authModeName(l10n, m),
    if (mode == AuthMode.auto) l10n.authCheckModel,
  ],
};

/// 「办理方式」：四档，自动模式下的核对模型，始终允许的列表，底部一行不办理的事。
/// 由管授权的插件放进 Remi 设置的「授权」一组（见 [authorizationSettings]）。改了就存。
class AuthorizationPage extends ConsumerWidget {
  const AuthorizationPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final settings = ref.watch(authSettingsProvider);
    return Scaffold(
      body: RucPage(
        title: l10n.authModeGroup,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: settings,
            onRetry: () => ref.invalidate(authSettingsProvider),
            data: (s) {
              final notifier = ref.read(authSettingsProvider.notifier);
              final groups = _ruleGroups(s.rules);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsGroup(
                    first: true,
                    children: [
                      for (final mode in AuthMode.values)
                        SettingsChoiceTile(
                          title: authModeName(l10n, mode),
                          subtitle: _modeNote(l10n, mode),
                          selected: s.mode == mode,
                          onTap: () => notifier.setMode(mode),
                        ),
                    ],
                  ),
                  RucExpand(
                    open: s.mode == AuthMode.auto,
                    builder: (_) => SettingsGroup(
                      label: l10n.authAutoGroup,
                      children: [
                        SettingsTile(
                          title: l10n.authCheckModel,
                          subtitle: l10n.authCheckModelNote,
                          value: s.checkModel ?? l10n.authCheckModelSame,
                          onTap: () => _pickModel(context, ref, s.checkModel),
                        ),
                      ],
                    ),
                  ),
                  RucExpand(
                    open: s.mode != AuthMode.all,
                    builder: (_) => SettingsGroup(
                      label: l10n.authAlwaysGroup,
                      footer: l10n.authAlwaysNote,
                      children: [
                        // 移除的一行收起，撤销再从原处展开。
                        RucColumnChanges(
                          children: [
                            for (final g in groups)
                              SettingsTile(
                                key: ValueKey((g.action, g.subject)),
                                title: g.title(l10n),
                                subtitle: [
                                  if (g.places.isNotEmpty) g.places.join(l10n.listSeparator),
                                  l10n.authAddedOn(g.added),
                                ].join(' · '),
                                trailing: _RemoveButton(
                                  onPressed: () => _remove(
                                    context,
                                    () => notifier.removeRules(g.rules),
                                    undo: () => notifier.restoreRules(g.rules),
                                  ),
                                ),
                              ),
                            for (final d in s.declarations)
                              SettingsTile(
                                key: ValueKey(d.matterId),
                                title: l10n.authDeclarationRule(d.matter),
                                subtitle: l10n.authConfirmedOn(d.added),
                                trailing: _RemoveButton(
                                  onPressed: () => _remove(
                                    context,
                                    () => notifier.removeDeclaration(d.matterId),
                                    undo: () => notifier.declare(d),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset + Gap.xs, 0),
                    child: Text(l10n.authNever, style: t.rowMeta.copyWith(color: c.textTertiary)),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// 点了就移除，提示条上能撤销。
  static Future<void> _remove(BuildContext context, Future<void> Function() remove,
      {required Future<void> Function() undo}) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await remove();
    if (!messenger.mounted) return;
    messenger.showRucSnackBar(
      l10n.authRemoved,
      replace: true,
      action: SnackBarAction(label: l10n.actionUndo, onPressed: undo),
    );
  }

  static String _modeNote(L10n l10n, AuthMode mode) => switch (mode) {
        AuthMode.ask => l10n.authModeAskNote,
        AuthMode.reversible => l10n.authModeReversibleNote,
        AuthMode.auto => l10n.authModeAutoNote,
        AuthMode.all => l10n.authModeAllNote,
      };

  Future<void> _pickModel(BuildContext context, WidgetRef ref, String? current) async {
    final picked = await showRucSheet<_ModelChoice>(
      context: context,
      builder: (_) => _CheckModelSheet(current: current),
    );
    if (picked == null) return;
    await ref.read(authSettingsProvider.notifier).setCheckModel(picked.model);
  }
}

/// 设置页上的一行：同一类操作（预约研讨室）的几处合成一行，移除时一起移除。
class _RuleGroup {
  _RuleGroup(this.action, this.subject);

  final AllowAction action;
  final String subject;
  final rules = <AllowRule>[];

  List<String> get places => [for (final r in rules) ?r.scope.place];

  DateTime get added => rules.map((r) => r.added).reduce((a, b) => a.isAfter(b) ? a : b);

  String title(L10n l10n) => switch (action) {
        AllowAction.book => l10n.authRuleBook(subject),
        AllowAction.submit => l10n.authRuleSubmit(subject),
        AllowAction.joinActivity => l10n.authRuleJoin(subject),
      };
}

List<_RuleGroup> _ruleGroups(List<AllowRule> rules) {
  final groups = <(AllowAction, String), _RuleGroup>{};
  for (final r in rules) {
    groups.putIfAbsent((r.scope.action, r.scope.subject), () => _RuleGroup(r.scope.action, r.scope.subject)).rules.add(r);
  }
  return groups.values.toList();
}

/// 行尾 `brand` 色的「移除」，点了就移除，不再确认：移除以后只是再遇到时要确认一次，提示条上
/// 还能撤销。
class _RemoveButton extends StatelessWidget {
  const _RemoveButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => RucTextButton(
        label: L10n.of(context).authRemove,
        onPressed: onPressed,
      );
}

/// 选核对模型的结果；[model] 为空是与助手相同。
class _ModelChoice {
  const _ModelChoice(this.model);

  final String? model;
}

/// 选核对模型：第一项「与助手相同」，下面是助手那家服务的模型清单（与选助手模型是同
/// 一份）。取不到清单时只有第一项，并写明原因。
class _CheckModelSheet extends ConsumerStatefulWidget {
  const _CheckModelSheet({required this.current});

  final String? current;

  @override
  ConsumerState<_CheckModelSheet> createState() => _CheckModelSheetState();
}

class _CheckModelSheetState extends ConsumerState<_CheckModelSheet> {
  late final Future<List<String>> _models =
      ref.read(assistantConfigProvider.future).then((config) => ref.read(modelListProvider)(config.llm));

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    return FutureBuilder<List<String>>(
      future: _models,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final options = <_ModelChoice>[const _ModelChoice(null), for (final m in snapshot.data ?? const <String>[]) _ModelChoice(m)];
        return RucSheetFrame(
          title: l10n.authCheckModel,
          // 清单取到以后原地淡换，面板的上沿滑上去。
          body: RucSwitcher(
            child: loading
                ? ListView(
                    key: const ValueKey('loading'),
                    primary: false,
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.xs),
                    children: [RucMessage.loading()],
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.xs),
                    itemCount: options.length + (snapshot.hasError ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == options.length) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(Gap.s, Gap.m, Gap.s, 0),
                          child: Text(l10n.assistantModelListFailed(replyFailure(l10n, snapshot.error!)), style: t.rowMeta),
                        );
                      }
                      final option = options[i];
                      return RucSheetGroupItem(
                        first: i == 0,
                        last: i == options.length - 1,
                        child: RucSheetOption(
                          label: option.model ?? l10n.authCheckModelSame,
                          selected: option.model == widget.current,
                          onTap: () => Navigator.of(context).pop(option),
                        ),
                      );
                    },
                  ),
          ),
        );
      },
    );
  }
}

/// 办理方式在界面上的名字。
String authModeName(L10n l10n, AuthMode mode) => switch (mode) {
      AuthMode.ask => l10n.authModeAsk,
      AuthMode.reversible => l10n.authModeReversible,
      AuthMode.auto => l10n.authModeAuto,
      AuthMode.all => l10n.authModeAll,
    };
