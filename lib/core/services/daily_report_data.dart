import 'package:cloud_firestore/cloud_firestore.dart';

import 'work_report_summary.dart';

/// Reads saved reports only. Export never refreshes counters from live operations.
class DailyReportData {
  static const countKeys = [
    'attendance',
    'absence',
    'specialLeave',
    'sickLeave',
    'otherAbsence',
    'trips',
  ];
  static Map<String, dynamic> saved(Map<String, dynamic> report) {
    final frozen = report['approvedReportSnapshot'];
    final result = frozen is Map
        ? <String, dynamic>{...report, ...Map<String, dynamic>.from(frozen)}
        : Map<String, dynamic>.from(report);
    final source = snapshot(result);
    if (source['counts'] is Map) {
      final counts = source['counts'] as Map;
      for (final key in countKeys) {
        result[key] = counts[key];
      }
    }
    return result;
  }

  static Map<String, dynamic> snapshot(Map<String, dynamic> report) =>
      report['sourceSnapshot'] is Map
      ? Map<String, dynamic>.from(report['sourceSnapshot'] as Map)
      : {};
  static DateTime? date(dynamic raw) => raw is Timestamp
      ? raw.toDate()
      : raw is DateTime
      ? raw
      : DateTime.tryParse('${raw ?? ''}');
  static int? count(dynamic raw) =>
      raw is num && raw.isFinite && raw >= 0 && raw == raw.roundToDouble()
      ? raw.toInt()
      : null;
  static bool approved(Map<String, dynamic> report) =>
      ['approved', 'closed'].contains(report['status']);
  static List<String> issues(Map<String, dynamic> report) {
    final source = snapshot(report);
    return [
      if (!approved(report))
        'حالة التقرير: ${report['status'] == 'submitted'
            ? 'مرسل ولم يعتمد'
            : report['status'] == 'needs_edits'
            ? 'بحاجة إلى تعديل'
            : 'مسودة'}',
      if (source['serverConfirmed'] != true) 'مصدر الأعداد غير مؤكد من الخادم',
      if (source['pendingSources'] == true) 'توجد سجلات بانتظار المزامنة',
      for (final key in countKeys)
        if (count(report[key]) == null)
          'عدد غير مسجل: ${const {'attendance': 'الحضور', 'absence': 'الغياب', 'specialLeave': 'الإجازات الخاصة', 'sickLeave': 'الإجازات المرضية', 'otherAbsence': 'الأسباب الأخرى', 'trips': 'النقلات'}[key]}',
      if (source['issues'] is List)
        ...List<String>.from((source['issues'] as List).map((v) => '$v')),
      if (source['needsReview'] == true && (source['issues'] is! List || (source['issues'] as List).isEmpty))
        'سجلات المصدر تحتاج مراجعة',
    ];
  }

  static bool complete(Map<String, dynamic> report) => issues(report).isEmpty;

  /// Reject ambiguous revisions rather than silently double-counting one shift.
  static List<Map<String, dynamic>> municipalityReports(
    Iterable<Map<String, dynamic>> reports, {
    required String municipality,
    required DateTime day,
    required bool draft,
  }) {
    final byId = <String, Map<String, dynamic>>{};
    final slots = <String, String>{};
    for (final raw in reports) {
      final r = saved(raw);
      final at = date(r['workDate']);
      if (!WorkReportSummary.isWorkReport(r) ||
          r['isDeleted'] == true ||
          '${r['municipalityName'] ?? ''}' != municipality ||
          at == null ||
          WorkReportSummary.dayKey(at) != WorkReportSummary.dayKey(day) ||
          !(approved(r) || draft && r['status'] == 'submitted'))
        continue;
      final id = '${r['id'] ?? ''}';
      final group = '${r['groupId'] ?? ''}';
      final shift = '${r['shift'] ?? ''}';
      if (id.isEmpty || group.isEmpty || shift.isEmpty) {
        throw StateError('هوية أحد تقارير المجموعات غير مكتملة.');
      }
      final slot = '$group|$shift';
      if (slots.containsKey(slot) && slots[slot] != id) {
        throw StateError(
          'يوجد أكثر من تقرير للمجموعة والوردية نفسيهما. راجع التكرار قبل التصدير.',
        );
      }
      slots[slot] = id;
      byId[id] = r;
    }
    final rows = byId.values.toList()
      ..sort(
        (a, b) => '${a['groupName']}|${a['shift']}'.compareTo(
          '${b['groupName']}|${b['shift']}',
        ),
      );
    // Repeated source IDs across distinct reports make an aggregate unsafe.
    for (final key in ['attendanceIds', 'tripIds']) {
      final seen = <String>{};
      for (final r in rows) {
        final ids = snapshot(r)[key];
        if (ids is! List) continue;
        for (final id in ids.map((v) => '$v').toSet()) {
          if (id.isNotEmpty && !seen.add(id))
            throw StateError(
              'سجلات مصدر مكررة بين تقارير المجموعات؛ تعذر جمع الأعداد بأمان.',
            );
        }
      }
    }
    return rows;
  }

  static int? total(
    Iterable<Map<String, dynamic>> rows,
    String key, {
    bool source = false,
  }) {
    if (rows.isEmpty) return null;
    var result = 0;
    for (final r in rows) {
      final n = count(source ? snapshot(r)[key] : r[key]);
      if (n == null) return null;
      result += n;
    }
    return result;
  }
}
