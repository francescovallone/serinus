/// Zero-dependency RFC 9110 §5.6.7 HTTP-date formatter and parser.
///
/// Formats dates in canonical IMF-fixdate format:
/// `Sun, 06 Nov 1994 08:49:37 GMT`
///
/// Parses all three formats required by RFC 9110 §5.6.7:
/// 1. IMF-fixdate: `Sun, 06 Nov 1994 08:49:37 GMT`
/// 2. Obsolete RFC 850: `Sunday, 06-Nov-94 08:49:37 GMT`
/// 3. ANSI C `asctime()`: `Sun Nov  6 08:49:37 1994`
abstract final class HttpDateCodec {
  static const List<String> _weekdays = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  static const List<String> _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static const Map<String, int> _monthMap = {
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };

  /// Formats [date] (converted to UTC) as an RFC 9110 IMF-fixdate string.
  static String format(DateTime date) {
    final utc = date.isUtc ? date : date.toUtc();
    final wd = _weekdays[utc.weekday - 1];
    final day = _twoDigits(utc.day);
    final month = _months[utc.month - 1];
    final year = _fourDigits(utc.year);
    final hour = _twoDigits(utc.hour);
    final min = _twoDigits(utc.minute);
    final sec = _twoDigits(utc.second);
    return '$wd, $day $month $year $hour:$min:$sec GMT';
  }

  /// Parses an RFC 9110 HTTP-date string into a UTC [DateTime], or returns
  /// `null` if invalid (never throws — RFC 9110 §13.1.3 requires ignoring
  /// invalid `If-Modified-Since` dates).
  static DateTime? tryParse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;

    // 1. IMF-fixdate: Sun, 06 Nov 1994 08:49:37 GMT
    final imf = _imfRegExp.firstMatch(s);
    if (imf != null) {
      return _buildUtc(
        year: int.parse(imf.group(3)!),
        monthName: imf.group(2)!,
        day: int.parse(imf.group(1)!),
        hour: int.parse(imf.group(4)!),
        minute: int.parse(imf.group(5)!),
        second: int.parse(imf.group(6)!),
      );
    }

    // 2. RFC 850: Sunday, 06-Nov-94 08:49:37 GMT
    final rfc850 = _rfc850RegExp.firstMatch(s);
    if (rfc850 != null) {
      var year = int.parse(rfc850.group(3)!);
      // RFC 9110 §5.6.7: 2-digit years > 50 years in future interpreted in past
      final nowYear = DateTime.now().toUtc().year;
      final century = (nowYear ~/ 100) * 100;
      year += century;
      if (year - nowYear > 50) {
        year -= 100;
      }
      return _buildUtc(
        year: year,
        monthName: rfc850.group(2)!,
        day: int.parse(rfc850.group(1)!),
        hour: int.parse(rfc850.group(4)!),
        minute: int.parse(rfc850.group(5)!),
        second: int.parse(rfc850.group(6)!),
      );
    }

    // 3. asctime(): Sun Nov  6 08:49:37 1994
    final asctime = _asctimeRegExp.firstMatch(s);
    if (asctime != null) {
      return _buildUtc(
        year: int.parse(asctime.group(6)!),
        monthName: asctime.group(1)!,
        day: int.parse(asctime.group(2)!),
        hour: int.parse(asctime.group(3)!),
        minute: int.parse(asctime.group(4)!),
        second: int.parse(asctime.group(5)!),
      );
    }

    return null;
  }

  /// Parses an RFC 9110 HTTP-date string, throwing [FormatException] if invalid.
  static DateTime parse(String raw) {
    final result = tryParse(raw);
    if (result == null) {
      throw FormatException('Invalid HTTP-date: "$raw"');
    }
    return result;
  }

  static DateTime? _buildUtc({
    required int year,
    required String monthName,
    required int day,
    required int hour,
    required int minute,
    required int second,
  }) {
    final month = _monthMap[monthName.toLowerCase()];
    if (month == null) return null;
    if (day < 1 || day > 31 || hour > 23 || minute > 59 || second > 60) {
      return null;
    }
    final clampedSecond = second == 60 ? 59 : second;
    final dt = DateTime.utc(year, month, day, hour, minute, clampedSecond);
    // Reject rolled-over invalid dates like 31 Feb
    if (dt.year != year || dt.month != month || dt.day != day) {
      return null;
    }
    return dt;
  }

  static String _twoDigits(int n) => n < 10 ? '0$n' : '$n';
  static String _fourDigits(int n) {
    if (n >= 1000) return '$n';
    if (n >= 100) return '0$n';
    if (n >= 10) return '00$n';
    return '000$n';
  }

  static final RegExp _imfRegExp = RegExp(
    r'^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun),\s+(\d{2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{2}):(\d{2}):(\d{2})\s+GMT$',
    caseSensitive: false,
  );

  static final RegExp _rfc850RegExp = RegExp(
    r'^(?:Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday),\s+(\d{2})-([A-Za-z]{3})-(\d{2})\s+(\d{2}):(\d{2}):(\d{2})\s+GMT$',
    caseSensitive: false,
  );

  static final RegExp _asctimeRegExp = RegExp(
    r'^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})$',
    caseSensitive: false,
  );
}
