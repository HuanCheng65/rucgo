import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/tile_grid.dart';

/// 「今天」页磁贴网格的三条规则：重叠判断、推开、往上补齐。
void main() {
  const schedule = GridRect('schedule', 0, 0, 4, 3);
  const reserve = GridRect('reserve', 0, 3, 4, 1);
  const balance = GridRect('balance', 0, 4, 2, 2);
  const power = GridRect('power', 2, 4, 2, 2);
  const notices = GridRect('notices', 0, 6, 4, 2);
  const start = [schedule, reserve, balance, power, notices];

  Map<String, String> at(List<GridRect> l) =>
      {for (final r in l) r.key: '${r.x},${r.y} ${r.w}x${r.h}'};

  test('相邻不算重叠，跨进一格才算', () {
    expect(schedule.overlaps(reserve), isFalse);
    expect(schedule.overlaps(reserve.copyWith(y: 2)), isTrue);
    expect(balance.overlaps(power), isFalse);
  });

  test('往上补齐：中间空出来的行会被补上', () {
    final gappy = [schedule, reserve.copyWith(y: 5), balance.copyWith(y: 9)];
    expect(at(compact(gappy)), {
      'schedule': '0,0 4x3',
      'reserve': '0,3 4x1',
      'balance': '0,4 2x2',
    });
  });

  test('挪到最上面：压到的往下推，再整体补齐', () {
    final moved = place(start, 'balance', balance.copyWith(x: 0, y: 0));
    expect(at(moved), {
      'balance': '0,0 2x2',
      'schedule': '0,2 4x3',
      // 往上补不能穿过别的磁贴：电量补到课表下面，补不进余额右边的空当。
      'power': '2,5 2x2',
      // 满宽的预约放不进电量左边，落到它下面。
      'reserve': '0,7 4x1',
      'notices': '0,8 4x2',
    });
  });

  test('对调：两块换位置，不留空当', () {
    final swapped = swap(start, 'power', 'balance');
    expect(at(swapped)['power'], '0,4 2x2');
    expect(at(swapped)['balance'], '2,4 2x2');
    expect(at(swapped)['notices'], '0,6 4x2');
  });

  test('找空位：从给定的行起，先填上旁边的洞', () {
    // 余额走了，电量左边空出两格。
    final holed = [schedule, reserve, power, notices];
    expect(firstFit(holed, 'x', 2, 2, fromY: 4), const GridRect('x', 0, 4, 2, 2));
    // 放不下就往下找，直到最下面。
    expect(firstFit(holed, 'x', 4, 1, fromY: 4), const GridRect('x', 0, 8, 4, 1));
  });

  test('变小：下面的跟着补上来', () {
    final smaller = place(start, 'schedule', schedule.copyWith(w: 2, h: 1));
    expect(at(smaller)['reserve'], '0,1 4x1');
    expect(at(smaller)['notices'], '0,4 4x2');
  });

  test('变大：压到的被推下去，一个都不重叠', () {
    final bigger = place(start, 'balance', balance.copyWith(w: 4, h: 3));
    for (final a in bigger) {
      for (final b in bigger) {
        expect(a.overlaps(b), isFalse, reason: '$a 与 $b');
      }
    }
    // 电量被推到通知下面：通知先被推下来，又压到了它。
    expect(at(bigger)['power'], '2,9 2x2');
  });

  test('越出右边会收回网格里', () {
    final moved = place(start, 'power', power.copyWith(x: 3, w: 2));
    expect(at(moved)['power']!.startsWith('2,'), isTrue);
    final wide = place(start, 'balance', balance.copyWith(w: 6));
    expect(at(wide)['balance']!.endsWith('4x2'), isTrue);
  });

  test('新加的放在最下面', () {
    final added = compact([...start, appendAt(start, 'paycode', 1, 1)]);
    expect(at(added)['paycode'], '0,8 1x1');
  });
}
