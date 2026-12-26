import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/background/worker.dart' show untilMorning;

void main() {
  test('夜里推到 6 点，白天不推', () {
    expect(untilMorning(DateTime(2026, 12, 26, 0, 5)), const Duration(hours: 5, minutes: 55));
    expect(untilMorning(DateTime(2026, 12, 26, 5, 59)), const Duration(minutes: 1));
    expect(untilMorning(DateTime(2026, 12, 26, 6)), isNull);
    expect(untilMorning(DateTime(2026, 12, 26, 23, 59)), isNull);
  });
}
