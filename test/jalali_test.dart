import 'package:flutter_test/flutter_test.dart';
import 'package:gymmane/l10n/jalali.dart';
import 'package:gymmane/l10n/l10n.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  test('converts Gregorian dates to the Solar Hijri calendar', () {
    final cases = {
      DateTime(2026, 12, 7): (1405, 9, 16),
      DateTime(2025, 3, 21): (1404, 1, 1),
      DateTime(2025, 3, 20): (1403, 12, 30),
      DateTime(2024, 3, 20): (1403, 1, 1),
      DateTime(2024, 3, 19): (1402, 12, 29),
      DateTime(1979, 2, 11): (1357, 11, 22),
      DateTime(2024, 12, 31): (1403, 10, 11),
      DateTime(2000, 1, 1): (1378, 10, 11),
      DateTime(1950, 1, 1): (1328, 10, 11),
      DateTime(2027, 3, 21): (1406, 1, 1),
      DateTime(2028, 3, 20): (1407, 1, 1),
      DateTime(2100, 12, 31): (1479, 10, 10),
    };
    cases.forEach((gregorian, expected) {
      final jalali = toJalali(gregorian);
      expect(
        (jalali.year, jalali.month, jalali.day),
        expected,
        reason: '$gregorian',
      );
    });
  });

  test('names the twelve months', () {
    expect(jalaliMonths, hasLength(12));
    expect(toJalali(DateTime(2026, 12, 7)).monthName, 'آذر');
    expect(toJalali(DateTime(2026, 3, 21)).monthName, 'فروردین');
  });

  test('Persian dates are formatted in the Solar Hijri calendar', () async {
    await initializeDateFormatting('fa');
    setAppLanguage('fa');
    expect(t.shortDate(DateTime(2026, 12, 7)), '۱۶ آذر');
    expect(t.shortDateYear(DateTime(2026, 12, 7)), '۱۶ آذر ۱۴۰۵');
    expect(t.monthYear(DateTime(2026, 12, 7)), 'آذر ۱۴۰۵');
    setAppLanguage('en');
    expect(t.shortDateYear(DateTime(2026, 12, 7)), 'Dec 7, 2026');
  });
}
