import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'data_service.dart';
import 'daily_report_data.dart';
import 'report_format.dart';
import 'trip_lifecycle.dart';
import 'work_report_summary.dart';

class DailyWorkReportPhoto {
  final Uint8List bytes;
  final String caption;
  const DailyWorkReportPhoto(this.bytes, this.caption);
}

class DailyReportPhotos {
  final List<DailyWorkReportPhoto> photos;
  final int failed;
  final bool unavailable;
  const DailyReportPhotos(
    this.photos, {
    this.failed = 0,
    this.unavailable = false,
  });
}

/// Decode off the UI isolate. A fresh pixel image strips EXIF, including GPS.
Uint8List? _compressPhoto((Uint8List, int) input) {
  try {
    final decoded = img.decodeImage(input.$1);
    if (decoded == null) return null;
    final oriented = img.bakeOrientation(decoded);
    final scaled = oriented.width > 1280 || oriented.height > 1280
        ? img.copyResize(
            oriented,
            width: oriented.width >= oriented.height ? 1280 : null,
            height: oriented.height > oriented.width ? 1280 : null,
          )
        : oriented;
    final clean = img.Image(
      width: scaled.width,
      height: scaled.height,
      numChannels: 3,
    );
    img.compositeImage(clean, scaled);
    return Uint8List.fromList(img.encodeJpg(clean, quality: input.$2));
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> compressReportPhoto(Uint8List bytes, {int quality = 80}) =>
    compute(_compressPhoto, (bytes, quality));

class DailyWorkReportPhotoSelector {
  const DailyWorkReportPhotoSelector._();
  static Future<DailyWorkReportPhoto?> select(
    Map<String, dynamic> report,
    DataService data,
  ) async {
    final batch = await selectMany(report, data, limit: 1);
    return batch.photos.isEmpty ? null : batch.photos.first;
  }

  static Future<DailyReportPhotos> selectMany(
    Map<String, dynamic> raw,
    DataService data, {
    int limit = 8,
  }) async {
    await ReportFormat.initialize();
    final report = DailyReportData.saved(raw);
    final group = '${report['groupId'] ?? ''}'.trim();
    final day = DailyReportData.date(report['workDate']);
    final shift = '${report['shift'] ?? ''}'.trim();
    if (group.isEmpty || day == null || shift.isEmpty)
      return const DailyReportPhotos([]);
    final snapshot = DailyReportData.snapshot(report);
    final candidates = <Map<String, dynamic>>[];
    // Saved references take priority and remain stable after submission/approval.
    for (final source in [
      snapshot['photos'],
      report['photos'],
      report['attachments'],
    ]) {
      if (source is List)
        candidates.addAll(
          source.whereType<Map>().map((r) => Map<String, dynamic>.from(r)),
        );
    }
    final locked =
        DailyReportData.approved(report) || report['status'] == 'submitted';
    var unavailable = false;
    if (!locked && Firebase.apps.isNotEmpty && data.online) {
      try {
        final snap = await FirebaseFirestore.instance
            .collection('operations')
            .where('groupId', isEqualTo: group)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 15));
        final rows = snap.docs
            .map((d) => <String, dynamic>{...d.data(), 'id': d.id})
            .toList();
        final trips = <String, Map<String, dynamic>>{};
        for (final row in rows) {
          final at = DailyReportData.date(
            row['workDate'] ?? row['startedAt'] ?? row['createdAt'],
          );
          if (row['_entity'] == 'trip' &&
              row['isDeleted'] != true &&
              row['shift'] == shift &&
              TripLifecycle.isCompleted(row['status']) &&
              at != null &&
              WorkReportSummary.dayKey(at) == WorkReportSummary.dayKey(day))
            trips['${row['id']}'] = row;
        }
        for (final row in rows) {
          final trip = trips['${row['parentTripId'] ?? ''}'];
          if (row['_entity'] == 'trip_photo' &&
              row['isDeleted'] != true &&
              trip != null &&
              row['userId'] == trip['supervisorId'])
            candidates.add({...row, 'street': trip['street']});
        }
      } catch (_) {
        unavailable = true;
      }
    } else if (locked && snapshot['photos'] is! List) {
      // Legacy snapshots store trip IDs only: do not substitute today's live photos.
      unavailable = true;
    }
    if (Firebase.apps.isEmpty || !data.online) {
      return DailyReportPhotos(
        [],
        failed: candidates.take(limit).length,
        unavailable: candidates.isNotEmpty || unavailable,
      );
    }
    final photos = <DailyWorkReportPhoto>[];
    final seen = <String>{};
    var failed = 0;
    for (final row in candidates) {
      final url = '${row['attachmentUrl'] ?? ''}';
      if (url.isEmpty || !seen.add(url)) continue;
      if (photos.length + failed >= limit) break;
      try {
        final bytes = await FirebaseStorage.instance
            .refFromURL(url)
            .getData(16 * 1024 * 1024)
            .timeout(const Duration(seconds: 8));
        if (bytes == null || bytes.isEmpty) {
          failed++;
          continue;
        }
        final compressed = await compressReportPhoto(bytes);
        if (compressed == null) {
          failed++;
          continue;
        }
        final at = DailyReportData.date(row['createdAt']);
        final location = '${row['street'] ?? row['locationName'] ?? ''}'.trim();
        photos.add(
          DailyWorkReportPhoto(
            compressed,
            [
              location.isEmpty ? 'الموقع غير مسجل' : location,
              at == null ? 'الوقت غير مسجل' : ReportFormat.time(at),
              '${report['groupName'] ?? 'المجموعة غير مسجلة'}',
            ].join(' • '),
          ),
        );
      } catch (_) {
        failed++;
      }
    }
    return DailyReportPhotos(photos, failed: failed, unavailable: unavailable);
  }
}
