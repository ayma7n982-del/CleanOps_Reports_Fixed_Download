String attendanceRoleLabel(Object? role, {bool english = false}) => switch (role) {
  'worker' => english ? 'Worker' : 'عامل',
  'worker_with_cart' => english ? 'Worker with cart' : 'عامل بكارة',
  'group_supervisor' => english ? 'Group supervisor' : 'مشرف المجموعة',
  _ => '—',
};

/// Preserve registered personal names when an English spelling is unavailable.
String attendancePersonName(Object? name, {Object? englishName, bool english = false}) {
  final original = '${name ?? ''}'.trim();
  if (!english) return original.isEmpty ? 'غير محدد' : original;
  final registered = '${englishName ?? ''}'.trim();
  if (registered.isNotEmpty) return registered;
  if (original.isEmpty) return 'Unspecified';
  final sample = RegExp(r'^(عامل|مشرف) تجريبي (.+)$').firstMatch(original);
  if (sample == null) return original;
  final role = sample[1] == 'عامل' ? 'Sample worker' : 'Sample supervisor';
  return '$role ${sample[2]}';
}

String attendanceInstitutionName(String name, {required bool english}) {
  if (!english) return name;
  return switch (name.trim()) {
    'بلدية بني سهيلا' || 'بلدية بني سهيلة' => 'Bani Suheila Municipality',
    'مجلس الخدمات المشترك' || 'مجلس الخدمات' => 'Joint Services Council',
    'مجلس الخدمات المشترك لإدارة النفايات الصلبة' => 'Joint Services Council for Solid Waste Management',
    _ => name,
  };
}

String attendanceCycleName(String name, {required bool english}) {
  if (!english) return name;
  final sample = RegExp(r'^(?:دورة تجريبية|الدورة التجريبية)(?:\s+([0-9٠-٩]+))?$').firstMatch(name.trim());
  if (sample == null) return name;
  const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
  final year = (sample[1] ?? '').replaceAllMapped(RegExp(r'[٠-٩]'),
    (digit) => '${arabicDigits.indexOf(digit[0]!)}');
  return year.isEmpty ? 'Trial cycle' : 'Trial cycle $year';
}

const attendancePresentMark = '✓';
const attendanceAbsentMark = 'x';

String attendanceDisplayMark(String mark, {bool english = false}) => switch (mark) {
  'ح' => attendancePresentMark,
  'غ' => attendanceAbsentMark,
  'إ' when english => 'L',
  'م' when english => 'D',
  _ => mark,
};
