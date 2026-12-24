/// Remi Ally 在可开关插件名单里的一份：怎么装、入口与设置页在哪。
library;

import '../../../l10n/l10n.dart';
import 'ui/ally_page.dart';
import '../../optional.dart';
import 'ally_plugin.dart';

const allyOptional = OptionalPlugin(
  id: AllyPlugin.pluginId,
  create: AllyPlugin.new,
  settings: OptionalSettings(
    title: _title,
    entry: AllyEntry(),
    page: AllyPage.new,
    rows: _rows,
    usageRow: _level,
  ),
);

String _title(L10n l10n) => l10n.oneChatTitle;

String _level(L10n l10n) => l10n.allyLevel;

List<String> _rows(L10n l10n) => [
  l10n.allyLevel,
  l10n.allyNotices,
  l10n.allyInterests,
  l10n.allyQuiet,
  l10n.allyOff,
];
