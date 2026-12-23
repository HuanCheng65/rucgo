/// 旧应用（api 1）用到用户没有允许的权限时，App 在它标题下面加的一条：说缺了什么，能当场允许。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../design/components.dart';
import '../design/motion.dart';
import '../design/tokens.dart';
import 'hosts.dart';
import 'permissions.dart';

class PermissionBanner extends StatelessWidget {
  const PermissionBanner({super.key, required this.lease});

  final MiniAppLease lease;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: lease.refused,
    builder: (context, refused, _) => AnimatedSize(
      duration: Motion.reduced(context) ? Duration.zero : Motion.page,
      curve: Motion.pageCurve,
      alignment: Alignment.topCenter,
      child: refused.isEmpty
          ? const SizedBox(width: double.infinity)
          : Container(
              color: context.colors.surfaceMuted,
              margin: const EdgeInsets.only(bottom: Gap.s),
              padding: const EdgeInsets.only(left: pageInset + Gap.xs, right: pageInset - Gap.s),
              child: Row(
                children: [
                  Expanded(
                    child: Text('未允许${permissionAction(refused.first)}', style: context.type.rowMeta.copyWith(color: context.colors.textPrimary)),
                  ),
                  RucTextButton(label: '允许', color: context.colors.textPrimary, onPressed: () => unawaited(lease.allow(refused.first))),
                ],
              ),
            ),
    ),
  );
}
