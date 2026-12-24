/// Remi Ally 在可开关插件名单里的一份：怎么装、入口与设置页在哪。
library;

import '../../../l10n/l10n.dart';
import '../../../ui/assistant/ally/ally_page.dart';
import '../../../ui/assistant/usage_page.dart' show UsageSource;
import '../../optional.dart';
import 'one_chat_plugin.dart';

const oneChatOptional = OptionalPlugin(
  id: OneChatPlugin.pluginId,
  create: OneChatPlugin.new,
  settings: OptionalSettings(
    title: _title,
    entry: AllyEntry(),
    page: AllyPage.new,
    rows: _rows,
    usage: (sources: {UsageSource.briefing, UsageSource.changes}, row: _level),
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
