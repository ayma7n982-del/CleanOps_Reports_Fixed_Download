import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solid_waste_operations/core/services/daily_report_data.dart';
import 'package:solid_waste_operations/core/services/daily_work_report_pdf.dart';
import 'package:solid_waste_operations/core/services/daily_work_report_photo.dart';
import 'package:solid_waste_operations/core/services/report_format.dart';

Map<String, dynamic> sampleReport({
  String id = 'r1',
  String group = 'g1',
  String status = 'approved',
  bool long = false,
}) => {
  'id': id,
  '_entity': 'work_report',
  'recordType': 'daily_work',
  'status': status,
  'workDate': '2026-12-03',
  'groupId': group,
  'groupName': 'مجموعة النظافة $group',
  'shift': 'صباحية',
  'municipalityName': 'بلدية الاختبار',
  'councilName': 'مجلس الخدمات',
  'cycleName': 'الدورة التجريبية',
  'reporterName': 'مشرف الاختبار',
  'approvedAt': '2026-12-03T12:00:00Z',
  'officialReportNumber': '20261203-000001',
  'attendance': 5,
  'absence': 1,
  'specialLeave': 1,
  'sickLeave': 0,
  'otherAbsence': 0,
  'trips': 3,
  'sourceSnapshot': {
    'serverConfirmed': true,
    'needsReview': false,
    'activeTrips': 1,
    'cancelledTrips': 0,
    'attendanceIds': ['$group-a'],
    'tripIds': ['$group-t'],
    'counts': {
      'attendance': 5,
      'absence': 1,
      'specialLeave': 1,
      'sickLeave': 0,
      'otherAbsence': 0,
      'trips': 3,
    },
    'attendanceRows': [
      for (var i = 0; i < 7; i++)
        {
          'workerName': 'عامل اختبار $i',
          'status': i < 5 ? 'present' : 'absent',
          'checkInAt': '2026-12-03T06:00:00Z',
          'checkOutAt': '2026-12-03T12:00:00Z',
        },
    ],
  },
  for (final field in [
    'workTasks',
    'completedWork',
    'workLocations',
    'containerStatus',
    'landfillStatus',
    'problems',
    'suggestions',
  ])
    field: long
        ? '${List.filled(65, 'تنفيذ أعمال النظافة الميدانية ومتابعة المواقع والحاويات وفق خطة العمل اليومية.').join(' ')} END_${field}_COMPLETE'
        : 'توثيق أعمال النظافة الميدانية ومتابعة الحاويات.',
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await ReportFormat.initialize();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  test('regular and bold assets are distinct real Arabic fonts', () {
    final regular = File('assets/fonts/NotoSansArabic-Regular.ttf')
        .readAsBytesSync();
    final bold = File('assets/fonts/NotoSansArabic-Bold.ttf').readAsBytesSync();
    expect(regular, isNot(orderedEquals(bold)));
    expect(regular.length, greaterThan(100000));
  });
  test(
    'snapshot counters win over mutable report values and frozen content wins',
    () {
      final r = sampleReport();
      final saved = DailyReportData.saved({
        ...r,
        'attendance': 999,
        'approvedReportSnapshot': {...r, 'completedWork': 'النص المعتمد'},
      });
      expect(saved['attendance'], 5);
      expect(saved['completedWork'], 'النص المعتمد');
      final missing = DailyReportData.saved({
        ...r,
        'sourceSnapshot': {
          'counts': {'trips': 3},
        },
      });
      expect(missing['attendance'], isNull);
      expect(
        ReportFormat.number(DailyReportData.count(missing['attendance'])),
        '—',
      );
      expect(DailyReportData.complete(missing), isFalse);
    },
  );
  test('municipality aggregate respects day, scope, approval and rejects duplicates', () {
    final r = sampleReport();
    final submitted = sampleReport(id: 'r2', group: 'g2', status: 'submitted');
    final rows = [
      r,
      submitted,
      {...r, 'id': 'foreign', 'municipalityName': 'بلدية أخرى'},
      {...r, 'id': 'old', 'workDate': '2026-12-02'},
      sampleReport(id: 'draft', group: 'g3', status: 'draft'),
    ];
    List<Map<String, dynamic>> select(bool draft) =>
        DailyReportData.municipalityReports(
          rows,
          municipality: 'بلدية الاختبار',
          day: DateTime(2026, 12, 3),
          draft: draft,
        );
    expect(select(false).map((r) => r['id']), ['r1']);
    expect(select(true), hasLength(2));
    expect(DailyReportData.total(select(true), 'attendance'), 10);
    expect(
      () => DailyReportData.municipalityReports(
        [
          r,
          {...r, 'id': 'duplicate'},
        ],
        municipality: 'بلدية الاختبار',
        day: DateTime(2026, 12, 3),
        draft: false,
      ),
      throwsStateError,
    );
    final duplicate = sampleReport(id: 'r3', group: 'g3');
    duplicate['sourceSnapshot'] = {
      ...DailyReportData.snapshot(duplicate),
      'tripIds': ['g1-t'],
    };
    expect(
      () => DailyReportData.municipalityReports(
        [r, duplicate],
        municipality: 'بلدية الاختبار',
        day: DateTime(2026, 12, 3),
        draft: false,
      ),
      throwsStateError,
    );
  });
  test('legacy photos without groupId are linked through verified completed parent trips', () {
    final trips = <Map<String, dynamic>>[
      {
        'id': 't1',
        '_entity': 'trip',
        'groupId': 'g1',
        'status': 'completed',
        'supervisorId': 'u1',
        'street': 'الشارع الرئيسي',
      },
      {
        'id': 'active',
        '_entity': 'trip',
        'groupId': 'g1',
        'status': 'in_progress',
        'supervisorId': 'u1',
      },
    ];
    Map<String, dynamic> photo(String id, String parent, String user) => {
      'id': id,
      '_entity': 'trip_photo',
      'parentTripId': parent,
      'userId': user,
      'attachmentUrl': 'gs://test/$id.jpg',
      'createdAt': '2026-12-03T08:00:00Z',
    };
    final references = DailyWorkReportPhotoSelector.verifiedReferences([
      photo('valid', 't1', 'u1'),
      photo('forged', 't1', 'other'),
      photo('active-photo', 'active', 'u1'),
      photo('foreign', 'foreign-trip', 'u1'),
      {...photo('deleted', 't1', 'u1'), 'isDeleted': true},
    ], trips);
    expect(references, hasLength(1));
    expect(references.single['id'], 'valid');
    expect(references.single['street'], 'الشارع الرئيسي');
  });

  test('formatting uses western digits and Hebron DST for instants', () {
    expect(ReportFormat.date(DateTime(2026, 12, 3)), '03/12/2026');
    expect(
      ReportFormat.dateTime(DateTime.utc(2026, 12, 3, 23)),
      '04/12/2026 01:00',
    );
    expect(ReportFormat.time(DateTime.utc(2026, 7, 3, 12)), '15:00');
    expect(ReportFormat.number(null), '—');
    expect(ReportFormat.number(42), '42');
    expect(ReportFormat.type('work'), 'تقرير العمل');
  });
  test(
    'large images resize, corrupt images are skipped and samples render',
    () async {
      final image = img.Image(width: 4000, height: 3000);
      for (var y = 0; y < image.height; y++) {
        for (var x = 0; x < image.width; x++) {
          image.setPixelRgb(x, y, (x ~/ 16) % 256, (y ~/ 12) % 256, 120);
        }
      }
      final large = Uint8List.fromList(img.encodeJpg(image, quality: 95));
      final compressed = await compressReportPhoto(large);
      expect(compressed, isNotNull);
      final decoded = img.decodeJpg(compressed!)!;
      expect(decoded.width, 1280);
      expect(decoded.height, 960);
      expect(compressed.length, lessThan(large.length));
      expect(await compressReportPhoto(Uint8List.fromList([1, 2, 3])), isNull);
      final photos = [
        for (var i = 0; i < 12; i++)
          DailyWorkReportPhoto(
            compressed,
            'موقع اختبار $i • 08:00 • مجموعة ${i % 4}',
          ),
      ];
      final dir = Directory('build/sample_reports')
        ..createSync(recursive: true);
      Future<void> save(String name, Future<Uint8List> output) async {
        final bytes = await output;
        expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
        expect(bytes.length, lessThanOrEqualTo(10 * 1024 * 1024));
        File('${dir.path}/$name.pdf').writeAsBytesSync(bytes);
      }

      final long = sampleReport(long: true);
      await save(
        'group_long',
        DailyWorkReportPdf.build(long, fieldPhotos: photos.take(6).toList()),
      );
      await save('group_complete',DailyWorkReportPdf.build(sampleReport(),fieldPhotos:photos.take(2).toList()));
      await save('group_long_caption',DailyWorkReportPdf.build(sampleReport(),fieldPhotos:[
        DailyWorkReportPhoto(compressed,'${List.filled(25,'اسم موقع ميداني طويل محفوظ دون قص').join(' ')} CAPTION_COMPLETE_END')
      ]));
      final empty = sampleReport(status: 'draft');
      empty['sourceSnapshot'] = {};
      for (final key in DailyReportData.countKeys) {
        empty.remove(key);
      }
      for (final key in [
        'workTasks',
        'completedWork',
        'workLocations',
        'containerStatus',
        'landfillStatus',
        'problems',
        'suggestions',
      ]) {
        empty.remove(key);
      }
      await save('group_empty', DailyWorkReportPdf.build(empty, draft: true));
      await save(
        'group_draft',
        DailyWorkReportPdf.build(
          sampleReport(status: 'submitted'),
          draft: true,
          fieldPhotos: photos.take(1).toList(),
        ),
      );
      await save(
        'group_corrupt',
        DailyWorkReportPdf.build(
          sampleReport(),
          fieldPhotos: [
            ...photos.take(5),
            DailyWorkReportPhoto(Uint8List.fromList([1, 2, 3]), 'تالفة'),
          ],
        ),
      );
      await save(
        'municipality',
        DailyWorkReportPdf.buildMunicipality(
          reports: [
            for (var i = 0; i < 4; i++) sampleReport(id: 'r$i', group: 'g$i'),
          ],
          municipality: 'بلدية الاختبار',
          day: DateTime(2026, 12, 3),
          draft: false,
          fieldPhotos: photos,
        ),
      );
      await expectLater(
        DailyWorkReportPdf.build(sampleReport(status: 'draft')),
        throwsStateError,
      );
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
