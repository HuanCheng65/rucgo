/// App 自带、用户能开关的插件（如 Beta）。
///
/// 没启用时插件没有装，设置里却要有它的入口才启用得了，所以入口写在这份名单里，不由插件放进去。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../ui/assistant/usage_page.dart' show UsageSource;
import 'kernel.dart';

/// 编号要与 [create] 出来的一致，开关存在 `PluginSwitches`。
class OptionalPlugin {
  const OptionalPlugin({required this.id, required this.create, this.byDefault = false, this.settings});

  final String id;
  final Plugin Function(Ref ref) create;
  final bool byDefault;
  final OptionalSettings? settings;
}

/// 能开关的插件在 Remi 设置里的入口，和它自己的设置页。
class OptionalSettings {
  const OptionalSettings({
    required this.title,
    required this.entry,
    required this.page,
    required this.rows,
    this.usage,
  });

  final String Function(L10n l10n) title;

  /// Remi 设置最上面的一块，没启用时也在。
  final Widget entry;

  /// 没启用时是介绍，启用后是设置。
  final Widget Function() page;

  /// 启用后 [page] 上有哪几行，设置搜索里用。
  final List<String> Function(L10n l10n) rows;

  /// 用量页上哪几项归它，与 [page] 上能改变用量的那一行。
  final ({Set<UsageSource> sources, String Function(L10n l10n) row})? usage;
}
