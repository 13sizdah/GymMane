const List<String> jalaliMonths = [
  'فروردین',
  'اردیبهشت',
  'خرداد',
  'تیر',
  'مرداد',
  'شهریور',
  'مهر',
  'آبان',
  'آذر',
  'دی',
  'بهمن',
  'اسفند',
];

class Jalali {
  const Jalali(this.year, this.month, this.day);

  final int year;
  final int month;
  final int day;

  String get monthName => jalaliMonths[month - 1];

  @override
  String toString() => '$year/$month/$day';
}

Jalali toJalali(DateTime date) => _d2j(_g2d(date.year, date.month, date.day));

const List<int> _breaks = [
  -61, 9, 38, 199, 426, 686, 756, 818, 1111, 1181,
  1210, 1635, 2060, 2097, 2192, 2262, 2324, 2394, 2456, 3178,
];

(int leap, int march) _jalCal(int jy) {
  final gy = jy + 621;
  var leapJ = -14;
  var jp = _breaks.first;
  if (jy < jp || jy >= _breaks.last) {
    throw RangeError.range(jy, _breaks.first, _breaks.last - 1, 'jy');
  }
  var jump = 0;
  for (var i = 1; i < _breaks.length; i++) {
    final jm = _breaks[i];
    jump = jm - jp;
    if (jy < jm) break;
    leapJ = leapJ + (jump ~/ 33) * 8 + (jump % 33) ~/ 4;
    jp = jm;
  }
  var n = jy - jp;
  leapJ = leapJ + (n ~/ 33) * 8 + (n % 33 + 3) ~/ 4;
  if (jump % 33 == 4 && jump - n == 4) leapJ++;
  final leapG = gy ~/ 4 - ((gy ~/ 100 + 1) * 3) ~/ 4 - 150;
  final march = 20 + leapJ - leapG;
  if (jump - n < 6) n = n - jump + ((jump + 4) ~/ 33) * 33;
  var leap = _mod(_mod(n + 1, 33) - 1, 4);
  if (leap == -1) leap = 4;
  return (leap, march);
}

int _g2d(int gy, int gm, int gd) {
  var d = ((gy + (gm - 8) ~/ 6 + 100100) * 1461) ~/ 4 +
      (153 * ((gm + 9) % 12) + 2) ~/ 5 +
      gd -
      34840408;
  d = d - ((gy + 100100 + (gm - 8) ~/ 6) ~/ 100 * 3) ~/ 4 + 752;
  return d;
}

(int gy, int gm, int gd) _d2g(int jdn) {
  var j = 4 * jdn + 139361631;
  j = j + ((4 * jdn + 183187720) ~/ 146097 * 3) ~/ 4 * 4 - 3908;
  final i = (j % 1461) ~/ 4 * 5 + 308;
  final gd = (i % 153) ~/ 5 + 1;
  final gm = (i ~/ 153) % 12 + 1;
  final gy = j ~/ 1461 - 100100 + (8 - gm) ~/ 6;
  return (gy, gm, gd);
}

Jalali _d2j(int jdn) {
  final (gy, _, _) = _d2g(jdn);
  var jy = gy - 621;
  final (leap, march) = _jalCal(jy);
  final jdn1f = _g2d(gy, 3, march);
  var k = jdn - jdn1f;
  if (k >= 0) {
    if (k <= 185) return Jalali(jy, 1 + k ~/ 31, k % 31 + 1);
    k -= 186;
  } else {
    jy -= 1;
    k += 179;
    if (leap == 1) k += 1;
  }
  return Jalali(jy, 7 + k ~/ 30, k % 30 + 1);
}

int _mod(int a, int b) => a - (a ~/ b) * b;
