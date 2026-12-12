/// 迷你应用 Text 的 time：显示一个时刻，由界面自己按分钟走（页面和磁贴里都是），应用不用为
/// 「还有 2 天」「3 分钟前」重算。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

/// [at] 按 [format] 写成此刻（[now]）看的样子。[past] 是 countdown 过了之后的说法。
String miniTimeText(DateTime at, DateTime now, String? format, {String? past}) {
  String two(int n) => n.toString().padLeft(2, '0');
  String clock(DateTime d) => '${two(d.hour)}:${two(d.minute)}';
  String date(DateTime d) => '${d.month}月${d.day}日';
  final days = DateTime(at.year, at.month, at.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  final diff = at.difference(now);
  switch (format) {
    case 'time':
      return clock(at);
    case 'date':
      return date(at);
    case 'relative':
      if (diff.isNegative) {
        final ago = -diff.inMinutes;
        if (ago < 1) return '刚刚';
        if (ago < 60) return '$ago 分钟前';
        if (days == 0) return '${-diff.inHours} 小时前';
        if (days == -1) return '昨天 ${clock(at)}';
        return at.year == now.year ? date(at) : '${at.year}年${date(at)}';
      }
      if (diff.inMinutes < 1) return '马上';
      if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟后';
      if (days == 0) return '${diff.inHours} 小时后';
      if (days == 1) return '明天 ${clock(at)}';
      if (days == 2) return '后天 ${clock(at)}';
      return '${at.year == now.year ? date(at) : '${at.year}年${date(at)}'} ${clock(at)}';
    default: // countdown
      if (!diff.isNegative && diff.inMinutes < 1) return '不到 1 分钟';
      if (diff.isNegative) return past ?? '已过';
      if (days >= 1) return '还有 $days 天';
      if (diff.inHours >= 1) return '还有 ${diff.inHours} 小时';
      return '还有 ${diff.inMinutes} 分钟';
  }
}

/// 读应用交来的时刻：ISO 文字或毫秒数。读不出为空。
DateTime? miniTime(Object? v) => switch (v) {
      final String s => DateTime.tryParse(s)?.toLocal(),
      final num n => DateTime.fromMillisecondsSinceEpoch(n.toInt()),
      _ => null,
    };

/// 按分钟自己重画的时刻文字。
class MiniTimeText extends StatefulWidget {
  const MiniTimeText({
    super.key,
    required this.at,
    this.format,
    this.past,
    required this.builder,
    this.now = DateTime.now,
  });

  final DateTime at;
  final String? format;
  final String? past;
  final Widget Function(String text) builder;
  final DateTime Function() now;

  @override
  State<MiniTimeText> createState() => _MiniTimeTextState();
}

class _MiniTimeTextState extends State<MiniTimeText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  /// 排到下一个整分钟；time、date 写的是固定的样子，不用走。
  void _schedule() {
    if (widget.format == 'time' || widget.format == 'date') return;
    final now = widget.now();
    final next = DateTime(now.year, now.month, now.day, now.hour, now.minute + 1);
    _timer = Timer(next.difference(now), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  void didUpdateWidget(MiniTimeText old) {
    super.didUpdateWidget(old);
    if (old.format != widget.format) {
      _timer?.cancel();
      _schedule();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(miniTimeText(widget.at, widget.now(), widget.format, past: widget.past));
}
