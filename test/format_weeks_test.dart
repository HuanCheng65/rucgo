import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/ui/format.dart';

void main() {
  group('周次', () {
    test('中文：几段之间用顿号，数字与「周」之间空一格', () {
      final l10n = lookupL10n(const Locale('zh'));
      expect(formatWeeks(l10n, '1-16'), '1-16 周');
      expect(formatWeeks(l10n, '1-4,6-16'), '1-4、6-16 周');
      expect(formatWeeks(l10n, '3'), '3 周');
      expect(formatWeeks(l10n, '1-2,4,6-8'), '1-2、4、6-8 周');
    });

    test('英文：逗号后空一格', () {
      final l10n = lookupL10n(const Locale('en'));
      expect(formatWeeks(l10n, '1-16'), 'Weeks 1-16');
      expect(formatWeeks(l10n, '1-4,6-16'), 'Weeks 1-4, 6-16');
    });
  });
}
