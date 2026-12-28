import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../background/refresh_log.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'settings_widgets.dart';

/// 调试用：后台最近几十次运行，各在什么时候、做了什么、结果如何。
class BackgroundRunsPage extends StatefulWidget {
  const BackgroundRunsPage({super.key, this.log});

  final BackgroundLog? log;

  @override
  State<BackgroundRunsPage> createState() => _BackgroundRunsPageState();
}

class _BackgroundRunsPageState extends State<BackgroundRunsPage> {
  late final _runs = (widget.log ?? backgroundLog).recent();

  static const _jobs = {'refresh': '取数据', 'due': '到点的事', 'exact': '准时的事', 'network': '等网络'};

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: FutureBuilder(
        future: _runs,
        builder: (context, snapshot) => RucPage(
          title: l10n.debugBackgroundTitle,
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            RucSwitcher(
              child: switch (snapshot.data) {
                null => const SizedBox.shrink(),
                final runs => SettingsGroup(
                    first: true,
                    children: [
                      if (runs.isEmpty) SettingsTile(title: l10n.debugBackgroundNever),
                      for (final r in runs)
                        SettingsTile(
                          title: [_jobs[r.job] ?? r.job, ?r.what].join('：'),
                          subtitle: [
                            [
                              DateFormat('MM-dd HH:mm:ss').format(r.at),
                              r.outcome,
                              if (r.took case final took?) '${took.inSeconds} 秒',
                              if (r.inApp) '在 App 里',
                            ].join(' · '),
                            ?r.error,
                          ].join('\n'),
                        ),
                    ],
                  ),
              },
            ),
          ],
        ),
      ),
    );
  }
}
