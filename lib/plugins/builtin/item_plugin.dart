/// 名单里的一项，自成一个插件：服务页的一个图标、一块磁贴、一类提醒、一个待办来源……
///
/// App 里凡是「有一份名单」的地方都是一个 [ListMethod]，自带的每一项各是一个 [ItemPlugin]。这样每一项
/// 都能单独查到（谁给的、还在不在）、单独代替（`replace('services.grades')`）；代替它的停了，它自己回来。
library;

import '../kernel.dart';

class ItemPlugin<A, T> extends Plugin {
  ItemPlugin(this.id, this.list, this.item, {required this.order, this.replaceableBy = Trust.builtin});

  @override
  final String id;
  final ListMethod<A, T> list;
  final T item;

  /// 在名单里排第几。
  final int order;

  @override
  final Trust replaceableBy;

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    final items = [item];
    scope.contribute(list, (_) => items, order: order);
  }
}

/// [items] 各成一个插件，编号是 [area] 加上各自的名字，照现在的先后排。[open] 说哪几项应用能代替。
List<Plugin> itemPlugins<A, T>(String area, ListMethod<A, T> list, List<T> items, {bool Function(T item)? open}) => [
  for (final (i, item) in items.indexed)
    ItemPlugin<A, T>(
      '$area${list.id(item)}',
      list,
      item,
      order: i,
      replaceableBy: (open?.call(item) ?? false) ? Trust.user : Trust.builtin,
    ),
];
