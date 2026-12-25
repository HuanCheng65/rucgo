/// 对话开头写一次的资料：`<context>`（身份、常用地点……）与 `<memory>`。
///
/// 这些内容很少变，每一条消息都带既费又分散模型的注意力，所以只写在对话的第一条消息里，
/// 压缩后重写一份。中途变了的，由代码与上次告诉模型的那份比对（[openingUpdates]），变化写进
/// 下一条消息的 `<updates>`。
library;

/// 资料里的一项。[label] 是告诉模型变化时的叫法，如「常用地点「实验室」」「记忆 mem_5」。
class OpeningFact {
  const OpeningFact(this.label, this.value);

  final String label;
  final String value;
}

/// 开头的一段。
class OpeningBlock {
  const OpeningBlock({required this.tag, required this.text, required this.facts, this.unknown = const {}});

  /// 标签名，一段对话里不重复。
  final String tag;

  /// 标签里的内容。可以比 [facts] 短（记忆只列前几十条）。
  final String text;

  /// 全部各项，比对用。键在这一段里不重复、不随内容变。
  final Map<String, OpeningFact> facts;

  /// 这一次没有取到的几项：键，或以冒号结尾的键的开头。没有取到不算变化。
  final Set<String> unknown;

  String get block => '<$tag>\n$text\n</$tag>';

  bool _unknown(String key) => unknown.any((u) => u == key || (u.endsWith(':') && key.startsWith(u)));
}

/// 变化多过这么多条时，直接重写一份完整的更清楚。
const maxUpdates = 20;

/// 已经告诉模型的资料。一段对话一份，重新打开的旧对话从头给一份完整的。
class ToldOpening {
  final _blocks = <String, Map<String, OpeningFact>>{};
  var _told = false;

  /// 此刻的一份，之后各说各的。
  ToldOpening copy() => ToldOpening()
    .._told = _told
    .._blocks.addAll({for (final MapEntry(:key, :value) in _blocks.entries) key: {...value}});

  /// 说过的有哪几段。
  Set<String> get tags => {..._blocks.keys};

  /// 模型自己刚改过的一项（记下一条记忆、存下一个地点），删掉的传空：它已经知道，下次比对时
  /// 不再说。之后用户又改了同一项的，照样会说。
  void own(String tag, String key, OpeningFact? fact) {
    final block = _blocks[tag];
    if (block == null) return;
    fact == null ? block.remove(key) : block[key] = fact;
  }

  /// 这一条消息要带的：头一次给完整的 [opening]，之后给变化。给过即算告诉了模型。[closed] 是
  /// 不再有的段（用户关了它）；不在 [now] 里又没关的是这一次没有取到，仍按上次说的算。
  ({List<OpeningBlock> opening, List<String> updates}) next(List<OpeningBlock> now, {Set<String> closed = const {}}) {
    final updates = _told ? _diff(now, closed) : const <String>[];
    final whole = !_told || updates.length > maxUpdates;
    _remember(now, closed);
    return whole ? (opening: now, updates: const []) : (opening: const [], updates: updates);
  }

  List<String> _diff(List<OpeningBlock> now, Set<String> closed) {
    final out = <String>[];
    for (final b in now) {
      final before = _blocks[b.tag];
      if (before == null) {
        out.add('新增 <${b.tag}>：\n${b.text}');
        continue;
      }
      for (final MapEntry(:key, :value) in b.facts.entries) {
        if (b._unknown(key)) continue;
        final old = before[key];
        if (old == null) {
          out.add('${value.label}（新增）：${value.value}');
        } else if (old.value != value.value) {
          out.add('${value.label} 改为：${value.value}');
        }
      }
      for (final MapEntry(:key, :value) in before.entries) {
        if (b.facts.containsKey(key) || b._unknown(key)) continue;
        out.add('${value.label} 已删除，不要再使用');
      }
    }
    for (final tag in _blocks.keys) {
      if (closed.contains(tag)) out.add('用户已关闭这一项，<$tag> 的内容不要再使用');
    }
    return out;
  }

  void _remember(List<OpeningBlock> now, Set<String> closed) {
    final next = {
      for (final MapEntry(:key, :value) in _blocks.entries)
        if (!closed.contains(key)) key: value,
      for (final b in now)
        b.tag: {
          ...b.facts,
          // 这次没有取到的，仍按上次说的算。
          for (final MapEntry(:key, :value) in (_blocks[b.tag] ?? const <String, OpeningFact>{}).entries)
            if (b._unknown(key)) key: value,
        },
    };
    _blocks
      ..clear()
      ..addAll(next);
    _told = true;
  }
}
