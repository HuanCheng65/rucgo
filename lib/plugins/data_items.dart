/// 应用交回来的一串数据还原成 Dart 的：每一项带着 id，认得出是原来的哪一项，没交给应用的字段从
/// 原来那项补回来。
library;

typedef JsonItem = Map<String, Object?>;

List<JsonItem> jsonItems(Object? json) => [
  for (final x in json! as List<Object?>) (x! as Map).cast<String, Object?>(),
];

/// [items] 与它们交给应用的样子 [json]，按 id 找。两个平台的记录可能撞了号，同号的都留着。
Map<Object, List<(T, JsonItem)>> itemsById<T>(List<T> items, List<JsonItem> json) {
  final by = <Object, List<(T, JsonItem)>>{};
  for (final (i, item) in items.indexed) {
    (by[json[i]['id']!] ??= []).add((item, json[i]));
  }
  return by;
}

/// 应用交回的几项：内容没变的用回原来那个，改过的由 [build] 照原来那个补齐，没有 id 的是新加的。
List<T> changedItems<T>(
  Object? json,
  Map<Object, List<(T, JsonItem)>> before,
  T Function(JsonItem json, T? original) build,
) {
  final left = {for (final MapEntry(:key, :value) in before.entries) key: [...value]};
  return [
    for (final item in jsonItems(json))
      if (item['id'] case final Object id)
        switch (left[id]) {
          null => throw FormatException('没有 id 是 $id 的一项；新加的不要写 id'),
          // 同一项交回了两遍，后面的照第一遍那项补齐。
          final same => () {
            if (same.isEmpty) same.addAll(before[id]!);
            final i = same.indexWhere((s) => sameJson(item, s.$2));
            if (i >= 0) return same.removeAt(i).$1;
            return build(item, same.removeAt(0).$1);
          }(),
        }
      else
        build(item, null),
  ];
}

bool sameJson(Object? a, Object? b) => switch ((a, b)) {
  (final Map<Object?, Object?> a, final Map<Object?, Object?> b) => {...a.keys, ...b.keys}.every(
    (k) => sameJson(a[k], b[k]),
  ),
  (final List<Object?> a, final List<Object?> b) =>
    a.length == b.length && a.indexed.every((e) => sameJson(e.$2, b[e.$1])),
  _ => a == b,
};
