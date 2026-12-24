/// 两边没送到的消息都先存在这里（[ChildMail]），送到了删掉；App 中途被关掉的，下次接着送。
library;

import 'dart:async';

import '../../../state/child_mail.dart';

/// 存了这么久还在的，才当作没人在送：前台与后台可能同时开着，另一边也许正送着。
const _abandoned = Duration(minutes: 3);

/// 隔了这么久还没送到的不再送。
const _stale = Duration(days: 3);

class Mailbox {
  Mailbox(this._mail, this._now);

  final ChildMail _mail;
  final DateTime Function() _now;
  static var _count = 0;

  /// 这边正在送的。
  final _mine = <String>{};
  Timer? _later;

  /// 存下一条，返回它的编号。存不进去的照样送。
  Future<String> keep(Map<String, Object?> letter) async {
    final now = _now();
    final id = '${now.microsecondsSinceEpoch}-${_count++}-${DateTime.now().microsecondsSinceEpoch % 1000000}';
    _mine.add(id);
    try {
      await _mail.put(id, {...letter, 'kept': now.toIso8601String()});
    } on Object catch (error, stack) {
      Zone.current.handleUncaughtError(error, stack);
    }
    return id;
  }

  /// 送到了。
  void settle(String id) {
    if (_mine.remove(id)) unawaited(_mail.remove(id));
  }

  /// 把以前没送到的交给 [send]。刚存的过一会儿再看。
  Future<void> resume(void Function(String id, Map<String, dynamic> letter) send) async {
    final now = _now();
    var young = false;
    for (final (:id, :letter) in await _mail.all()) {
      if (_mine.contains(id)) continue;
      final age = now.difference(DateTime.parse(letter['kept'] as String));
      if (age < _abandoned && !age.isNegative) {
        young = true;
        continue;
      }
      // 先拿走再存成自己的：两边同时来取，只有一边拿得到。
      if (!await _mail.remove(id) || age > _stale) continue;
      send(await keep({...letter}..remove('kept')), letter);
    }
    if (young) {
      _later ??= Timer(_abandoned, () {
        _later = null;
        unawaited(resume(send));
      });
    }
  }

  void dispose() => _later?.cancel();
}
