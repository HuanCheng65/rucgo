/// 后台办理前比对授权范围：只由代码比，不调核对模型。比的是查询结果里的真实数据
/// （哪栋楼、哪一天、哪一段），不是一句话。
library;

import 'package:flutter/foundation.dart';

import '../../systems/reserve/reserve.dart' show ReserveApproval, ReserveSlot;
import '../tools/format.dart';
import '../views.dart' show SpacePlatform;
import 'task.dart';

/// 查到的一处空着的空间（一处一天）。
@immutable
class SpaceCandidate {
  const SpaceCandidate({
    required this.ref,
    required this.place,
    required this.building,
    required this.date,
    required this.free,
    required this.platform,
    this.category,
    this.approval,
  });

  /// space_search 给的 sp_ 编号（在这次检查的编号表里）。
  final String ref;

  /// 「明德楼 · 305」。
  final String place;

  /// 所在的楼或成长空间名（「明德楼」「立德公寓」）。
  final String building;
  final DateTime date;
  final List<(Duration, Duration)> free;
  final SpacePlatform platform;

  /// 成长空间的类别；空间预约为空。
  final String? category;

  /// 成长空间约下后怎样才算数；空间预约与没取到规则的为空。
  final ReserveApproval? approval;

  /// 认同一个候选：哪一处、哪一天、哪几段空着。
  String get key => 'space:$place:${ymd(date)}:${[for (final (a, b) in free) '${clockOf(a)}-${clockOf(b)}'].join(',')}';
}

/// 比对的结果。
sealed class ScopeMatch {
  const ScopeMatch();
}

/// 在授权范围内：约 [from]–[to]。
class InScope extends ScopeMatch {
  const InScope(this.from, this.to);

  final Duration from;
  final Duration to;
}

/// 时间对得上、别的超出了授权：不办，做成待确认卡。[field] 是超出的那一项，[reason]
/// 写给用户看（过程行「超出授权：……」）。
class OutOfScope extends ScopeMatch {
  const OutOfScope({required this.field, required this.reason, required this.from, required this.to});

  final String field;
  final String reason;
  final Duration from;
  final Duration to;
}

/// 与这个任务无关（日子不在范围里、没有够长的一段）：不说。
class NotRelevant extends ScopeMatch {
  const NotRelevant();
}

/// 成长空间的候选没取到预约规则，认不出是审批制还是备案制：这一次不比，按检查失败记，
/// 下次再看（审批制的不在默认范围里，不能当作备案制约下）。
class ApprovalUnknown implements Exception {
  const ApprovalUnknown(this.place);

  final String place;

  @override
  String toString() => '没取到 $place 的预约规则，认不出是审批制还是备案制';
}

/// 一处空着的空间与预约的授权范围比。日子与时段先比：不在范围里的日子、凑不出一段
/// 够长的，与任务无关；平台、成长空间的类别不对的也无关（换一类空间不是同一件事）。
/// 审批制的类别没写进授权就不约。对得上的再比楼，楼不在范围里就是超出授权。
ScopeMatch matchBooking(BookScope scope, SpaceCandidate c) {
  if (!scope.dates.any((d) => d.year == c.date.year && d.month == c.date.month && d.day == c.date.day)) {
    return const NotRelevant();
  }
  final need = Duration(minutes: scope.minutes);
  (Duration, Duration)? slot;
  for (final (a, b) in c.free) {
    final start = a > scope.from ? a : scope.from;
    final end = start + need;
    if (end <= b && end <= scope.to) {
      slot = (start, end);
      break;
    }
  }
  if (slot == null) return const NotRelevant();
  if (scope.platform case final p? when p != c.platform) return const NotRelevant();
  if (c.platform == SpacePlatform.community) {
    final listed = c.category != null && scope.categories.contains(c.category);
    if (scope.categories.isNotEmpty && !listed) return const NotRelevant();
    switch (c.approval) {
      case null:
        throw ApprovalUnknown(c.place);
      case ReserveApproval.approval when !listed:
        return const NotRelevant();
      case _:
        break;
    }
  }
  if (!scope.places.any((p) => c.building.contains(p) || c.place.contains(p))) {
    return OutOfScope(
      field: '地点',
      reason: '任务限定${scope.places.join('、')}，该空间位于${c.building}',
      from: slot.$1,
      to: slot.$2,
    );
  }
  return InScope(slot.$1, slot.$2);
}

/// 一个能报名的活动。
@immutable
class ActivityCandidate {
  const ActivityCandidate({required this.ref, required this.name, required this.begin, this.kindName});

  final String ref;
  final String name;
  final DateTime begin;
  final String? kindName;

  String get key => 'activity:$name:${ymd(begin)}';
}

/// 活动与报名的授权范围比：名称要含关键字；给了类别的还要类别对得上，类别不同是超出授权。
ScopeMatch matchJoin(JoinScope scope, ActivityCandidate c) {
  if (!c.name.contains(scope.keyword)) return const NotRelevant();
  if (scope.kindName case final String kind when c.kindName != kind) {
    return OutOfScope(field: '类别', reason: '任务限定$kind类活动，该活动属于${c.kindName ?? '其他类别'}', from: Duration.zero, to: Duration.zero);
  }
  return const InScope(Duration.zero, Duration.zero);
}

/// 成长空间按整格约：在 [free]（候选的空闲时段，已避开课）里、授权的时间窗内，挑最早的
/// 一串相连可约的格子，合起来够 [BookScope.minutes]、不超过 [slotLimit] 格。凑不出为空。
(Duration, Duration)? alignCommunity(
  BookScope scope,
  List<ReserveSlot> slots,
  List<(Duration, Duration)> free, {
  int? slotLimit,
}) {
  final need = Duration(minutes: scope.minutes);
  final usable = [
    for (final s in slots)
      if (s.bookable && s.from >= scope.from && s.to <= scope.to && free.any((w) => w.$1 <= s.from && s.to <= w.$2)) s,
  ]..sort((a, b) => a.from.compareTo(b.from));
  for (var i = 0; i < usable.length; i++) {
    var end = usable[i].to;
    var count = 1;
    for (var j = i + 1; end - usable[i].from < need && j < usable.length && usable[j].from == end; j++) {
      end = usable[j].to;
      count++;
    }
    if (end - usable[i].from >= need && (slotLimit == null || count <= slotLimit)) return (usable[i].from, end);
  }
  return null;
}
