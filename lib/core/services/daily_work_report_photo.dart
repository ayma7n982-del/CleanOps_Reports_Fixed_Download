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

class DailyReportPhotoReferences {
  final List<Map<String, dynamic>> photos;
  final bool complete;
  const DailyReportPhotoReferences(this.photos, {required this.complete});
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

  /// Legacy photo documents have parentTripId/userId but no groupId.
  static List<Map<String, dynamic>> verifiedReferences(
    Iterable<Map<String, dynamic>> photos,
    Iterable<Map<String, dynamic>> trips,
  ) {
    final parents = {
      for (final trip in trips)
        if (trip['_entity'] == 'trip' &&
            trip['isDeleted'] != true &&
            TripLifecycle.isCompleted(trip['status']))
          '${trip['id']}': trip,
    };
    final selected = <String, Map<String, dynamic>>{};
    for (final photo in photos) {
      final parent = parents['${photo['parentTripId'] ?? ''}'];
      final url = '${photo['attachmentUrl'] ?? ''}'.trim();
      if (photo['_entity'] != 'trip_photo' ||
          photo['isDeleted'] == true ||
          parent == null ||
          '${parent['supervisorId'] ?? ''}'.isEmpty ||
          photo['userId'] != parent['supervisorId'] ||
          url.isEmpty)
        continue;
      selected[url] = {
        for (final key in [
          'id',
          'parentTripId',
          'attachmentUrl',
          'locationName',
        ])
          if (photo[key] != null) key: photo[key],
        'street': parent['street'] ?? '',
        if (DailyReportData.date(photo['createdAt']) case final at?)
          'createdAt': at.toIso8601String(),
      };
    }
    final rows = selected.values.toList()
      ..sort(
        (a, b) =>
            '${b['createdAt'] ?? ''}'.compareTo('${a['createdAt'] ?? ''}'),
      );
    return rows;
  }

  /// Called with the already scoped group/day/shift trips during submission.
  static Future<DailyReportPhotoReferences> referencesForTrips(
    List<Map<String, dynamic>> source, {
    int limit = 8,
  }) async {
    final trips = source
        .where(
          (r) =>
              r['_entity'] == 'trip' &&
              r['isDeleted'] != true &&
              TripLifecycle.isCompleted(r['status']) &&
              '${r['id'] ?? ''}'.isNotEmpty,
        )
        .toList();
    if (trips.isEmpty)
      return const DailyReportPhotoReferences([], complete: true);
    if (Firebase.apps.isEmpty)
      return const DailyReportPhotoReferences([], complete: false);
    trips.sort(
      (a, b) => '${b['startedAt'] ?? b['createdAt'] ?? ''}'.compareTo(
        '${a['startedAt'] ?? a['createdAt'] ?? ''}',
      ),
    );
    final photos = <Map<String, dynamic>>[];
    var complete = true;
    for (var offset = 0; offset < trips.length; offset += 30) {
      // At most three bounded child queries; a huge day is explicitly partial.
      if (offset >= 90) {
        complete = false;
        break;
      }
      try {
        final snap = await FirebaseFirestore.instance
            .collection('operations')
            .where(
              'parentTripId',
              whereIn: trips
                  .skip(offset)
                  .take(30)
                  .map((r) => '${r['id']}')
                  .toList(),
            )
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 7));
        photos.addAll(
          verifiedReferences(
            snap.docs.map((d) => <String, dynamic>{...d.data(), 'id': d.id}),
            trips,
          ),
        );
        if (photos.length >= limit) break;
      } catch (_) {
        complete = false;
      }
    }
    final expected = trips.fold<int>(
      0,
      (sum, r) =>
          sum + (r['photoCount'] is num ? (r['photoCount'] as num).toInt() : 0),
    );
    if (photos.length < (expected < limit ? expected : limit)) complete = false;
    return DailyReportPhotoReferences(
      photos.take(limit).toList(),
      complete: complete,
    );
  }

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
    var unavailable = snapshot['photosComplete'] == false;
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
        final references = await referencesForTrips(
          trips.values.toList(),
          limit: limit,
        );
        candidates.addAll(references.photos);
        unavailable |= !references.complete;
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
