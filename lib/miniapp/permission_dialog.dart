/// 问用户要不要给迷你应用一项权限的弹窗。
library;

import 'package:flutter/material.dart';

import '../capabilities/permissions.dart';
import '../design/dialogs.dart';
import '../design/tokens.dart';
import 'builder/app_look.dart' show MiniAppIcon;
import 'permissions.dart';

/// 按钮一样重，不替用户偏向哪一个；点外面不关，要选一个（按返回当作没选，下次再问）。
Future<PermissionAnswer?> showPermissionDialog(BuildContext context, PermissionQuestion question) {
  final PermissionQuestion(:app, :need, :purpose, :timing, :background) = question;
  final action = permissionAction(need);
  return showRucQuestion(
    context,
    leading: MiniAppIcon(id: app.id, icon: app.iconName, size: 48),
    title: '允许「${app.name}」${background ? '在后台' : ''}$action',
    content: PermissionFacts(
      facts: [
        if (purpose != null) ('用途', purpose),
        if (background && timing != null) ('时机', timing),
        if (!background && need.permission == AppPermission.ai) ('费用', '计入你的模型账户'),
        if (!background) if (permissionRange(need) case final range?) ('范围', range),
        if (!background) if (permissionNetwork(app, need.permission) case final network?) ('联网', network),
      ],
    ),
    vertical: need.permission.levels,
    actions: background
        ? const [
            RucDialogAction('始终允许', PermissionAnswer.always),
            RucDialogAction('仅使用时允许', PermissionAnswer.inUseOnly),
          ]
        : need.permission.levels
        ? const [
            RucDialogAction('使用时允许', PermissionAnswer.inUseOnly),
            RucDialogAction('允许一次', PermissionAnswer.once),
            RucDialogAction('不允许', PermissionAnswer.deny),
          ]
        : const [
            RucDialogAction('不允许', PermissionAnswer.deny),
            RucDialogAction('允许', PermissionAnswer.allow),
          ],
  );
}

/// 「用途 整理取件码」这样几行。
class PermissionFacts extends StatelessWidget {
  const PermissionFacts({super.key, required this.facts, this.spacing = Gap.xs + 2});

  final List<(String, String)> facts;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: spacing,
      children: [
        for (final (label, text) in facts)
          MergeSemantics(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: Gap.m,
              children: [
                Text(label, style: t.body.copyWith(color: context.colors.textSecondary)),
                Expanded(child: Text(text, style: t.body)),
              ],
            ),
          ),
      ],
    );
  }
}
