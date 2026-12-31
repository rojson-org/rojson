import 'dart:typed_data';

import 'format.dart';
import 'integers.dart';

final class DateColumn {
  DateColumn(this.format, this.offset, this.values);

  final int format;
  final String offset;
  final List<int> values;
}

int _digits(String s, int p, int n) {
  var x = 0;
  for (final end = p + n; p < end; p++) {
    final c = s.codeUnitAt(p) ^ 0x30;
    if (c > 9) {
      return -1;
    }
    x = 10 * x + c;
  }
  return x;
}

const List<int> _monthDays = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];

const int _noDate = -1000000;

int _dayOf(String s) {
  final year = _digits(s, 0, 4);
  final month = _digits(s, 5, 2);
  final day = _digits(s, 8, 2);
  if (year < 1 ||
      month < 1 ||
      month > 12 ||
      day < 1 ||
      s.codeUnitAt(4) != 0x2d ||
      s.codeUnitAt(7) != 0x2d) {
    return _noDate;
  }
  final isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
  if (day > _monthDays[month - 1] + (month == 2 && isLeap ? 1 : 0)) {
    return _noDate;
  }
  final y = month > 2 ? year : year - 1;
  final m = month > 2 ? month - 3 : month + 9;
  return 365 * y +
      y ~/ 4 -
      y ~/ 100 +
      y ~/ 400 +
      (153 * m + 2) ~/ 5 +
      day -
      719469;
}

DateColumn? parseDates(List<Object?> v) {
  final first = v[0]! as String;
  if (first.length < 10 || _dayOf(first) == _noDate) {
    return null;
  }
  final n = v.length;
  if (first.length == 10) {
    final out = newIntegers(n);
    for (var i = 0; i < n; i++) {
      final s = v[i]! as String;
      final day = s.length == 10 ? _dayOf(s) : _noDate;
      if (day == _noDate) {
        return null;
      }
      out[i] = day;
    }
    return DateColumn(0, '', out);
  }
  final separator = first.codeUnitAt(10);
  if (first.length < 19 || (separator != 0x54 && separator != 0x20)) {
    return null;
  }
  var p = 19;
  if (p < first.length && first.codeUnitAt(p) == 0x2e) {
    p++;
    while (p < first.length && (first.codeUnitAt(p) ^ 0x30) <= 9) {
      p++;
    }
  }
  final offset = first.substring(p);
  if (!isOffset(offset)) {
    return null;
  }
  final whole = 19 + offset.length;
  var places = 0;
  var omits = false;
  for (var i = 0; i < n; i++) {
    final s = v[i]! as String;
    final extra = s.length - whole - 1;
    if (extra == -1) {
      omits = true;
    } else if ((extra != 3 && extra != 6) ||
        (places != 0 && extra != places) ||
        s.codeUnitAt(19) != 0x2e) {
      return null;
    } else {
      places = extra;
    }
  }
  omits = omits && places != 0;
  final scale = powersOfTen[places].toInt();
  final out = newIntegers(n);
  for (var i = 0; i < n; i++) {
    final s = v[i]! as String;
    final hasFraction = s.length != whole;
    final day = _dayOf(s);
    final hour = _digits(s, 11, 2);
    final minute = _digits(s, 14, 2);
    final second = _digits(s, 17, 2);
    final fraction = hasFraction ? _digits(s, 20, places) : 0;
    if (day == _noDate ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59 ||
        fraction < 0 ||
        s.codeUnitAt(10) != separator ||
        s.codeUnitAt(13) != 0x3a ||
        s.codeUnitAt(16) != 0x3a ||
        !s.endsWith(offset) ||
        (omits && hasFraction && fraction == 0) ||
        (isJavaScript && places == 6 && day.abs() > 100000)) {
      return null;
    }
    out[i] =
        (86400 * day + 3600 * hour + 60 * minute + second) * scale + fraction;
  }
  final format =
      1 + places ~/ 3 + (separator == 0x20 ? 4 : 0) + (omits ? 8 : 0);
  return DateColumn(format, offset, out);
}

final class DateFormatter {
  DateFormatter(this.format, String offset)
      : _kind = format & 3,
        _omitsZero = format & 8 != 0 {
    _text[4] = _text[7] = 0x2d;
    _text[10] = format & 4 != 0 ? 0x20 : 0x54;
    _text[13] = _text[16] = 0x3a;
    _text[19] = 0x2e;
    _offset = offset;
  }

  final int format;
  final int _kind;
  final bool _omitsZero;
  final Uint8List _text = Uint8List(26);
  late final String _offset;
  int _day = _noDate;

  void _put(int p, int width, int x) {
    for (var i = p + width - 1; i >= p; i--) {
      final rest = x ~/ 10;
      _text[i] = 0x30 + x - 10 * rest;
      x = rest;
    }
  }

  void _putDay(int day) {
    _day = day;
    final z = day + 719468;
    final era = z ~/ 146097;
    final dayOfEra = z - 146097 * era;
    final yearOfEra = (dayOfEra -
            dayOfEra ~/ 1460 +
            dayOfEra ~/ 36524 -
            dayOfEra ~/ 146096) ~/
        365;
    final dayOfYear =
        dayOfEra - (365 * yearOfEra + yearOfEra ~/ 4 - yearOfEra ~/ 100);
    final m = (5 * dayOfYear + 2) ~/ 153;
    final month = m < 10 ? m + 3 : m - 9;
    _put(0, 4, 400 * era + yearOfEra + (month <= 2 ? 1 : 0));
    _put(5, 2, month);
    _put(8, 2, dayOfYear - (153 * m + 2) ~/ 5 + 1);
  }

  String text(int day, int rest) {
    if (day != _day) {
      _putDay(day);
    }
    if (_kind == 0) {
      return String.fromCharCodes(_text, 0, 10);
    }
    var end = 19;
    var seconds = rest;
    if (_kind > 1) {
      final scale = _kind == 2 ? 1000 : 1000000;
      seconds = rest ~/ scale;
      final fraction = rest - scale * seconds;
      if (fraction != 0 || !_omitsZero) {
        end = _kind == 2 ? 23 : 26;
        _put(20, end - 20, fraction);
      }
    }
    final minutes = seconds ~/ 60;
    final hours = minutes ~/ 60;
    _put(11, 2, hours);
    _put(14, 2, minutes - 60 * hours);
    _put(17, 2, seconds - 60 * minutes);
    final s = String.fromCharCodes(_text, 0, end);
    return _offset.isEmpty ? s : s + _offset;
  }
}
