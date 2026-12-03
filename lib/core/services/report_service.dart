import 'report_format.dart';
import 'package:xml/xml.dart';
import 'dart:convert';
import 'dart:collection';
import 'package:archive/archive.dart';
import 'package:uuid/uuid.dart';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'report_branding_store.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:excel/excel.dart';
import '../constants/app_constants.dart';
import '../models/core_models.dart';
import 'data_service.dart';
import 'pdf_file_saver.dart';
import 'report_pdf_template.dart';
import 'report_content.dart';
import 'report_municipalities.dart';
import 'report_ratios.dart';
import 'trip_lifecycle.dart';

part 'report_archive.dart';

class ReportPeriodRange {
  final DateTime startDate;
  final DateTime endDate;
  const ReportPeriodRange({required this.startDate, required this.endDate});

  int get inclusiveDays =>
      DateTime.utc(endDate.year, endDate.month, endDate.day)
          .difference(DateTime.utc(startDate.year, startDate.month, startDate.day))
          .inDays +
      1;
}

class ReportPeriodPresets {
  static ReportPeriodRange daily(DateTime now) {
    final day = DateTime(now.year, now.month, now.day);
    return ReportPeriodRange(startDate: day, endDate: day);
  }

  static ReportPeriodRange weekly(DateTime now) {
    final end = DateTime(now.year, now.month, now.day);
    return ReportPeriodRange(
      startDate: DateTime(end.year, end.month, end.day - 6),
      endDate: end,
    );
  }

  static ReportPeriodRange monthly(DateTime now) => ReportPeriodRange(
    startDate: DateTime(now.year, now.month, 1),
    endDate: DateTime(now.year, now.month, now.day),
  );

  static ReportPeriodRange custom(DateTime start, DateTime end) {
    final normalizedStart = DateTime(start.year, start.month, start.day);
    final normalizedEnd = DateTime(end.year, end.month, end.day);
    if (normalizedEnd.isBefore(normalizedStart)) {
      return ReportPeriodRange(
        startDate: normalizedEnd,
        endDate: normalizedStart,
      );
    }
    return ReportPeriodRange(
      startDate: normalizedStart,
      endDate: normalizedEnd,
    );
  }
}

class ReportSnapshot {
  final int trips, alternativeTrips, attendance, absence, ppeCompliant, emergencies, emergencyOpen, emergencySecured;
  final int containersTotal, containersFull, containersPartial, containersEmpty, containerIssues;
  final int workers, supervisors, groups, municipalities, dumpsites, cycleCount;
  final List<String> municipalityNames;
  final Map<String, int> tripsByMunicipality;
  final Map<String, int> attendanceByMunicipality;
  final Map<String, int> absenceByGroup;
  final Map<String, int> containersByMunicipality;
  final Map<String, int> containersByGroup;
  final List<String> cycles;
  final String? selectedMunicipality, selectedGroup, selectedCycle, reportType;
  final double landfillCapacity, heavyMachineryHours;
  final Map<String, int> tripsByGroup;
  final Map<String, int> tripsByDay;
  final Map<String, int> attendanceByGroup;
  final Map<String, int> ppeByGroup;
  final Map<String, int> emergenciesByGroup;
  final Map<String, int> containerByStatus;
  final List<String> availableMunicipalities;
  final ReportMunicipalities? municipalityDirectory;
  final String search, containerStatus;
  final List<Map<String, dynamic>> containerRecords, tripRecords;
  final String reportId;
  final String officialReportNumber;
  final String periodLabel;
  final DateTime generatedAt;
  /// True when records were capped or cannot be attributed to a selected cycle.
  final bool sourceMayBeIncomplete;
  final List<ReportRatio> ratioInsights;
  final String? reviewer, approvalTime, preparer;
  final Map<String, dynamic>? legacyCounts;
  final int? archivedCompletedTrips;
  int get completedTrips => archivedCompletedTrips ?? (reportType == 'work' ? trips : tripRecords.where((row) => TripLifecycle.isCompleted(row['status'])).length);

  const ReportSnapshot({
    required this.trips,
    required this.alternativeTrips,
    required this.attendance,
    required this.absence,
    required this.ppeCompliant,
    required this.emergencies,
    required this.emergencyOpen,
    required this.emergencySecured,
    required this.landfillCapacity,
    required this.heavyMachineryHours,
    required this.tripsByGroup,
    required this.tripsByDay,
    required this.attendanceByGroup,
    required this.ppeByGroup,
    required this.emergenciesByGroup,
    required this.containerByStatus,
    required this.containersTotal, required this.containersFull, required this.containersPartial, required this.containersEmpty, required this.containerIssues,
    required this.workers, required this.supervisors, required this.groups, required this.municipalities, required this.dumpsites, required this.cycleCount, required this.municipalityNames,
    required this.tripsByMunicipality, required this.attendanceByMunicipality, required this.absenceByGroup, required this.containersByMunicipality, required this.containersByGroup, required this.cycles,
    this.selectedMunicipality, this.selectedGroup, this.selectedCycle, this.reportType,
    required this.reportId,
    this.officialReportNumber = '',
    required this.periodLabel,
    required this.generatedAt,
    this.sourceMayBeIncomplete = false,
    this.reviewer, this.approvalTime, this.preparer,
    this.legacyCounts,
    this.archivedCompletedTrips,
    this.ratioInsights = const [],
    this.availableMunicipalities = const [],
    this.municipalityDirectory,
    this.search = '', this.containerStatus = 'all',
    this.containerRecords = const [], this.tripRecords = const [],
  });

  String filterLabel({bool english = false}) => [
    selectedMunicipality ?? (english ? 'All permitted locations' : 'كل المواقع المتاحة'),
    if (selectedGroup != null) selectedGroup!,
    if (selectedCycle != null) selectedCycle!,
    if (search.isNotEmpty) '${english ? 'Search' : 'البحث'}: $search',
    if (containerStatus != 'all') (english
        ? const {'empty':'Empty', 'partial':'Half full', 'full':'Full', 'stale':'Not updated today'}
        : const {'empty':'فارغة', 'partial':'نصف ممتلئة', 'full':'ممتلئة', 'stale':'لم تُحدّث اليوم'})[containerStatus] ?? containerStatus,
  ].join(' • ');

  double get ppeRate => attendance == 0 ? 0 : (ppeCompliant / attendance).clamp(0.0, 1.0).toDouble();
  double get attendanceRate => attendance + absence == 0 ? 0 : (attendance / (attendance + absence)).clamp(0.0, 1.0).toDouble();
}

// Owned by the open report screen. Every filter reuses the same scoped reads,
// including in-flight reads when the user changes filters rapidly. A manual
// refresh creates a new ReportService and therefore fetches fresh sources.
class _AttendanceSources {
  final Object scope;
  final Map<String, Future<QuerySnapshot<Map<String, dynamic>>>> queries = {};
  Future<bool>? operationsReady;

  _AttendanceSources(this.scope);
}

class ReportService {
  _AttendanceSources? _attendanceSources;

  final DataService data;
  ReportService(this.data);

  List<Map<String, dynamic>>? _verifiedOperations;
  Object? _verifiedScope;
  DateTime? _verifiedAt;

  Future<ReportSnapshot> load({
    bool reuseOperations = false,
    int days = 7,
    DateTime? startDate,
    DateTime? endDate,
    AppUser? user,
    String? municipality,
    String? group,
    String? cycle,
    String? reportType,
    String? reportId,
    String search = '',
    String containerStatus = 'all',
  }) async {
    final now = DateTime.now();
    final end = DateTime(endDate?.year ?? now.year, endDate?.month ?? now.month, endDate?.day ?? now.day, 23, 59, 59, 999);
    final start = DateTime(startDate?.year ?? now.subtract(Duration(days: math.max(1, days) - 1)).year, startDate?.month ?? now.subtract(Duration(days: math.max(1, days) - 1)).month, startDate?.day ?? now.subtract(Duration(days: math.max(1, days) - 1)).day);
    int trips = 0, alternativeTrips = 0, attendance = 0, absence = 0, ppe = 0, emergencies = 0, emergencyOpen = 0, emergencySecured = 0;
    int containersTotal = 0, containersFull = 0, containersPartial = 0, containersEmpty = 0, containerIssues = 0, dumpsites = 0;
    double landfill = 0, heavyMachineryHours = 0;
    final byGroup = <String, int>{}, byDay = <String, int>{}, attendanceByGroup = <String,int>{}, ppeByGroup = <String,int>{}, emergenciesByGroup = <String,int>{}, containerByStatus = <String,int>{};
    final tripsByMunicipality = <String,int>{}, attendanceByMunicipality = <String,int>{}, absenceByGroup = <String,int>{}, containersByMunicipality = <String,int>{}, containersByGroup = <String,int>{};
    final containerRecords = <Map<String, dynamic>>[];
    final tripRecords = <Map<String, dynamic>>[];
    final availableMunicipalities = <String>{};
    final groups = <String>{}, municipalities = <String>{}, workers = <String>{}, supervisors = <String>{};

    final refreshBefore = data.lastDataRefresh;
    final scope = (user?.id, user?.role, user?.scope, user?.groupId);
    final reuse = reuseOperations && data.online && _verifiedScope == scope &&
        identical(data.operations, _verifiedOperations) && _verifiedAt != null &&
        now.difference(_verifiedAt!) < const Duration(seconds: 60);
    final attendanceScope = (scope, data.online);
    if (reuseOperations && _attendanceSources?.scope != attendanceScope) {
      _attendanceSources = _AttendanceSources(attendanceScope);
    }
    final attendanceSources = reuseOperations ? _attendanceSources : null;
    late final List<Map<String, dynamic>> cached;
    late final bool refreshed;
    if (attendanceSources != null) {
      attendanceSources.operationsReady ??= data.refreshOperations(limit: 10000)
          .then((_) => data.online && data.lastDataRefresh != refreshBefore);
      refreshed = await attendanceSources.operationsReady!;
      cached = data.operations;
    } else {
      cached = reuse ? data.operations : await data.refreshOperations(limit: 10000);
      refreshed = reuse || (data.online && data.lastDataRefresh != refreshBefore);
      if (!reuse && reuseOperations) {
        _verifiedOperations = refreshed ? cached : null;
        _verifiedScope = scope;
        _verifiedAt = refreshed ? DateTime.now() : null;
      }
    }
    Future<QuerySnapshot<Map<String, dynamic>>> readSource(
      String name, Query<Map<String, dynamic>> query,
    ) {
      if (attendanceSources == null) return query.get();
      return attendanceSources.queries.putIfAbsent(name, () => query.get());
    }
    var sourceMayBeIncomplete = data.online && (data.operationsCapped || !refreshed);
    final cycleKeys = <String>{};
    final cycleIdsByName = <String, String>{};
    final cycleAliases = <String>{if (cycle != null && cycle.isNotEmpty) cycle};
    List<String> cycles = [];
    int cycleCount = 0;
    void addCycleAliases(String id, String name) {
      if (id.isNotEmpty && name.isNotEmpty) cycleIdsByName[name] = id;
      if (cycleAliases.contains(id) || cycleAliases.contains(name)) {
        if (id.isNotEmpty) cycleAliases.add(id);
        if (name.isNotEmpty) cycleAliases.add(name);
      }
    }
    if (Firebase.apps.isNotEmpty) {
      try {
        final snap = await readSource('cycles', FirebaseFirestore.instance.collection('work_cycles')
            .orderBy('startDate', descending: true));
        cycles = [for (final doc in snap.docs) '${doc.data()['name'] ?? doc.id}'];
        cycleCount = snap.docs.length;
        for (final doc in snap.docs) {
          addCycleAliases(doc.id, '${doc.data()['name'] ?? ''}');
        }
      } catch (_) { /* Keep explicitly tagged cached records usable offline. */ }
    }
    final directory = ReportMunicipalities();
    for (final row in cached) {
      if (row['isDeleted'] != true && _inScope(row, user)) directory.register(row);
      if (_inScope(row, user)) addCycleAliases('${row['cycleId'] ?? ''}', '${row['cycleName'] ?? ''}');
    }

    var containerSource = data.store.cachedContainers();
    if (Firebase.apps.isNotEmpty) {
      try {
        Query<Map<String, dynamic>> containersQuery =
            FirebaseFirestore.instance.collection('containers');
        if (user?.role == 'worker' || user?.role == 'group_supervisor') {
          final groupId = (user?.groupId ?? '').trim();
          if (groupId.isEmpty) throw StateError('لا توجد مجموعة مرتبطة بالحساب.');
          containersQuery = containersQuery.where('groupId', isEqualTo: groupId);
        } else if (user?.role == 'municipality_coordinator') {
          containersQuery = containersQuery.where('municipalityId',
              isEqualTo: user!.id);
        }
        final snap = await readSource('containers', containersQuery);
        containerSource = snap.docs.map((d) => <String, dynamic>{'id': d.id, ...d.data()}).toList();
      } catch (_) {}
    }
    final containerMap = {for (final m in containerSource) '${m['id']}': m};
    final pendingContainerIds = data.queue.where((q) => q.entity == 'container').map((q) {
      try { return '${(jsonDecode(q.payload) as Map)['id']}'; } catch (_) { return ''; }
    }).toSet();
    for (final local in data.store.cachedContainers()) {
      if (pendingContainerIds.contains('${local['id']}')) containerMap['${local['id']}'] = local;
    }
    final visibleContainers = <Map<String, dynamic>>[];
    for (final m in containerMap.values) {
      if (m['isDeleted'] == true) continue;
      final mun='${m['municipalityName'] ?? m['municipalityId'] ?? 'غير محددة'}';
      if (user == null || !const ['donor_manager', 'jsc_coordinator', 'municipality_coordinator', 'group_supervisor', 'worker'].contains(user.role)) continue;
      if (user != null) {
        final rowGroup = '${m['groupId'] ?? m['groupName'] ?? ''}'.trim();
        final rowOwner = '${m['municipalityCoordinatorId'] ?? m['reportedBy'] ?? ''}'.trim();
        if (user.role == 'worker' || user.role == 'group_supervisor') {
          if ((user.groupId ?? '').trim().isEmpty || rowGroup != user.groupId!.trim()) continue;
        } else if (user.role == 'municipality_coordinator') {
          final scope = user.scope.trim();
          final belongsByOwner = rowOwner == user.id || '${m['municipalityId'] ?? ''}' == user.id;
          final belongsByName = scope.isNotEmpty && scope != 'all' && scope != 'assigned_only' && (mun == scope || '${m['municipalityId'] ?? ''}' == scope);
          if (!belongsByOwner && !belongsByName) continue;
        } else if (user.role == 'jsc_coordinator') {
          final scope = user.scope.trim();
          final council = '${m['councilName'] ?? m['councilId'] ?? ''}'.trim();
          if (scope.isEmpty || scope == 'all' || scope == 'assigned_only' || (council != scope && mun != scope)) continue;
        }
      }
      directory.register(m);
      visibleContainers.add(m);
    }

    // Firestore permits user-list queries only to management, and restricts
    // municipality coordinators to workforce profiles under their own UID.
    if (Firebase.apps.isNotEmpty &&
        const ['municipality_coordinator','jsc_coordinator','donor_manager']
            .contains(user?.role)) {
      try {
        Query<Map<String, dynamic>> usersQuery = FirebaseFirestore.instance
            .collection('users').limit(1000);
        if (user?.role == 'municipality_coordinator') {
          usersQuery = FirebaseFirestore.instance.collection('users')
              .where('municipalityCoordinatorId', isEqualTo: user!.id)
              .limit(1000);
        }
        final userSnap = await readSource('users', usersQuery);
        for (final doc in userSnap.docs) {
          final row = doc.data();
          if (row['isActive'] != false && _inScope(row, user)) {
            directory.register(row, coordinatorId: row['role'] == 'municipality_coordinator' ? doc.id : null);
          }
        }
        for (final d in userSnap.docs) {
          final m = d.data();
          if (m['isActive'] == false || !_inScope(m, user)) continue;
          final mun = directory.label(m, profile: true) ?? 'غير محددة';
          final grp = '${m['groupName'] ?? m['groupId'] ?? 'غير محددة'}';
          if (mun != 'غير محددة') availableMunicipalities.add(mun);
          if (!_matchesFilters(directory, m, profile: true, municipality: municipality, group: group, cycle: cycle, cycleAliases: cycleAliases)) continue;
          if (mun != 'غير محددة') municipalities.add(mun);
          if (grp != 'غير محددة' && grp.isNotEmpty) groups.add(grp);
          final role = '${m['role'] ?? ''}';
          if (role == 'worker') workers.add(d.id);
          if (role == 'group_supervisor') supervisors.add(d.id);
        }
      } catch (_) {}
    }

    // Long custom cycles must not silently use only the first 1000 records.
    for (final m in cached) {
      if (m['isDeleted'] == true || !_inDateRange(m, start, end) || !_inScope(m, user)) continue;
      final location = directory.label(m);
      if (location != null) availableMunicipalities.add(location);
      if (!ReportRecordFilters.matchesSearch(m, search)) continue;
      if (cycleAliases.isNotEmpty && ['trip', 'trips', 'attendance'].contains(m['_entity']) &&
          _matchesFilters(directory, m, municipality: municipality, group: group) &&
          '${m['cycleId'] ?? ''}'.isEmpty && '${m['cycleName'] ?? ''}'.isEmpty) {
        sourceMayBeIncomplete = true;
      }
      if (!_matchesFilters(directory, m, municipality: municipality, group: group, cycle: cycle, cycleAliases: cycleAliases)) continue;
      final rawEntity = '${m['_entity'] ?? ''}';
      final entity = rawEntity == 'report' ? '${m['reportKind'] ?? 'report'}' : rawEntity;
      if (reportType == 'trips' && entity != 'trip' && entity != 'trips') continue;
      if (reportType == 'absence' && entity != 'attendance') continue;
      if (reportType == 'containers' && entity != 'container' && entity != 'containers') continue;
      if (reportType == 'work' && !['work_report', 'heavy_machinery', 'landfill_status'].contains(entity)) continue;
      if (reportType == 'cycles' && !['trip', 'trips', 'attendance', 'heavy_machinery', 'landfill_status'].contains(entity)) continue;
      final cycleKey = '${m['cycleId'] ?? m['cycleName'] ?? ''}'.trim();
      if (cycleKey.isNotEmpty) cycleKeys.add(cycleIdsByName[cycleKey] ?? cycleKey);
      if (reportType == 'municipalities' && !['municipality', 'trip', 'trips', 'attendance', 'work_report'].contains(entity)) continue;
      if (reportType == 'groups' && !['group', 'trip', 'trips', 'attendance', 'work_report'].contains(entity)) continue;
      final mun = directory.label(m) ?? 'غير محددة';
      final grp = '${m['groupName'] ?? m['groupId'] ?? 'غير محددة'}';
      if (grp != 'غير محددة') groups.add(grp);
      if (mun != 'غير محددة') municipalities.add(mun);
      final workerId = '${m['workerId'] ?? m['userId'] ?? ''}';
      if (workerId.isNotEmpty) workers.add(workerId);
      if (entity == 'trip' || entity == 'trips') {
        tripRecords.add(m);
        trips++; if (m['alternative'] == true || m['cartType'] == 'alternative') alternativeTrips++;
        byGroup[grp]=(byGroup[grp]??0)+1; tripsByMunicipality[mun]=(tripsByMunicipality[mun]??0)+1;
        final created = _dateValue(m['createdAt'] ?? m['date'] ?? m['timestamp']) ?? now; final day=DateFormat('yyyy-MM-dd').format(created); byDay[day]=(byDay[day]??0)+1;
      } else if (entity == 'attendance') {
        final status='${m['status']??''}';
        if (status == 'present' || status == 'حضور') { attendance++; attendanceByGroup[grp]=(attendanceByGroup[grp]??0)+1; attendanceByMunicipality[mun]=(attendanceByMunicipality[mun]??0)+1; if(m['ppeComplete']==true){ppe++; ppeByGroup[grp]=(ppeByGroup[grp]??0)+1;} }
        if (status == 'absent' || status == 'غياب' || status == 'excused_absence' || status == 'unexcused_absence') { absence++; absenceByGroup[grp]=(absenceByGroup[grp]??0)+1; }
      } else if (entity == 'work_report' && reportType == 'work') {
        final reportTrips = (m['trips'] as num?)?.toInt() ?? 0;
        trips += reportTrips;
        attendance += (m['attendance'] as num?)?.toInt() ?? 0;
        absence += (m['absence'] as num?)?.toInt() ?? 0;
        if (reportTrips > 0) {
          byGroup[grp] = (byGroup[grp] ?? 0) + reportTrips;
          tripsByMunicipality[mun] = (tripsByMunicipality[mun] ?? 0) + reportTrips;
          final workDay = _dateValue(m['workDate'] ?? m['createdAt'] ?? m['date']);
          if (workDay != null) {
            final key = DateFormat('yyyy-MM-dd').format(workDay);
            byDay[key] = (byDay[key] ?? 0) + reportTrips;
          }
        }
        final reportAttendance = (m['attendance'] as num?)?.toInt() ?? 0;
        if (reportAttendance > 0) attendanceByGroup[grp] = (attendanceByGroup[grp] ?? 0) + reportAttendance;
        final reportAbsence = (m['absence'] as num?)?.toInt() ?? 0;
        if (reportAbsence > 0) absenceByGroup[grp] = (absenceByGroup[grp] ?? 0) + reportAbsence;
      } else if (entity == 'emergency') {
        emergencies++; emergenciesByGroup[grp]=(emergenciesByGroup[grp]??0)+1; final status='${m['status']??'urgent'}'; if(status=='secured'||status=='مؤمنة') emergencySecured++; else emergencyOpen++;
      } else if (entity == 'heavy_machinery') { heavyMachineryHours += (m['hours'] as num?)?.toDouble() ?? 0; }
      else if (entity == 'landfill_status') { final c=(m['capacity'] as num?)?.toDouble(); if(c!=null) landfill=math.max(landfill,c.clamp(0.0,1.0).toDouble()); }
    }

    {
        for (final m in visibleContainers) {
          final grp = '${m['groupName'] ?? m['groupId'] ?? 'غير محددة'}';
          final label = directory.label(m) ?? 'غير محددة';
          if (label != 'غير محددة') availableMunicipalities.add(label);
          if (!_matchesFilters(directory, m, municipality: municipality, group: group)) continue;
          if (!ReportRecordFilters.matchesSearch(m, search) || !ReportRecordFilters.matchesContainerStatus(m, containerStatus, now)) continue;
          containerRecords.add(Map<String, dynamic>.from(m));
          if (label != 'غير محددة') municipalities.add(label);
          if (grp != 'غير محددة') groups.add(grp);
          containersTotal++; containersByMunicipality[label]=(containersByMunicipality[label]??0)+1; containersByGroup[grp]=(containersByGroup[grp]??0)+1;
          final status='${m['status']??'unknown'}'; containerByStatus[status]=(containerByStatus[status]??0)+1;
          if(status=='full') containersFull++; else if(status=='partial') containersPartial++; else if(status=='empty') containersEmpty++;
          if('${m['issueStatus']??'none'}' != 'none' && '${m['issueStatus']}' != 'verified_resolved') containerIssues++;
        }
    }

    if (Firebase.apps.isNotEmpty) {
      try {
        final dumpSnap = await readSource('dumpsites', FirebaseFirestore.instance.collection('dumpsites').where('isActive', isEqualTo: true).limit(500));
        for (final d in dumpSnap.docs) {
          final m = d.data();
          final mun = '${m['municipalityName'] ?? m['municipality'] ?? m['municipalityId'] ?? 'غير محددة'}';
          if (!directory.matches(m, municipality)) continue;
          if (user != null) {
            if ((user.role == 'worker' || user.role == 'group_supervisor')) continue;
            if (user.role == 'municipality_coordinator') {
              final scope = user.scope.trim();
              if (scope.isEmpty || scope == 'assigned_only' || (mun != scope && '${m['municipalityId'] ?? ''}' != scope)) continue;
            }
            if (user.role == 'jsc_coordinator') {
              final scope = user.scope.trim();
              final council = '${m['councilName'] ?? m['councilId'] ?? ''}'.trim();
              if (scope.isEmpty || scope == 'all' || scope == 'assigned_only' || (council != scope && mun != scope)) continue;
            }
          }
          dumpsites++;
          final label = directory.label(m);
          if (label != null) municipalities.add(label);
        }
      } catch (_) {}
    }

    if (user?.role == 'municipality_coordinator' && user!.scope.trim().isNotEmpty && user.scope != 'assigned_only' && user.scope != 'all') {
      final label = directory.label({'scope': user.scope}, profile: true);
      if (label != null) municipalities.add(label);
    }
    if (reportType == 'cycles') cycleCount = cycleKeys.length;
    final spanDays = DateTime.utc(end.year, end.month, end.day)
        .difference(DateTime.utc(start.year, start.month, start.day)).inDays + 1;
    final previousStart = DateTime(start.year, start.month, start.day - spanDays);
    final previousEnd = start.subtract(const Duration(milliseconds: 1));
    final ratioCurrent = <Map<String, dynamic>>[], ratioPrevious = <Map<String, dynamic>>[];
    for (final record in cached) {
      if (record['isDeleted'] == true || !_inScope(record, user) ||
          !_matchesFilters(directory, record, municipality: municipality, group: group, cycle: cycle, cycleAliases: cycleAliases) ||
          !ReportRecordFilters.matchesSearch(record, search)) continue;
      if (_inDateRange(record, start, end)) ratioCurrent.add(record);
      if (_inDateRange(record, previousStart, previousEnd)) ratioPrevious.add(record);
    }
    num? verifiedTarget;
    if (refreshed && !sourceMayBeIncomplete && search.isEmpty && spanDays == 1 &&
        start.year == now.year && start.month == now.month && start.day == now.day) {
      final targetGroups = cached.where((r) => r['_entity'] == 'group' && r['isDeleted'] != true &&
        r['isActive'] != false && !['inactive', 'deleted', 'frozen'].contains(r['status']) &&
        _inScope({...r, 'groupId': r['groupId'] ?? r['id']}, user) &&
        _matchesFilters(directory, r, municipality: municipality, group: group, cycle: cycle, cycleAliases: cycleAliases)).toList();
      final targetGroupKeys = {for (final r in targetGroups)
        for (final key in ['id', 'groupId', 'name', 'groupName'])
          if ('${r[key] ?? ''}'.isNotEmpty) '${r[key]}'};
      final covered = ratioCurrent.where((r) => ['trip', 'trips', 'work_report'].contains(
        r['_entity'] == 'report' ? r['reportKind'] : r['_entity']))
          .every((r) => targetGroupKeys.contains('${r['groupId'] ?? r['groupName'] ?? ''}'));
      if (covered && targetGroups.isNotEmpty && targetGroups.every((r) => r['dailyTargetTrips'] is num &&
          (r['dailyTargetTrips'] as num).isFinite && (r['dailyTargetTrips'] as num) > 0)) {
        verifiedTarget = targetGroups.fold<num>(0, (sum, r) => sum + (r['dailyTargetTrips'] as num));
      }
    }
    final ratioInsights = ReportRatioEngine.build(current: ratioCurrent, previous: ratioPrevious,
      previousLabel: '${DateFormat('yyyy-MM-dd').format(previousStart)} → ${DateFormat('yyyy-MM-dd').format(previousEnd)}',
      comparisonComplete: refreshed && !sourceMayBeIncomplete, reportType: reportType, verifiedTarget: verifiedTarget);
    final sortedDays = byDay.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    final municipalityNames = municipalities.toList()..sort();
    final locationOptions = availableMunicipalities.toList()..sort();
    if (municipality != null && municipality.isNotEmpty && !municipalityNames.contains(municipality)) municipalityNames.insert(0, municipality);
    final snapshotId = reportId == null ? 'CO-${now.microsecondsSinceEpoch}'
        : const Uuid().v5(Uuid.NAMESPACE_URL, jsonEncode([reportId, search, containerStatus, reportType, municipality, group, cycle, start.toIso8601String(), end.toIso8601String()]));
    return ReportSnapshot(ratioInsights: ratioInsights, trips: trips, alternativeTrips: alternativeTrips, attendance: attendance, absence: absence, ppeCompliant: ppe, emergencies: emergencies, emergencyOpen: emergencyOpen, emergencySecured: emergencySecured, landfillCapacity: landfill, heavyMachineryHours: heavyMachineryHours, tripsByGroup: byGroup, tripsByDay: Map<String, int>.fromEntries(sortedDays), attendanceByGroup: attendanceByGroup, ppeByGroup: ppeByGroup, emergenciesByGroup: emergenciesByGroup, containerByStatus: containerByStatus, containersTotal: containersTotal, containersFull: containersFull, containersPartial: containersPartial, containersEmpty: containersEmpty, containerIssues: containerIssues, workers: workers.length, supervisors: supervisors.length, groups: groups.length, municipalities: municipalities.length, dumpsites: dumpsites, cycleCount: cycleCount, municipalityNames: municipalityNames, tripsByMunicipality: tripsByMunicipality, attendanceByMunicipality: attendanceByMunicipality, absenceByGroup: absenceByGroup, containersByMunicipality: containersByMunicipality, containersByGroup: containersByGroup, cycles: cycles, selectedMunicipality: municipality, selectedGroup: group, selectedCycle: cycle, reportType: reportType, reportId: snapshotId, sourceMayBeIncomplete: sourceMayBeIncomplete, availableMunicipalities: locationOptions, municipalityDirectory: directory, search: search, containerStatus: containerStatus, containerRecords: containerRecords, tripRecords: tripRecords, periodLabel: reportType == 'containers' ? 'آخر حالة مسجلة للحاويات' : '${DateFormat('yyyy-MM-dd').format(start)} → ${DateFormat('yyyy-MM-dd').format(end)}', generatedAt: now);
  }

  bool _matchesFilters(ReportMunicipalities directory, Map<String,dynamic> m, {String? municipality, String? group, String? cycle, Set<String> cycleAliases = const {}, bool profile = false}) {
    final grp='${m['groupName'] ?? m['groupId'] ?? ''}'; final cyc='${m['cycleName'] ?? m['cycleId'] ?? ''}';
    if (!directory.matches(m, municipality, profile: profile)) return false;
    if(group != null && group.isNotEmpty && grp != group && '${m['groupId']}' != group) return false;
    if (cycle != null && cycle.isNotEmpty && cyc != cycle && '${m['cycleId']}' != cycle &&
        !cycleAliases.contains(cyc) && !cycleAliases.contains('${m['cycleId'] ?? ''}')) return false;
    return true;
  }

  DateTime? _dateValue(dynamic raw) {
    if (raw is DateTime) return raw;
    if (raw is Timestamp) return raw.toDate();
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    return DateTime.tryParse('${raw ?? ''}');
  }

  bool _inDateRange(Map<String, dynamic> data, DateTime start, DateTime end) {
    final isWorkReport = data['_entity'] == 'work_report' || data['reportKind'] == 'work_report';
    final value = _dateValue(isWorkReport
        ? (data['workDate'] ?? data['createdAt'] ?? data['date'] ?? data['timestamp'])
        : (data['createdAt'] ?? data['date'] ?? data['timestamp'] ?? data['workDate']));
    // Reports are period-scoped: undated legacy records must not be silently
    // counted inside an arbitrary date range.
    return value != null && !value.isBefore(start) && !value.isAfter(end);
  }

  bool _inScope(Map<String, dynamic> data, AppUser? user) {
    if (user == null) return false;
    final role = user.role;
    final groupId = '${data['groupId'] ?? data['groupName'] ?? ''}'.trim();
    final municipality = '${data['municipalityName'] ?? data['municipality'] ?? data['municipalityId'] ?? ''}'.trim();
    final owner = '${data['municipalityCoordinatorId'] ?? data['reportedBy'] ?? data['requestedBy'] ?? data['supervisorId'] ?? data['generatedBy'] ?? ''}'.trim();
    if (role == 'donor_manager') return true;
    if (role == 'worker' || role == 'group_supervisor') {
      final assignedGroup = (user.groupId ?? '').trim();
      return assignedGroup.isNotEmpty && groupId == assignedGroup;
    }
    if (role == 'municipality_coordinator') {
      final scope = user.scope.trim();
      if (owner == user.id || '${data['municipalityCoordinatorId'] ?? ''}' == user.id) return true;
      if (scope.isEmpty || scope == 'assigned_only' || scope == 'all') return false;
      return municipality == scope || '${data['municipalityId'] ?? ''}' == scope;
    }
    if (role == 'jsc_coordinator') {
      final scope = user.scope.trim();
      if (scope.isEmpty || scope == 'all' || scope == 'assigned_only') return false;
      final council = '${data['councilName'] ?? data['councilId'] ?? ''}'.trim();
      return council == scope || municipality == scope;
    }
    return false;
  }

  Future<String> createSmartReport({
    required AppUser user,
    required ReportSnapshot snapshot,
    String? municipality,
    String? group,
    String? cycle,
    String? periodPreset,
  }) async {
    final attendanceText = snapshot.attendanceRate >= .95 ? 'التزام حضور مرتفع' : 'تحتاج الحضور إلى متابعة';
    final ppeText = snapshot.ppeRate >= .95 ? 'التزام PPE جيد' : 'يوجد احتياج لمراجعة PPE';
    final emergencyText = snapshot.emergencies == 0
        ? 'لا توجد بلاغات طوارئ ضمن البيانات المتاحة'
        : 'توجد بلاغات طوارئ تحتاج متابعة';
    final objective = municipality == null
        ? 'تنفيذ وتوثيق أعمال جمع النفايات ومراقبة السلامة والنقلات.'
        : 'متابعة أداء البلدية وتوثيق الإنجاز الميداني ضمن النطاق المحدد.';
    final summary = 'تم تسجيل ${snapshot.trips} نقلة، مع ${snapshot.alternativeTrips} نقلة بكارة بديلة. $attendanceText، $ppeText. $emergencyText.';
    final id = DateTime.now().microsecondsSinceEpoch.toString();
    final queueEntity =
        user.role == 'municipality_coordinator' ? 'work_report' : 'report';
    await data.enqueue(queueEntity, 'create', {
      'id': id,
      'type': 'smart_operational',
      'scope': user.scope,
      'municipality': municipality,
      'municipalityName': municipality ??
          (user.role == 'municipality_coordinator' &&
                  user.scope != 'assigned_only' &&
                  user.scope != 'all'
              ? user.scope
              : null),
      'municipalityCoordinatorId':
          user.role == 'municipality_coordinator' ? user.id : null,
      'group': group,
      'groupId': group,
      'cycle': cycle,
      'reportId': snapshot.reportId,
      'reportType': snapshot.reportType ?? 'all',
      'search': snapshot.search, 'containerStatus': snapshot.containerStatus,
      'filterLabel': snapshot.filterLabel(),
      'period': snapshot.periodLabel,
      'periodPreset': periodPreset ?? 'custom',
      'generatedBy': user.id,
      'reportedBy': user.id,
      'workDate': DateTime.now().toIso8601String(),
      'createdAt': DateTime.now().toIso8601String(),
      'objectives': objective,
      'results': summary,
      'shiftSummary': 'موجز الوردية: $summary',
      'status': 'draft',
    });
    await data.writeAudit(actorId: user.id, operation: 'CREATE_SMART_REPORT', targetId: id, after: {
      'type': 'smart_operational',
      'reportId': snapshot.reportId,
      'period': snapshot.periodLabel,
      'periodPreset': periodPreset ?? 'custom',
    });
    return summary;
  }

  String autoCaption({required String phase, required String streetName}) =>
      phase == 'before'
          ? 'توثيق حالة الشارع قبل التنفيذ${streetName.isEmpty ? '' : ' — $streetName'}'
          : 'توثيق حالة الشارع بعد التنفيذ${streetName.isEmpty ? '' : ' — $streetName'}';

  Future<List<int>> buildOperationalPdfBytes({
    ReportSnapshot? snapshot,
    AppUser? user,
    String title = 'التقرير التشغيلي لمنظومة جمع النفايات',
    String languageCode = 'ar',
    bool draft = false,
  }) async {
    await ReportFormat.initialize();
    final s = snapshot ?? await load(user: user);
    final regular = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'),
    );
    final bold = pw.Font.ttf(
      await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'),
    );
    final symbols = pw.Font.ttf(await rootBundle.load('assets/fonts/ReportSymbols.ttf'));
    final selectedMunicipality =
        s.selectedMunicipality ??
        (s.municipalityNames.length == 1 ? s.municipalityNames.first : '');
    final prefs = await ReportBrandingStore.read(
      municipality: selectedMunicipality,
      project: s.selectedCycle ?? '',
      allowLocalMunicipality: false,
      allowLocalCouncil: selectedMunicipality.isNotEmpty,
    );
    pw.ImageProvider? readLogo(String key) {
      final encoded = prefs.getString(key);
      if (encoded == null || encoded.isEmpty) return null;
      try {
        return pw.MemoryImage(base64Decode(encoded));
      } catch (_) {
        return null;
      }
    }

    final municipalityLogo = readLogo('report_municipality_logo_base64');
    final councilLogo = readLogo('report_council_logo_base64');
    final unicefLogo = readLogo('report_unicef_logo_base64');
    final configuredMunicipality =
        prefs.getString('report_municipality_name') ?? '';
    final municipalityName = selectedMunicipality.isNotEmpty
        ? selectedMunicipality
        : configuredMunicipality;
    final councilName = prefs.getString('report_council_name') ?? '';
    final projectName = (s.selectedCycle != null && s.selectedCycle!.isNotEmpty)
        ? s.selectedCycle!
        : (prefs.getString('report_project_name') ?? '');
    final exportTitle =
        (languageCode == 'en' ? _englishReportTitle(title) : title)
            .replaceAll(
              RegExp(r'\s*[—–-]?\s*CleanOps', caseSensitive: false),
              '',
            )
            .trim();
    final doc = pw.Document();
    doc.addPage(
      ReportPdfTemplate(
        draft: draft,
        symbols: symbols,
        regular: regular,
        bold: bold,
        user: user,
        title: exportTitle,
        snapshot: s,
        languageCode: languageCode,
        municipalityName: municipalityName,
        councilName: councilName,
        projectName: projectName,
        municipalityLogo: municipalityLogo,
        councilLogo: councilLogo,
        unicefLogo: unicefLogo,
      ).page(),
    );
    return doc.save();
  }

  Future<String?> exportOperationalPdf({ReportSnapshot? snapshot, AppUser? user, String title = 'التقرير التشغيلي لمنظومة جمع النفايات', String languageCode = 'ar'}) async {
    try {
      final s = snapshot ?? await load(user: user);
      final bytes = await buildOperationalPdfBytes(snapshot: s, user: user, title: title, languageCode: languageCode);
      final file = await savePdfBytes(bytes, 'operational_report_${user?.role ?? 'report'}_${DateTime.now().millisecondsSinceEpoch}.pdf');
      if (user != null) await data.writeAudit(actorId: user.id, operation: 'EXPORT_OPERATIONAL_PDF', targetId: s.reportId, after: {'role': user.role, 'period': s.periodLabel, 'languageCode': languageCode});
      return file;
    } catch (e) {
      throw Exception('فشل إنشاء التقرير PDF: $e');
    }
  }

  List<int> buildOperationalCsvBytes(ReportSnapshot s, {String languageCode = 'ar'}) {
    final en = languageCode == 'en';
    final rows = ReportContent.rows(s, english: en);
    String quote(String value) { final q = String.fromCharCode(34); return q + value.replaceAll(q, q + q) + q; }
    final csv = rows.map((row) => row.map(quote).join(',')).join('\r\n');
    return <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(csv)];
  }

  List<int> buildOperationalExcelBytes(
    ReportSnapshot s, {
    String languageCode = 'ar',
  }) {
    final en = languageCode == 'en';
    final excel = Excel.createExcel();
    final sheet = excel['Report'];
    excel.setDefaultSheet('Report');
    final rows = ReportContent.rows(s, english: en);
    sheet.isRTL = !en;
    sheet.setColumnWidth(0, 42);
    sheet.setColumnWidth(1, 70);
    final metricNames = ReportContent.metrics(s)
        .map((m) => m.label(en))
        .toSet();
    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      CellValue value = TextCellValue(row[1]);
      if (row[0] == (en ? 'Generated at' : 'تاريخ الإصدار') ||
          row[0] == (en ? 'Approved at' : 'تاريخ الاعتماد') && DateTime.tryParse(s.approvalTime ?? '') != null) {
        value = DateTimeCellValue.fromDateTime(
          ReportFormat.localInstant(row[0] == (en ? 'Generated at' : 'تاريخ الإصدار') ? s.generatedAt : DateTime.parse(s.approvalTime!)),
        );
      } else if (metricNames.contains(row[0]) ||
          index > 9 && RegExp(r'^\d+$').hasMatch(row[1])) {
        final number = num.tryParse(row[1]);
        if (number != null)
          value = number == number.roundToDouble()
              ? IntCellValue(number.toInt())
              : DoubleCellValue(number.toDouble());
      }
      sheet.appendRow([TextCellValue(row[0]), value]);
      final cell = sheet.cell(
        CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: index),
      );
      cell.cellStyle = CellStyle(
        textWrapping: TextWrapping.WrapText,
        numberFormat: value is DateTimeCellValue
            ? NumFormat.custom(formatCode: 'dd/mm/yyyy hh:mm')
            : NumFormat.standard_0,
      );
    }
    final bytes = excel.encode();
    if (bytes == null) throw StateError('تعذر إنشاء ملف Excel.');
    // excel 4.x exposes RTL but not frozen panes. Add the standard OOXML pane.
    final archive = ZipDecoder().decodeBytes(bytes);
    final frozen = Archive();
    for (final file in archive.files) {
      if (file.name.startsWith('xl/worksheets/') &&
          file.name.endsWith('.xml')) {
        final xml = XmlDocument.parse(utf8.decode(file.content as List<int>));
        for (final view in xml.findAllElements('sheetView')) {
          view.setAttribute('rightToLeft', en ? '0' : '1');
          view.children.insert(
            0,
            XmlElement(XmlName('pane'), [
              XmlAttribute(XmlName('ySplit'), '1'),
              XmlAttribute(XmlName('topLeftCell'), 'A2'),
              XmlAttribute(XmlName('activePane'), 'bottomLeft'),
              XmlAttribute(XmlName('state'), 'frozen'),
            ]),
          );
        }
        final content = utf8.encode(xml.toXmlString());
        frozen.addFile(ArchiveFile(file.name, content.length, content));
      } else {
        frozen.addFile(file);
      }
    }
    return ZipEncoder().encode(frozen)!;
  }

  Future<String?> exportOperationalCsv({required ReportSnapshot snapshot, required AppUser user, String languageCode = 'ar'}) async {
    final bytes = buildOperationalCsvBytes(snapshot, languageCode: languageCode);
    final path = await saveReportBytes(bytes, 'operational_report_${DateTime.now().millisecondsSinceEpoch}_$languageCode.csv', mimeType: 'text/csv; charset=utf-8');
    await data.writeAudit(actorId: user.id, operation: 'EXPORT_OPERATIONAL_CSV', targetId: snapshot.reportId, after: {'period': snapshot.periodLabel, 'languageCode': languageCode});
    return path;
  }

  Future<String?> exportOperationalExcel({required ReportSnapshot snapshot, required AppUser user, String languageCode = 'ar'}) async {
    final bytes = buildOperationalExcelBytes(snapshot, languageCode: languageCode);
    final path = await saveReportBytes(bytes, 'operational_report_${DateTime.now().millisecondsSinceEpoch}_$languageCode.xlsx', mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    await data.writeAudit(actorId: user.id, operation: 'EXPORT_OPERATIONAL_EXCEL', targetId: snapshot.reportId, after: {'period': snapshot.periodLabel, 'languageCode': languageCode});
    return path;
  }

  String _englishReportTitle(String title) {
    const map = <String, String>{
      'تقرير الغياب والحضور — CleanOps': 'Attendance & Absence Report — CleanOps',
      'تقرير عمليات الترحيل — CleanOps': 'Transport Operations Report — CleanOps',
      'تقرير الحاويات — CleanOps': 'Container Report — CleanOps',
      'تقرير العمل والتشغيل — CleanOps': 'Work & Operations Report — CleanOps',
      'تقرير الدورات — CleanOps': 'Work Cycles Report — CleanOps',
      'تقرير البلديات — CleanOps': 'Municipality Report — CleanOps',
      'تقرير المجموعات — CleanOps': 'Groups Report — CleanOps',
      'التقرير التنفيذي الشامل — CleanOps': 'Executive Summary Report — CleanOps',
    };
    return map[title] ?? title.replaceAll('التقرير التشغيلي لمنظومة جمع النفايات', 'Solid Waste Operations Report');
  }

}

/// Shared by report queries so preview, totals and exported data use one filter.
class ReportRecordFilters {
  static bool matchesSearch(Map<String, dynamic> record, String query) {
    final value = query.trim().toLowerCase();
    if (value.isEmpty) return true;
    return const ['id', 'locationName', 'location', 'street', 'title', 'landfill', 'municipalityName', 'municipality', 'municipalityId', 'groupName', 'groupId']
        .any((key) => '${record[key] ?? ''}'.toLowerCase().contains(value));
  }

  static bool matchesContainerStatus(Map<String, dynamic> record, String status, DateTime now) {
    if (status == 'all') return true;
    if (status != 'stale') return record['status'] == status;
    final raw = record['updatedAt'];
    final updated = raw is Timestamp ? raw.toDate() : raw is DateTime ? raw : DateTime.tryParse('$raw');
    final today = DateTime(now.year, now.month, now.day);
    return updated == null || updated.toLocal().isBefore(today);
  }
}
