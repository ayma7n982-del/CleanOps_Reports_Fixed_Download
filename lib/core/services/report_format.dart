import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// One formatting policy. Calendar work dates are not instants and must not shift.
class ReportFormat {
  static Future<void>? _initialization;
  static bool _zonesReady = false;
  static void _zones() {
    if (!_zonesReady) {
      tzdata.initializeTimeZones();
      _zonesReady = true;
    }
  }

  static Future<void> initialize() => _initialization ??= _initialize();
  static Future<void> _initialize() async {
    _zones();
    await initializeDateFormatting('ar');
    await initializeDateFormatting('en');
  }

  static DateTime localInstant(DateTime value) {
    _zones();
    return tz.TZDateTime.from(value, tz.getLocation('Asia/Hebron'));
  }

  static String date(DateTime value) =>
      DateFormat('dd/MM/yyyy', 'en').format(value);
  static String dateTime(DateTime value) =>
      DateFormat('dd/MM/yyyy HH:mm', 'en').format(localInstant(value));
  static String time(DateTime value) =>
      DateFormat('HH:mm', 'en').format(localInstant(value));
  static String weekday(DateTime value) => const [
    'الاثنين',
    'الثلاثاء',
    'الأربعاء',
    'الخميس',
    'الجمعة',
    'السبت',
    'الأحد',
  ][value.weekday - 1];
  static String number(num? value) =>
      value == null || !value.isFinite || value < 0
      ? '—'
      : NumberFormat('0.##', 'en').format(value);
  static const types = <String, (String, String)>{
    'work': ('تقرير العمل', 'Work report'),
    'trips': ('النقلات', 'Trips'),
    'containers': ('الحاويات', 'Containers'),
    'absence': ('الحضور والغياب', 'Attendance and absence'),
    'municipalities': ('البلديات', 'Municipalities'),
    'groups': ('المجموعات', 'Groups'),
    'cycles': ('الدورات', 'Cycles'),
    'all': ('تقرير شامل', 'Comprehensive report'),
    'executive': ('تقرير تنفيذي', 'Executive report'),
  };
  static String type(String? raw, {bool english = false}) {
    final label = types[raw ?? 'all'];
    return label == null
        ? (english ? 'Other report' : 'تقرير آخر')
        : english
        ? label.$2
        : label.$1;
  }
}
