import 'package:cloud_firestore/cloud_firestore.dart';
import 'work_report_summary.dart';
import 'attendance_report_display.dart';

class MonthlyAttendanceRows {
  final Map<String, String> labels = {};
  final Map<String, String> statuses = {};
  final Map<String, String> roles = {};

  MonthlyAttendanceRows(
      List<Map<String, dynamic>> roster, List<Map<String, dynamic>> records) {
    String label(Object? name, Object? role) {
      final title = attendanceRoleLabel(role);
      final suffix = title == '—' ? '' : ' ($title)';
      return "${name ?? 'غير محدد'}$suffix";
    }

    for (final person in roster) {
      final id = '${person['id'] ?? ''}'.trim();
      if (id.isEmpty) continue;
      final role = person['workerRole'] ?? person['role'];
      if (role != null) roles['worker:$id'] = '$role';
      labels['worker:$id'] = label(person['name'] ?? person['username'] ?? id, role);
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
      labels.putIfAbsent(id,
          () => label(record['workerName'] ?? record['name'] ?? workerId, role));
      final key = '$id|${date.day}';
      final status = '${record['status'] ?? ''}';
      statuses.update(key, (old) => old == status ? old : 'conflict',
          ifAbsent: () => status);
    }
    final counts = <String, int>{};
    for (final name in labels.values) {
      counts[name] = (counts[name] ?? 0) + 1;
    }
    labels.updateAll((id, name) => counts[name] == 1
        ? name
        : '$name · ${id.substring(id.indexOf(':') + 1)}');
  }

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
