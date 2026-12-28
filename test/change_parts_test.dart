import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/ui/booking/change_parts.dart';

Widget _box(String name) => SizedBox(key: ValueKey(name), width: 60, height: 30, child: Text(name));

Future<void> _show(WidgetTester tester, List<String> names, {bool reduced = false, double width = 300}) =>
    tester.pumpWidget(MaterialApp(
      theme: rucTheme(Brightness.light),
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: WrapChanges(children: [for (final n in names) _box(n)])),
          ),
        ),
      ),
    ));

void main() {
  testWidgets('排得下几块与普通的 Wrap 一样：最后一块不多占一份间距', (tester) async {
    // 三块 60 加两道间距，正好一行。
    await _show(tester, ['a', 'b', 'c'], width: 180 + Gap.s * 2);
    expect(tester.getTopLeft(find.text('b')).dx, 60 + Gap.s);
    expect(tester.getTopLeft(find.text('c')).dy, 0);
    await _show(tester, ['a', 'b', 'c'], width: 180 + Gap.s * 2 - 1);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('c')), const Offset(0, 30 + Gap.s));
  });

  testWidgets('去掉一块：后面的滑过来，途中旧的还在；半路回来从半路接上', (tester) async {
    await _show(tester, ['a', 'b', 'c']);
    final before = tester.getTopLeft(find.text('c')).dx;
    await _show(tester, ['a', 'c']);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('b'), findsOneWidget);
    final half = tester.getTopLeft(find.text('c')).dx;
    expect(half, allOf(lessThan(before), greaterThan(60 + Gap.s)));

    await _show(tester, ['a', 'b', 'c']);
    expect(tester.getTopLeft(find.text('c')).dx, closeTo(half, 1));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('c')).dx, before);

    await _show(tester, ['a', 'c']);
    await tester.pumpAndSettle();
    expect(find.text('b'), findsNothing);
    expect(tester.getTopLeft(find.text('c')).dx, 60 + Gap.s);
  });

  testWidgets('减少动态效果时直接增减', (tester) async {
    await _show(tester, ['a', 'b'], reduced: true);
    await _show(tester, ['b', 'c'], reduced: true);
    expect(find.text('a'), findsNothing);
    expect(tester.getTopLeft(find.text('b')).dx, 0);
    expect(tester.getTopLeft(find.text('c')).dx, 60 + Gap.s);
  });

  test('重复表的行：删掉哪一行、撤销插回哪里，其余的编号不变', () {
    Map<String, Object?> row(String v) => {'k': v};
    final three = [row('1'), row('2'), row('3')];
    final ids = RowIds(3);
    ids.update(three, [row('1'), row('3')]);
    expect([ids[0], ids[1]], [0, 2]);
    ids.update([row('1'), row('3')], three);
    expect([ids[0], ids[1], ids[2]], [0, 3, 2]);
    expect(ids.indexOf(1), -1);
    // 几行一模一样，认不出删的是哪一行，以点的那一行为准。
    final same = [row(''), row(''), row('')];
    ids.update(same, same.take(2).toList(), removed: 1);
    expect([ids[0], ids[1]], [0, 2]);
  });
}
