String attendanceRoleLabel(Object? role, {bool english = false}) => switch (role) {
  'worker' => english ? 'Worker' : 'عامل',
  'worker_with_cart' => english ? 'Worker with cart' : 'عامل بكارة',
  'group_supervisor' => english ? 'Group supervisor' : 'مشرف المجموعة',
  _ => '—',
};

const attendancePresentMark = '✓';
const attendanceAbsentMark = 'x';

String attendanceDisplayMark(String mark) => switch (mark) {
  'ح' => attendancePresentMark,
  'غ' => attendanceAbsentMark,
  _ => mark,
};
