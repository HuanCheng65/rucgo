/// Remi Ally 关注哪些单位的通知。订阅的就是资讯订阅那一份，这里按单位合起来，再按用户的学院与
/// 培养层次推荐几个。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../systems/news/news.dart';
import '../../../systems/news/site_catalog.dart';
import '../../../systems/portal/identity.dart';
import '../../../state/identity.dart';
import '../../../state/news.dart';

/// 选的时候的一行：一个单位的全部栏目，或一个公众号、一个门户栏目。
@immutable
class NoticeUnit {
  const NoticeUnit({required this.name, required this.sources});

  final String name;
  final List<NewsSource> sources;

  /// 订了其中任何一个栏目就算关注着。
  bool subscribedIn(Set<String> keys) => sources.any((s) => keys.contains(s.key));
}

typedef NoticeUnits = ({
  /// 按人推荐的，排在最前。
  List<NoticeUnit> suggested,

  /// 其中预先勾上的。
  Set<String> preset,
  List<NoticeUnit> others,
});

/// 不管哪个学院都用得上的单位，写的是来源目录里的名字。
const _everyone = ['学生工作部', '校团委'];
const _optional = ['学生资助管理中心', '国际交流合作部'];

final noticeUnitsProvider = FutureProvider<NoticeUnits>((ref) async {
  final catalog = await ref.watch(siteCatalogProvider.future);
  Identity? who;
  try {
    who = (await ref.watch(accountProvider.future)).current;
  } on Object {
    // 身份没取到就不按人推荐，照样能选。
  }
  return suggestUnits(catalog, college: who?.orgName, level: who?.level);
}, name: 'noticeUnits');

NoticeUnits suggestUnits(SiteCatalog catalog, {String? college, StudyLevel? level}) {
  final byName = <String, List<NewsSource>>{};
  for (final c in catalog.channels) {
    (byName[c.unitName] ??= []).add(c.source);
  }
  final units = {for (final e in byName.entries) e.key: NoticeUnit(name: e.key, sources: e.value)};
  final preset = {
    if (units.containsKey(college)) college!,
    ...switch (level) {
      StudyLevel.undergraduate => const ['本科生院', ..._everyone],
      StudyLevel.graduate => const ['研究生院', ..._everyone],
      _ => const <String>[],
    },
  }..removeWhere((n) => !units.containsKey(n));
  final suggested = {...preset, if (preset.isNotEmpty) ..._optional}..removeWhere((n) => !units.containsKey(n));
  return (
    suggested: [for (final n in suggested) units[n]!],
    preset: preset,
    others: [for (final u in units.values) if (!suggested.contains(u.name)) u],
  );
}
