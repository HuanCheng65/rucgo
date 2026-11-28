import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/settings.dart';
import 'settings_widgets.dart';

/// 关于：图标、名称、版本，下面是「数据说明」与「开源许可」。
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final info = ref.watch(appVersionProvider).value;
    final version =
        info == null ? null : l10n.aboutVersion(info.version, info.buildNumber);

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, 0, 0),
                child: BackButton(color: c.textPrimary),
              ),
            ),
            const SizedBox(height: Gap.l),
            Center(
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.circular(Radii.card),
                child: Image.asset(_icon, width: 84, height: 84),
              ),
            ),
            const SizedBox(height: Gap.m),
            Center(child: Text(l10n.appTitle, style: t.heading)),
            const SizedBox(height: Gap.xs),
            Center(
              child: Text(version ?? '',
                  style: t.rowMeta.copyWith(color: c.textSecondary)),
            ),
            const SizedBox(height: Gap.l),
            SettingsGroup(children: [
              SettingsTile(
                title: l10n.aboutDataNotes,
                onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const DataNotesPage())),
              ),
              SettingsTile(
                title: l10n.aboutLicenses,
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: l10n.appTitle,
                  applicationVersion: version,
                  applicationIcon: Padding(
                    padding: const EdgeInsets.all(Gap.m),
                    child: ClipRSuperellipse(
                      borderRadius: BorderRadius.circular(Radii.control),
                      child: Image.asset(_icon, width: 56, height: 56),
                    ),
                  ),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  static const _icon = 'assets/icon/app.png';
}

/// 数据说明：这个 App 拿了什么、存在哪、什么时候删。
///
/// 这是让人放心交出统一身份认证登录态的那页话，所以只写做到了的事，每条都对得上
/// 代码：没有自己的服务器；本机存哪几类；退出登录清什么；什么从不落盘。
class DataNotesPage extends StatelessWidget {
  const DataNotesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final sections = [
      (l10n.dataNotesDirectTitle, l10n.dataNotesDirectBody),
      (l10n.dataNotesLocalTitle, l10n.dataNotesLocalBody),
      (l10n.dataNotesSignOutTitle, l10n.dataNotesSignOutBody),
      (l10n.dataNotesNeverTitle, l10n.dataNotesNeverBody),
    ];
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            RucPageHeader(title: l10n.aboutDataNotes),
            for (final (title, body) in sections)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, Gap.l),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: t.heading),
                    const SizedBox(height: Gap.s),
                    Text(body, style: t.body.copyWith(color: c.textSecondary)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
