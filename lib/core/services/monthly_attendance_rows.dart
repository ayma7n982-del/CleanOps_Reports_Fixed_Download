import 'package:cloud_firestore/cloud_firestore.dart';
import 'work_report_summary.dart';
import 'attendance_report_display.dart';

class MonthlyAttendanceRows {
  final Map<String, String> labels = {};
  final Map<String, String> statuses = {};
  final Map<String, String> roles = {};
  final Map<String, String> _englishLabels = {};

  MonthlyAttendanceRows(
      List<Map<String, dynamic>> roster, List<Map<String, dynamic>> records) {
    void addLabel(String id, Object? name, Object? role, Object? englishName) {
      if (labels.containsKey(id)) return;
      final arRole = attendanceRoleLabel(role);
      final enRole = attendanceRoleLabel(role, english: true);
      final arName = attendancePersonName(name);
      final enName = attendancePersonName(name, englishName: englishName, english: true);
      labels[id] = arRole == '—' ? arName : '$arName ($arRole)';
      _englishLabels[id] = enRole == '—' ? enName : '$enName ($enRole)';
    }

    for (final person in roster) {
      final id = '${person['id'] ?? ''}'.trim();
      if (id.isEmpty) continue;
      final role = person['workerRole'] ?? person['role'];
      if (role != null) roles['worker:$id'] = '$role';
      addLabel('worker:$id', person['name'] ?? person['username'] ?? id,
          role, person['nameEn'] ?? person['name_en'] ?? person['englishName']);
    }
    var index = 0;
    for (final record in records) {
      index++;
      final date = workDay(record);
      if (date == null) continue;
      final workerId = '${record['workerId'] ?? ''}'.trim();
      final id = workerId.isEmpty
          ? "record:${record['id'] ?? index}"
          : 'worker:$workerId';
      final role = record['workerRole'] ?? record['role'];
      if (role != null) roles.putIfAbsent(id, () => '$role');
      addLabel(id, record['workerName'] ?? record['name'] ?? workerId, role,
          record['workerNameEn'] ?? record['nameEn'] ?? record['name_en']);
      final key = '$id|${date.day}';
      final status = '${record['status'] ?? ''}';
      statuses.update(key, (old) => old == status ? old : 'conflict',
          ifAbsent: () => status);
    }
    for (final localizedLabels in [labels, _englishLabels]) {
      final counts = <String, int>{};
      for (final name in localizedLabels.values) {
        counts[name] = (counts[name] ?? 0) + 1;
      }
      localizedLabels.updateAll((id, name) => counts[name] == 1
          ? name
          : '$name · ${id.substring(id.indexOf(':') + 1)}');
    }
  }

  String labelFor(String id, {bool english = false}) =>
      (english ? _englishLabels : labels)[id] ?? id;

  List<String> get ids =>
      labels.keys.toList()..sort((a, b) => labels[a]!.compareTo(labels[b]!));
  static DateTime? workDay(Map<String, dynamic> r) {
    final value = r['workDate'] ??
        r['attendanceDate'] ??
        r['date'] ??
        r['createdAt'] ??
        r['timestamp'];
    return value is Timestamp ? value.toDate() : WorkReportSummary.date(value);
  }
}
