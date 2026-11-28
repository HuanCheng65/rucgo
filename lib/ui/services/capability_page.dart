import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/portal/service_app.dart';
import '../app_context.dart';
import 'capabilities.dart';
import 'service_list_page.dart';

/// 一个能力下的入口。
///
/// 现在显示的是手挑的门户条目，点进去仍是网页。等这个能力的数据打通，这一页会
/// 换成原生界面——结构不变，换的是内容。
class CapabilityPage extends StatelessWidget {
  const CapabilityPage({
    super.key,
    required this.app,
    required this.capability,
    required this.services,
  });

  final AppContext app;
  final Capability capability;
  final List<ServiceApp> services;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final entries = capability.entriesIn(services);

    return Scaffold(
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          itemCount: entries.isEmpty ? 2 : entries.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) return RucPageHeader(title: capability.label(l10n));
            if (entries.isEmpty) return RucMessage(text: l10n.capabilityEmpty);
            return RucGroupedItem(
              first: index == 1,
              last: index == entries.length,
              child: ServiceRow(app: app, service: entries[index - 1]),
            );
          },
        ),
      ),
    );
  }
}
