import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import '../models/core_models.dart';
import 'config_service.dart';
import 'local_store.dart';
import 'operations_cache_merge.dart';
import 'sos_audience_policy.dart';
import 'workforce_repository.dart';

class DataService extends ChangeNotifier {
  final LocalStore store;
  final ConfigService config;
  final Uuid uuid = const Uuid();
  List<NotificationItem> notifications = [];
  List<ActivityItem> activities = [];
  List<SyncItem> queue = [];
  List<Map<String, dynamic>> operations = [];
  bool online = false, syncing = false;
  /// Whether the last online operations refresh reached its record limit.
  bool operationsCapped = false;
  String lastSync = 'لم تتم المزامنة بعد';
  String lastDataRefresh = '';
  String? lastSyncError;
  final Map<String, String> _emergencySyncErrors = {};

  String? emergencySyncError(String id) => _emergencySyncErrors[id];

  Future<void> retryPendingSync() async {
    final connections = await Connectivity().checkConnectivity();
    online = !connections.contains(ConnectivityResult.none);
    notifyListeners();
    await sync();
  }
  StreamSubscription<List<ConnectivityResult>>? connectivitySub;
  Timer? automaticSyncTimer;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? sosNotificationSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? sosEmergencySub;
  bool _sosInboxRefreshing = false;
  bool _repairingWorkers = false;
  String? _repairedWorkforceUid;
  StreamSubscription<User?>? authNotificationSub;
  final Future<void> Function(SyncItem item, Map<String, dynamic> payload)?
      _syncItemOverride;

  DataService(
    this.store,
    this.config, {
    Future<void> Function(SyncItem item, Map<String, dynamic> payload)?
        syncItemOverride,
  }) : _syncItemOverride = syncItemOverride;

  Future<void> init() async {
    notifications = store.notifications();
    activities = store.activities();
    queue = store.queue();
    operations = store.cachedOperations();
    lastSync = store.lastSync();
    lastDataRefresh = store.lastDataRefresh();
    final c = await Connectivity().checkConnectivity();
    online = !c.contains(ConnectivityResult.none);
    connectivitySub = Connectivity().onConnectivityChanged.listen((v) {
      online = !v.contains(ConnectivityResult.none);
      notifyListeners();
      if (online) {
        unawaited(sync());
        unawaited(refreshOperations());
        unawaited(refreshSosInbox());
      }
    });
    automaticSyncTimer = Timer.periodic(const Duration(seconds: 45), (_) async {
      final connections = await Connectivity().checkConnectivity();
      final nextOnline = !connections.contains(ConnectivityResult.none);
      if (online != nextOnline) {
        online = nextOnline;
        notifyListeners();
      }
      if (!online) return;
      if (!syncing && queue.isNotEmpty) unawaited(sync());
      final lastRefresh = DateTime.tryParse(lastDataRefresh);
      final stale = lastRefresh == null ||
          DateTime.now().difference(lastRefresh) >= const Duration(minutes: 3);
      if (stale) {
        unawaited(refreshOperations());
        unawaited(refreshSosInbox());
      }
    });
    notifyListeners();
    if (Firebase.apps.isNotEmpty) {
      // Subscribe after authentication, including when sign-in happens after init.
      // Reconnect after account changes so stale listeners do not outlive a session.
      authNotificationSub = FirebaseAuth.instance.authStateChanges().listen(
        (account) {
          final previous = sosNotificationSub;
          final previousEmergency = sosEmergencySub;
          if (previous != null) unawaited(previous.cancel());
          if (previousEmergency != null) unawaited(previousEmergency.cancel());
          sosNotificationSub = null;
          sosEmergencySub = null;
          if (account == null) {
            _repairedWorkforceUid = null;
            return;
          }
          unawaited(_subscribeManagementSosFeeds(account.uid));
          if (online) {
            // A queue created while signed out must retry immediately after the
            // real Firebase session becomes available instead of waiting for
            // the periodic retry timer.
            unawaited(sync());
            unawaited(refreshOperations());
          }
          unawaited(refreshSosInbox());
        },
        onError: (Object error) => debugPrint('SOS auth listener failed: $error'),
      );
    }
    if (online) {
      unawaited(sync());
      unawaited(refreshOperations());
      unawaited(refreshSosInbox());
    }
  }

  Future<void> _subscribeManagementSosFeeds(String uid) async {
    try {
      final db = FirebaseFirestore.instance;
      final profile = await db.collection('users').doc(uid).get();
      if (FirebaseAuth.instance.currentUser?.uid != uid ||
          profile.data()?['isActive'] == false ||
          !SosAudiencePolicy.isManagementRole(
              '${profile.data()?['role'] ?? ''}')) return;
      // A supervisor/worker may not query every group's emergency records.
      // Subscribe only for actual management users; Firestore rules still
      // enforce the final read permissions on every snapshot.
      sosNotificationSub = db.collection('operations')
          .where('_entity', isEqualTo: 'notification').snapshots().listen(
        (_) => unawaited(refreshSosInbox()),
        onError: (Object e) => debugPrint('SOS notice listener failed: $e'),
      );
      sosEmergencySub = db.collection('operations')
          .where('_entity', isEqualTo: 'emergency').snapshots().listen(
        (_) => unawaited(refreshSosInbox()),
        onError: (Object e) => debugPrint('SOS emergency listener failed: $e'),
      );
    } catch (error) {
      debugPrint('SOS feed subscription deferred: $error');
    }
  }

  String get automaticSyncStatus {
    if (!online) {
      return queue.isEmpty
          ? 'غير متصل • البيانات المحلية متاحة'
          : 'غير متصل • ' + queue.length.toString() + ' عملية محفوظة وستُزامن تلقائيًا';
    }
    if (syncing) return 'مزامنة تلقائية جارية';
    if (queue.isNotEmpty && lastSyncError != null) {
      return '${queue.length} عملية لم يؤكدها الخادم؛ ستُعاد المحاولة تلقائيًا';
    }
    if (queue.isNotEmpty) {
      return queue.length.toString() + ' عملية بانتظار المزامنة التلقائية';
    }
    final refreshed = DateTime.tryParse(lastDataRefresh);
    if (refreshed == null) return 'متصل • التحديث التلقائي جاهز';
    final age = DateTime.now().difference(refreshed);
    if (age.inMinutes < 1) return 'متصل • البيانات محدثة الآن';
    if (age.inHours < 1) return 'متصل • آخر تحديث قبل ' + age.inMinutes.toString() + ' دقيقة';
    return 'متصل • آخر تحديث قبل ' + age.inHours.toString() + ' ساعة';
  }

  bool get usingCachedData => !online && operations.isNotEmpty;
  @override
  void dispose() {
    connectivitySub?.cancel();
    automaticSyncTimer?.cancel();
    sosNotificationSub?.cancel();
    sosEmergencySub?.cancel();
    authNotificationSub?.cancel();
    super.dispose();
  }

  Future<void> addActivity(String title, String detail, {String level = 'info'}) async {
    final a = ActivityItem(
      id: uuid.v4(),
      title: title,
      detail: detail,
      createdAt: DateTime.now().toIso8601String(),
      level: level,
    );
    activities = [a, ...activities].take(100).toList();
    await store.saveActivities(activities);
    notifyListeners();

    // Persist actual activity events to the shared audit feed. The local history
    // remains usable offline; Firestore's offline persistence sends pending writes
    // when connectivity returns. Never block the user interface on a network write.
    if (Firebase.apps.isNotEmpty) {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid != null && uid.isNotEmpty) {
        unawaited(
          FirebaseFirestore.instance.collection('audit').doc(a.id).set({
            'id': a.id,
            'actorId': uid,
            'operation': a.title,
            'targetId': 'activity:${a.id}',
            'detail': a.detail,
            'level': a.level,
            'createdAt': a.createdAt,
            'timestamp': FieldValue.serverTimestamp(),
            'immutable': true,
            '_entity': 'activity',
          }).catchError((Object error) {
            debugPrint('تعذر حفظ النشاط في Firebase: $error');
          }),
        );
      }
    }
  }

  Future<void> writeAudit({
    required String actorId,
    required String operation,
    required String targetId,
    Map<String, dynamic>? before,
    Map<String, dynamic>? after,
  }) async {
    final payload = {
      'id': uuid.v4(),
      'actorId': actorId,
      'operation': operation,
      'targetId': targetId,
      'before': before ?? {},
      'after': after ?? {},
      'createdAt': DateTime.now().toIso8601String(),
      'immutable': true,
    };
    await enqueue('audit', 'create', payload);
  }

  Future<void> notifyUser(String title, String body, {String level = 'info', String? sourceEntity, String? sourceId}) async {
    final n = NotificationItem(
      id: uuid.v4(),
      sourceEntity: sourceEntity, sourceId: sourceId,
      title: title,
      body: body,
      level: level,
      createdAt: DateTime.now().toIso8601String(),
    );
    notifications = [n, ...notifications].take(100).toList();
    await store.saveNotifications(notifications);
    notifyListeners();
  }

  Future<void> refreshSosInbox() async {
    if (!online || Firebase.apps.isEmpty || _sosInboxRefreshing) return;
    final current = FirebaseAuth.instance.currentUser;
    if (current == null) return;
    _sosInboxRefreshing = true;
    try {
      final db = FirebaseFirestore.instance;
      final profile = await db.collection('users').doc(current.uid).get();
      final role = profile.data()?['role']?.toString() ?? '';
      if (profile.data()?['isActive'] == false ||
          !SosAudiencePolicy.isManagementRole(role)) return;
      var changed = false;

      // Preserve existing explicit, scoped notification delivery.
      final notices = await db.collection('operations')
          .where('_entity', isEqualTo: 'notification').limit(300).get();
      for (final document in notices.docs) {
        final item = document.data();
        if (item['sourceEntity'] != 'emergency' ||
            item['targetRole'] != role ||
            item['targetUserId'] != current.uid) continue;
        final sourceId = '${item['sourceId'] ?? ''}';
        if (notifications.any((n) => n.id == document.id ||
            (sourceId.isNotEmpty && n.id == 'sos-emergency-$sourceId'))) continue;
        notifications = [NotificationItem(
          id: document.id,
          sourceEntity: 'emergency', sourceId: sourceId,
          targetUserId: current.uid, targetRole: role,
          title: '${item['title'] ?? 'SOS'}',
          body: '${item['body'] ?? ''}',
          level: 'urgent',
          createdAt: '${item['createdAt'] ?? ''}',
        ), ...notifications].take(100).toList();
        changed = true;
      }

      // Also surface open emergency records directly to the responsible
      // municipality, council and donor level. Never depend solely on a
      // supervisor reading the coordinator's protected user document.
      final emergencies = await db.collection('operations')
          .where('_entity', isEqualTo: 'emergency').limit(300).get();
      for (final doc in emergencies.docs) {
        final item = doc.data();
        if (!SosAudiencePolicy.canSeeEmergency(
            role: role, uid: current.uid, emergency: item)) continue;
        final inboxId = 'sos-emergency-${doc.id}';
        if (notifications.any((n) =>
            n.id == inboxId || n.id == '${doc.id}_L2' ||
            n.id == '${doc.id}_L3' || n.id == '${doc.id}_UNICEF')) continue;
        final location = '${item['street'] ?? 'موقع غير محدد'}';
        final latitude = item['latitude'];
        final longitude = item['longitude'];
        final gps = latitude is num && longitude is num
            ? ' • GPS: $latitude, $longitude' : '';
        notifications = [NotificationItem(
          id: inboxId,
          sourceEntity: 'emergency', sourceId: doc.id,
          targetUserId: current.uid, targetRole: role,
          title: 'بلاغ SOS عاجل',
          body: 'الموقع: $location$gps • ${item['status'] ?? 'urgent'}',
          level: 'urgent',
          createdAt: '${item['createdAt'] ?? ''}',
        ), ...notifications].take(100).toList();
        changed = true;
      }
      if (changed) {
        await store.saveNotifications(notifications);
        notifyListeners();
      }
    } catch (error) {
      debugPrint('SOS inbox refresh failed; local inbox retained: $error');
    } finally {
      _sosInboxRefreshing = false;
    }
  }

  Future<void> markRead(String id) async {
    notifications = notifications.map((n) => n.id == id ? n.copyWith(read: true) : n).toList();
    await store.saveNotifications(notifications);
    notifyListeners();
  }

  /// Converts Firestore and Dart values to JSON-safe primitives before placing
  /// operations in the offline queue. Firestore Timestamp/GeoPoint values can be
  /// present in imported or edited records and jsonEncode cannot encode them by default.
  dynamic _toJsonSafe(dynamic value) {
    if (value == null || value is String || value is bool || value is num) return value;
    if (value is Timestamp) return value.toDate().toIso8601String();
    if (value is DateTime) return value.toIso8601String();
    if (value is GeoPoint) return <String, dynamic>{'latitude': value.latitude, 'longitude': value.longitude};
    if (value is DocumentReference) return value.path;
    if (value is Map) {
      return value.map((key, item) => MapEntry('$key', _toJsonSafe(item)));
    }
    if (value is Iterable) return value.map(_toJsonSafe).toList();
    // Preserve useful diagnostics without allowing an unsupported object to abort
    // an otherwise valid offline-first operation.
    return value.toString();
  }

  /// Block competing offline redirects of the same cart until the first move
  /// is confirmed by Firestore. Separate collections may reuse document IDs.
  bool hasPendingCartRedirect(String cartId, String cartCollection) {
    for (final item in queue) {
      if (item.entity != 'cart_redirect') continue;
      try {
        final value = jsonDecode(item.payload);
        if (value is Map &&
            '${value['cartId'] ?? ''}' == cartId &&
            '${value['cartCollection'] ?? ''}' == cartCollection) {
          return true;
        }
      } catch (_) {
        // A malformed unrelated queued record must not block this cart.
      }
    }
    return false;
  }

  /// Camera and recorder paths may live in a temporary directory that the OS
  /// clears before connectivity returns. Retain a durable copy for queued work.
  Future<void> _preserveOfflineAttachment(
      Map<String, dynamic> payload, String queueId) async {
    final path = payload['localAttachmentPath']?.toString() ?? '';
    if (path.isEmpty) return;
    final source = File(path);
    if (!await source.exists()) {
      throw StateError('لا يمكن حفظ العملية: ملف المرفق غير موجود على الهاتف.');
    }
    final directory = Directory(
        '${(await getApplicationSupportDirectory()).path}/offline_attachments');
    await directory.create(recursive: true);
    final extension = payload['attachmentType'] == 'audio' ? 'm4a' : 'jpg';
    final stored = await source.copy('${directory.path}/$queueId.$extension');
    payload['localAttachmentPath'] = stored.path;
  }

  bool hasPendingEmergencyCreation(String id) {
    for (final item in queue) {
      if (item.entity != 'emergency' || item.operation != 'create') continue;
      try {
        final payload = jsonDecode(item.payload);
        if (payload is Map && '${payload['id']}' == id) return true;
      } catch (_) {
        // Leave corrupted items to the normal queue diagnostics.
      }
    }
    return false;
  }

  bool hasPendingEmergencyAction(String id) {
    final uid = Firebase.apps.isNotEmpty
        ? FirebaseAuth.instance.currentUser?.uid : null;
    for (final item in queue) {
      if (item.entity != 'emergency' ||
          (item.ownerUid != null && item.ownerUid != uid)) continue;
      try {
        final payload = jsonDecode(item.payload);
        if (payload is Map && '${payload['id']}' == id) return true;
      } catch (_) {
        // Invalid queued entries are left for explicit sync diagnostics.
      }
    }
    return false;
  }

  /// Prevent two locally pending, mutually exclusive machine assignments.
  bool hasPendingEquipmentDispatch(String equipmentId) {
    for (final item in queue) {
      if (item.entity != 'equipment_dispatch' &&
          item.entity != 'equipment_return') continue;
      try {
        final payload = jsonDecode(item.payload);
        if (payload is Map &&
            '${payload['equipmentId'] ?? ''}' == equipmentId) return true;
      } catch (_) {
        // Invalid unrelated entries must not block other equipment.
      }
    }
    return false;
  }

  static bool _reportEntity(String entity) => entity == 'report_approval' || entity == 'work_report';

  Future<void> _cacheOperations(int limit) {
    // Retain previously downloaded approvals when the general offline cache rolls over.
    final rows = [
      ...operations.take(limit),
      ...operations.skip(limit).where((row) => (row['reportKind'] ?? row['_entity']) == 'report_approval'),
    ];
    return store.saveCachedOperations([for (final row in rows) Map<String,dynamic>.from(_toJsonSafe(row) as Map)]);
  }

  SyncItem? pendingReport(String id) {
    for (final item in queue) {
      if (!_reportEntity(item.entity)) continue;
      if (Firebase.apps.isNotEmpty && item.ownerUid != null && item.ownerUid != FirebaseAuth.instance.currentUser?.uid) continue;
      if (item.reportId == id || (item.reportId == null && (jsonDecode(item.payload) as Map)['id'] == id)) return item;
    }
    return null;
  }

  Future<void> refreshReportArchive(AppUser user) async {
    if (!online || Firebase.apps.isEmpty) return;
    Query<Map<String,dynamic>> query = FirebaseFirestore.instance.collection('operations')
        .where('reportKind', isEqualTo: 'report_approval');
    switch (user.role) {
      case 'municipality_coordinator':
        query = query.where('municipalityCoordinatorId', isEqualTo: user.id);
        break;
      case 'jsc_coordinator':
        if (['', 'all', 'assigned_only'].contains(user.scope.trim())) return;
        query = query.where('councilName', isEqualTo: user.scope.trim());
        break;
      case 'donor_manager':
        query = query.where('status', whereIn: ['approved','closed']);
        break;
      default: return;
    }
    try {
      final result = await query.get(const GetOptions(source: Source.server));
      if (FirebaseAuth.instance.currentUser?.uid != user.id) return;
      operations = _mergeOperations([for (final d in result.docs) {...Map<String,dynamic>.from(_toJsonSafe(d.data()) as Map), 'id':d.id}], operations);
      await _cacheOperations(operations.length);
      notifyListeners();
    } catch (e) {
      debugPrint('Could not refresh report archive: $e');
    }
  }

  Future<void> dismissReportError(SyncItem item) async {
    if (item.reportError == null || !_reportEntity(item.entity)) return;
    final actor = FirebaseAuth.instance.currentUser?.uid;
    if (actor == null || (item.ownerUid != null && item.ownerUid != actor)) return;
    final id = (jsonDecode(item.payload) as Map)['id'] as String;
    // Restore the server version before removing the block on export or review.
    final doc = await FirebaseFirestore.instance.collection('operations').doc(id)
        .get(const GetOptions(source: Source.server));
    if (FirebaseAuth.instance.currentUser?.uid != actor) return;
    operations = operations.where((r) => r['id'] != id).toList();
    if (doc.exists) operations.add({...Map<String,dynamic>.from(_toJsonSafe(doc.data()) as Map), 'id': id});
    await _cacheOperations(operations.length);
    queue = queue.where((q) => q.id != item.id).toList();
    await store.saveQueue(queue);
    notifyListeners();
  }

  Future<void> enqueue(String entity, String operation, Map<String, dynamic> payload) async {
    final safePayload = Map<String, dynamic>.from(_toJsonSafe(payload) as Map);
    final queueId = uuid.v4();
    await _preserveOfflineAttachment(safePayload, queueId);
    if (_reportEntity(entity)) {
      final pending = pendingReport('${safePayload['id']}');
      // A local daily draft may be edited before its initial creation synchronizes.
      final draftEdit = entity == 'work_report' && operation == 'update' &&
          safePayload['contentEditedAt'] != null && ['draft','needs_edits'].contains(safePayload['status']);
      if (pending != null && (!draftEdit || pending.reportError != null)) {
        throw StateError('يوجد إجراء سابق لهذا التقرير. انتظر المزامنة أو راجع سبب الرفض.');
      }
    }
    final item = SyncItem(
      id: queueId,
      reportId: _reportEntity(entity) ? safePayload['id']?.toString() : null,
      ownerUid: Firebase.apps.isNotEmpty
          ? FirebaseAuth.instance.currentUser?.uid : null,
      entity: entity,
      operation: operation,
      payload: jsonEncode(safePayload),
      createdAt: DateTime.now().toIso8601String(),
    );
    queue = [...queue, item];
    await store.saveQueue(queue);
    final deferReport = _reportEntity(entity) && operation == 'update' &&
        (entity == 'report_approval' || safePayload['_expectedRevision'] != null || safePayload['status'] == 'submitted');
    if (!deferReport && entity != 'cart_redirect' && entity != 'equipment_dispatch' &&
        entity != 'equipment_return') {
      _applyLocalOperation(entity == 'attendance_checkout' ? 'attendance' : entity, operation, safePayload);
    }
    notifyListeners();
    if (online) unawaited(sync());
  }

  Future<List<Map<String, dynamic>>> refreshOperations({int limit = 1000}) async {
    if (!online || Firebase.apps.isEmpty) return operations;
    try {
      // Workers and supervisors are only authorized to query their own group's
      // operations. A global list query fails completely under Firestore rules.
      final account = FirebaseAuth.instance.currentUser;
      if (account == null) return operations;
      final cached = store.cachedUser();
      String role = cached?.id == account.uid ? cached!.role : '';
      String groupId = cached?.id == account.uid ? (cached!.groupId ?? '') : '';
      if (role.isEmpty) {
        final profile = await FirebaseFirestore.instance.collection('users')
            .doc(account.uid).get(const GetOptions(source: Source.server));
        role = '${profile.data()?['role'] ?? ''}';
        groupId = '${profile.data()?['groupId'] ?? ''}';
      }
      if (role == 'worker' || role == 'group_supervisor') {
        if (groupId.isEmpty) return operations;
      } else if (!const ['municipality_coordinator', 'jsc_coordinator',
                   'donor_manager'].contains(role)) {
        return operations;
      }
      if (role == 'municipality_coordinator' && !_repairingWorkers &&
          _repairedWorkforceUid != account.uid) {
        _repairingWorkers = true;
        try {
          await WorkforceRepository(FirebaseFirestore.instance)
              .repairManagedWorkers(account.uid);
          if (FirebaseAuth.instance.currentUser?.uid == account.uid) {
            _repairedWorkforceUid = account.uid;
          }
        } catch (error) {
          debugPrint('Legacy worker repair deferred; will retry automatically: $error');
        } finally {
          _repairingWorkers = false;
        }
      }
      // Read in bounded pages: a single limit(1000) silently omitted older
      // records and made long-cycle report totals incomplete.
      final boundedLimit = limit.clamp(1, 10000).toInt();
      const pageSize = 400;
      final loaded = <Map<String, dynamic>>[];
      QueryDocumentSnapshot<Map<String, dynamic>>? lastDocument;
      bool hasMore = false;
      do {
        final requested = (boundedLimit - loaded.length).clamp(1, pageSize).toInt();
        Query<Map<String, dynamic>> page = FirebaseFirestore.instance
            .collection('operations');
        if (role == 'worker' || role == 'group_supervisor') {
          page = page.where('groupId', isEqualTo: groupId);
        }
        page = page.orderBy(FieldPath.documentId).limit(requested);
        if (lastDocument != null) page = page.startAfterDocument(lastDocument);
        final snapshot = await page.get(const GetOptions(source: Source.server));
        for (final doc in snapshot.docs) {
          loaded.add({...doc.data(), 'id': doc.id});
        }
        if (snapshot.docs.isNotEmpty) lastDocument = snapshot.docs.last;
        hasMore = snapshot.docs.length == requested;
        if (!hasMore) break;
      } while (loaded.length < boundedLimit);
      operationsCapped = hasMore && loaded.length >= boundedLimit;
      operations = _mergeOperations(loaded, operations);
      await _cacheOperations(boundedLimit);
      lastDataRefresh = DateTime.now().toIso8601String();
      await store.saveLastDataRefresh(lastDataRefresh);
      notifyListeners();
    } catch (e) {
      debugPrint('Operations refresh failed; keeping local cache: $e');
    }
    return operations;
  }

  List<Map<String, dynamic>> _mergeOperations(
    List<Map<String, dynamic>> remote,
    List<Map<String, dynamic>> local,
  ) {
    final pendingIds = <String>{};
    for (final item in queue) {
      if (item.entity == 'audit' || item.entity == 'notification' ||
          item.entity == 'cart_redirect' ||
          item.entity == 'equipment_dispatch' ||
          item.entity == 'equipment_return') continue;
      try {
        final payload = jsonDecode(item.payload);
        if (payload is! Map) continue;
        final id = '${payload['id'] ?? ''}'.trim();
        if (id.isNotEmpty) pendingIds.add(id);
      } catch (_) {
        // An invalid pending record cannot overwrite a confirmed server value.
      }
    }
    return OperationsCacheMerge.merge(
      remote, local, pendingIds: pendingIds,
    );
  }

  void _applyLocalOperation(String entity, String operation, Map<String, dynamic> payload) {
    if (entity == 'audit' || entity == 'notification') return;
    final id = '${payload['id'] ?? ''}';
    if (id.isEmpty) return;
    if (operation == 'delete' || operation == 'soft_delete') {
      operations = operations.map((e) => '${e['id']}' == id
          ? {...e, ...payload, '_entity': entity, 'isDeleted': true}
          : e).toList();
      return;
    }
    final next = {...payload, '_entity': entity};
    final index = operations.indexWhere((e) => '${e['id']}' == id);
    if (index >= 0) {
      if (_reportEntity(entity) && payload['revision'] is int &&
          (operations[index]['revision'] as int? ?? 0) > (payload['revision'] as int)) return;
      operations = [...operations]..[index] = {...operations[index], ...next};
    } else {
      operations = _mergeOperations([next], operations);
    }
    unawaited(_cacheOperations(1000));
  }

  /// Reflect a server-confirmed cart move in local caches. Pending moves never
  /// alter the assigned group, and no synthetic cart_redirect operation is shown.
  Future<void> _applyConfirmedCartRedirect(
    Map<String, dynamic> payload, {
    required String? coordinatorId,
  }) async {
    final cartId = '${payload['cartId'] ?? ''}';
    final destinationId = '${payload['toGroupId'] ?? ''}';
    final collection = '${payload['cartCollection'] ?? ''}';
    if (cartId.isEmpty || destinationId.isEmpty) {
      throw StateError('Confirmed cart redirect has missing identifiers.');
    }
    if (collection == 'operations') {
      operations = operations.map((entry) =>
          '${entry['id']}' == cartId && entry['_entity'] != 'cart_redirect'
              ? {...entry, 'groupId': destinationId}
              : entry).toList();
    } else if (collection == 'equipment') {
      // Never write another coordinator's scoped cart cache on account changes.
      if (coordinatorId != null &&
          coordinatorId.isNotEmpty &&
          coordinatorId == '${payload['municipalityCoordinatorId'] ?? ''}') {
        final cached = store.cachedEquipmentCarts(coordinatorId);
        await store.saveCachedEquipmentCarts(coordinatorId, cached.map((entry) =>
            '${entry['id']}' == cartId
                ? {...entry, 'groupId': destinationId}
                : entry).toList());
      }
    } else {
      throw StateError('Unknown cart collection in confirmed redirect.');
    }
    operations = operations.where((entry) =>
        !(entry['_entity'] == 'cart_redirect' &&
          '${entry['id']}' == '${payload['id']}')).toList();
    await _cacheOperations(1000);
    notifyListeners();
  }

  Future<void> _uploadAttachment(Map<String, dynamic> payload, String fallbackOperationId) async {
    if ('${payload['attachmentUrl'] ?? ''}'.isNotEmpty) return;
    final localPath = '${payload['localAttachmentPath'] ?? ''}';
    if (localPath.isEmpty) return;
    final file = File(localPath);
    if (!await file.exists()) {
      throw StateError('المرفق المحلي مفقود؛ العملية محفوظة بانتظار استعادة الملف.');
    }
    final kind = '${payload['attachmentType'] ?? ''}';
    final userId = FirebaseAuth.instance.currentUser?.uid;
    if (userId == null || userId.isEmpty) {
      throw StateError('يلزم تسجيل الدخول قبل رفع المرفق؛ العملية محفوظة للمزامنة لاحقًا.');
    }
    final operationId = '${payload['id'] ?? fallbackOperationId}';
    if (operationId.isEmpty) {
      throw StateError('لا يمكن رفع مرفق دون معرّف العملية.');
    }
    late final String url;
    if (kind == 'audio') {
      final ref = FirebaseStorage.instance.ref('audio/$userId/$operationId/emergency.m4a');
      await ref.putFile(file, SettableMetadata(contentType: 'audio/mp4'));
      url = await ref.getDownloadURL();
    } else {
      // A fixed object path makes retries idempotent instead of creating duplicates.
      final ref = FirebaseStorage.instance.ref('photos/$userId/$operationId/attachment.jpg');
      await ref.putFile(file, SettableMetadata(contentType: 'image/jpeg'));
      url = await ref.getDownloadURL();
    }
    payload['attachmentUrl'] = url;
    payload.remove('attachmentWarning');
    // Keep localAttachmentPath until the Firestore write is confirmed.
  }

  Future<void> sync() async {
    if (!online || syncing || queue.isEmpty ||
        (Firebase.apps.isEmpty && _syncItemOverride == null)) {
      return;
    }
    // Signed-out devices must not upload queued records under a future account.
    final currentUid = _syncItemOverride == null
        ? FirebaseAuth.instance.currentUser?.uid : null;
    if (_syncItemOverride == null && currentUid == null) return;
    syncing = true;
    lastSyncError = null;
    notifyListeners();
    var completed = 0;
    final batch = List<SyncItem>.from(queue);
    final batchIds = batch.map((item) => item.id).toSet();

    try {
      for (final item in batch) {
        // Stop the previous account's sync immediately after an auth switch.
        if (_syncItemOverride == null &&
            FirebaseAuth.instance.currentUser?.uid != currentUid) break;
        // Retain records for a different account; its own session will retry.
        if (_syncItemOverride == null && item.ownerUid != null &&
            item.ownerUid != currentUid) continue;
        if (item.reportError != null) continue;
        if (_reportEntity(item.entity) && pendingReport('${(jsonDecode(item.payload) as Map)['id']}')?.id != item.id) continue;
        try {
          final payload = Map<String, dynamic>.from(jsonDecode(item.payload));

          // Do not deliver SOS notifications before the actual emergency
          // record has been accepted by Firebase. A failed SOS creation must
          // not leave orphan notifications claiming the incident was sent.
          if (item.entity == 'notification' &&
              payload['sourceEntity'] == 'emergency' &&
              hasPendingEmergencyCreation('${payload['sourceId'] ?? ''}')) {
            continue;
          }

          // Deterministic test seam for the complete offline -> online queue
          // lifecycle. Production never supplies this override.
          if (_syncItemOverride != null) {
            await _syncItemOverride!(item, payload);
            if (item.entity == 'emergency') _emergencySyncErrors.remove('${payload['id']}');
            completed++;
            if (item.entity == 'cart_redirect') {
              await _applyConfirmedCartRedirect(
                payload,
                coordinatorId: '${payload['municipalityCoordinatorId'] ?? ''}',
              );
            } else if (item.entity != 'equipment_dispatch' &&
                item.entity != 'equipment_return') {
              _applyLocalOperation(
                item.entity == 'attendance_checkout' ? 'attendance' : item.entity,
                item.operation,
                payload,
              );
            }
            queue = queue.where((e) => e.id != item.id).toList();
            await store.saveQueue(queue);
            continue;
          }

          final attachmentPath = payload['localAttachmentPath']?.toString();
          if (attachmentPath != null && attachmentPath.isNotEmpty) {
            await _uploadAttachment(payload, item.id);
            // Persist the successful upload before attempting the Firestore write.
            // After an app restart, retrying won't re-upload the same attachment.
            queue = queue.map((queued) => queued.id == item.id
                ? SyncItem(id: queued.id, entity: queued.entity,
                    operation: queued.operation, payload: jsonEncode(payload),
                    createdAt: queued.createdAt, retryCount: queued.retryCount,
                    ownerUid: queued.ownerUid)
                : queued).toList();
            await store.saveQueue(queue);
          }
          if (_syncItemOverride == null &&
              FirebaseAuth.instance.currentUser?.uid != currentUid) {
            throw StateError('تغير الحساب أثناء المزامنة؛ ستُستأنف للحساب الصحيح.');
          }
          final cloudPayload = Map<String, dynamic>.from(payload)
            ..remove('localAttachmentPath')
            ..remove('attachmentType')
            ..remove('_trackStatus');

          final collection = item.entity == 'audit' ? 'audit' : (item.entity == 'container' ? 'containers' : 'operations');
          final docId = payload['id']?.toString() ?? item.id;
          final ref = FirebaseFirestore.instance.collection(collection).doc(docId);

          if (item.entity == 'audit') {
            await ref.set({
              ...cloudPayload,
              'timestamp': FieldValue.serverTimestamp(),
              'immutable': true,
              '_entity': item.entity
            });
          } else if (item.entity == 'container') {
            // Containers have their own Firestore collection and strict field-level rules.
            // Do not inject the generic _entity marker into this collection.
            final db = FirebaseFirestore.instance;
            if (item.operation == 'create') {
              // Own-group container creation is authorized without reading a
              // nonexistent document; no status interval exists yet.
              await ref.set({...cloudPayload, 'updatedAt': FieldValue.serverTimestamp(),
                if (cloudPayload['status'] == 'full') 'fullSince': FieldValue.serverTimestamp()},
                SetOptions(merge: true));
            } else {
            await db.runTransaction((tx) async {
              final current = await tx.get(ref);
              final before = current.data();
              final eventRef = ref.collection('status_events').doc(item.id);
              final event = payload['_trackStatus'] == true && before != null ?
                  await tx.get(eventRef) : null;
              // A retry must never replay an older status over a newer one.
              if (event?.exists == true) return;
              final status = cloudPayload['status'];
              final track = payload['_trackStatus'] == true && before != null && const ['empty', 'partial', 'full'].contains(status) &&
                  (before['status'] != status || (status == 'full' && before['fullSince'] == null));
              tx.set(ref, {
                ...cloudPayload,
                'updatedAt': FieldValue.serverTimestamp(),
                if (track) 'fullSince': status == 'full' ? FieldValue.serverTimestamp() : null,
                if (track) 'lastStatusEventId': item.id,
              }, SetOptions(merge: true));
              if (track) {
                tx.set(eventRef, {
                  'containerId': docId, 'status': status,
                  'previousStatus': before['status'],
                  'groupId': cloudPayload['groupId'],
                  'municipalityId': cloudPayload['municipalityId'],
                  'createdBy': FirebaseAuth.instance.currentUser!.uid,
                  'at': FieldValue.serverTimestamp(),
                });
              }
            });
            }
          } else if (item.entity == 'cart_redirect') {
            final actorId = FirebaseAuth.instance.currentUser?.uid ?? '';
            final cartId = '${payload['cartId'] ?? ''}'.trim();
            final cartCollection = '${payload['cartCollection'] ?? ''}'.trim();
            final fromGroupId = '${payload['fromGroupId'] ?? ''}'.trim();
            final toGroupId = '${payload['toGroupId'] ?? ''}'.trim();
            if (actorId.isEmpty || cartId.isEmpty ||
                !const ['operations', 'equipment'].contains(cartCollection) ||
                fromGroupId.isEmpty || toGroupId.isEmpty || fromGroupId == toGroupId) {
              throw StateError('بيانات إعادة توجيه الكارة غير مكتملة.');
            }
            final db = FirebaseFirestore.instance;
            final cartRef = db.collection(cartCollection).doc(cartId);
            final fromRef = db.collection('operations').doc(fromGroupId);
            final toRef = db.collection('operations').doc(toGroupId);
            final logRef = db.collection('operations').doc(docId);
            await db.runTransaction((tx) async {
              final existing = await tx.get(logRef);
              if (existing.exists) {
                final data = existing.data();
                final sameRequest = data?['_entity'] == 'cart_redirect' &&
                    data?['cartId'] == cartId &&
                    data?['fromGroupId'] == fromGroupId &&
                    data?['toGroupId'] == toGroupId &&
                    data?['requestedBy'] == actorId &&
                    data?['status'] == 'applied';
                if (!sameRequest) {
                  throw StateError('معرّف طلب إعادة التوجيه مستخدم لعملية أخرى.');
                }
                return;
              }

              final snapshots = await Future.wait([
                tx.get(cartRef),
                tx.get(fromRef),
                tx.get(toRef),
              ]);
              final cart = snapshots[0].data();
              final fromGroup = snapshots[1].data();
              final toGroup = snapshots[2].data();
              if (cart == null || fromGroup == null || toGroup == null) {
                throw StateError('تعذر العثور على الكارة أو إحدى المجموعتين.');
              }
              if (fromGroup['_entity'] != 'group' || toGroup['_entity'] != 'group' ||
                  fromGroup['municipalityCoordinatorId'] != actorId ||
                  toGroup['municipalityCoordinatorId'] != actorId ||
                  cart['municipalityCoordinatorId'] != actorId ||
                  cart['isDeleted'] == true) {
                throw StateError('الكارة أو المجموعات خارج نطاق البلدية.');
              }
              if ('${cart['groupId'] ?? ''}' != fromGroupId) {
                throw StateError('تغير تخصيص الكارة قبل المزامنة؛ حدّث البيانات وأعد المحاولة.');
              }
              final cartEntity = cartCollection == 'equipment'
                  ? 'equipment'
                  : '${cart['_entity'] ?? payload['cartEntity'] ?? ''}';
              tx.update(cartRef, {
                'groupId': toGroupId,
                'updatedBy': actorId,
                'updatedAt': FieldValue.serverTimestamp(),
                'lastRedirectRequestId': docId,
              });
              tx.set(logRef, {
                ...cloudPayload,
                'id': docId,
                '_entity': 'cart_redirect',
                'cartId': cartId,
                'cartEntity': cartEntity,
                'cartCollection': cartCollection,
                'fromGroupId': fromGroupId,
                'toGroupId': toGroupId,
                'municipalityCoordinatorId': actorId,
                'requestedBy': actorId,
                'status': 'applied',
                'updatedAt': FieldValue.serverTimestamp(),
              });
            });
          } else if (item.entity == 'emergency' &&
              const ['sos_acknowledge', 'sos_close', 'sos_refer', 'sos_secure', 'sos_reopen'].contains(item.operation)) {
            // Update only fields permitted by validSosAcknowledgment in Firestore rules.
            // Never merge an entire cached SOS document into the remote record.
            final existing = await ref.get(const GetOptions(source: Source.server));
            if (!existing.exists || existing.data()?['_entity'] != 'emergency') {
              throw StateError('بلاغ SOS غير موجود على الخادم.');
            }
            final current = existing.data()!;
            if (item.operation == 'sos_acknowledge') {
              if (current['acknowledged'] == true &&
                  const ['acknowledged', 'resolved', 'closed'].contains(current['status'])) {
                // Already acknowledged by an authorized coordinator on the server.
              } else if (current['status'] == 'urgent' &&
                  current['acknowledged'] == false) {
                await ref.update({
                  'acknowledged': true,
                  'acknowledgedBy': cloudPayload['acknowledgedBy'],
                  'acknowledgedAt': cloudPayload['acknowledgedAt'],
                  'status': 'acknowledged',
                  'updatedAt': cloudPayload['updatedAt'],
                });
              } else {
                throw StateError('تغيرت حالة بلاغ SOS قبل تأكيد الاستلام.');
              }
            } else if (item.operation == 'sos_close') {
              if (current['status'] == 'closed' &&
                  current['closedBy'] == cloudPayload['closedBy'] &&
                  current['resolutionNote'] == cloudPayload['resolutionNote']) {
                // Idempotent retry after a confirmed remote close.
              } else if (current['acknowledged'] == true &&
                  const ['acknowledged', 'resolved', 'reopened'].contains(current['status'])) {
                await ref.update({
                  'status': 'closed',
                  'acknowledged': true,
                  'closedBy': cloudPayload['closedBy'],
                  'closedAt': cloudPayload['closedAt'],
                  'resolutionNote': cloudPayload['resolutionNote'],
                  'updatedAt': cloudPayload['updatedAt'],
                });
              } else {
                throw StateError('لا يمكن إغلاق بلاغ SOS قبل تأكيد الاستلام.');
              }
            } else if (item.operation == 'sos_refer') {
              if (current['referralDestination'] == 'هندسة المتفجرات' &&
                  current['referredBy'] == cloudPayload['referredBy']) {
                // The first successful attempt is already recorded.
              } else if (const ['urgent', 'acknowledged', 'resolved', 'secured']
                  .contains(current['status'])) {
                await ref.update({
                  'referredBy': cloudPayload['referredBy'],
                  'referredAt': cloudPayload['referredAt'],
                  'referralDestination': 'هندسة المتفجرات',
                  'updatedAt': cloudPayload['updatedAt'],
                });
              } else {
                throw StateError('حالة بلاغ SOS لا تسمح بإحالته.');
              }
            } else if (item.operation == 'sos_secure') {
              if (current['status'] == 'secured' &&
                  current['eodReference'] == cloudPayload['eodReference'] &&
                  current['securedBy'] == cloudPayload['securedBy']) {
                // Idempotent retry after a confirmed server write.
              } else if (current['acknowledged'] == true &&
                  const ['acknowledged', 'resolved'].contains(current['status']) &&
                  current['referralDestination'] == 'هندسة المتفجرات') {
                final eodOfficer = '${cloudPayload['eodOfficer'] ?? ''}'.trim();
                final eodReference = '${cloudPayload['eodReference'] ?? ''}'.trim();
                final securityNote = '${cloudPayload['securityNote'] ?? ''}'.trim();
                if (eodOfficer.isEmpty || eodReference.isEmpty ||
                    securityNote.isEmpty) {
                  throw StateError('إفادة الجهة المختصة غير مكتملة.');
                }
                await ref.update({
                  'status': 'secured',
                  'securedBy': cloudPayload['securedBy'],
                  'securedAt': cloudPayload['securedAt'],
                  'eodOfficer': eodOfficer,
                  'eodReference': eodReference,
                  'securityNote': securityNote,
                  'updatedAt': cloudPayload['updatedAt'],
                });
              } else {
                throw StateError('لا يجوز اعتبار الموقع مؤمنًا دون إفادة الجهة المختصة وإحالة موثقة.');
              }
            } else if (item.operation == 'sos_reopen') {
              if (current['status'] == 'reopened' &&
                  current['reopenedBy'] == cloudPayload['reopenedBy']) {
                // Idempotent retry of a previously saved transition.
              } else if (current['status'] == 'secured' &&
                  current['acknowledged'] == true) {
                await ref.update({
                  'status': 'reopened',
                  'reopenedBy': cloudPayload['reopenedBy'],
                  'reopenedAt': cloudPayload['reopenedAt'],
                  'updatedAt': cloudPayload['updatedAt'],
                });
              } else {
                throw StateError('لم يتم تأمين الموقع أو تأكيد استلام البلاغ.');
              }
            }
          } else if (item.entity == 'equipment_dispatch' &&
              item.operation == 'dispatch') {
            final actorId = FirebaseAuth.instance.currentUser?.uid ?? '';
            final equipmentId = '${payload['equipmentId'] ?? ''}'.trim();
            final municipality = '${payload['municipality'] ?? ''}'.trim();
            if (actorId.isEmpty || equipmentId.isEmpty || municipality.isEmpty ||
                payload['requestedBy'] != actorId) {
              throw StateError('طلب توجيه الآلية غير مكتمل أو يخص حسابًا آخر.');
            }
            final db = FirebaseFirestore.instance;
            final equipmentRef = db.collection('equipment').doc(equipmentId);
            await db.runTransaction((tx) async {
              final request = await tx.get(ref);
              final equipment = await tx.get(equipmentRef);
              if (request.exists) {
                final saved = request.data();
                if (saved?['_entity'] == 'equipment_dispatch' &&
                    saved?['equipmentId'] == equipmentId &&
                    saved?['municipality'] == municipality &&
                    saved?['requestedBy'] == actorId &&
                    saved?['status'] == 'applied') return;
                throw StateError('معرّف التوجيه مستخدم لعملية أخرى.');
              }
              final current = equipment.data();
              if (current == null || current['isDeleted'] == true ||
                  current['dispatchStatus'] == 'dispatched' ||
                  const ['cart', 'كارة'].contains(
                    '${current['type'] ?? current['category'] ?? ''}'.toLowerCase()) ||
                  const ['out_of_service', 'maintenance', 'broken'].contains(
                    '${current['status'] ?? ''}'.toLowerCase())) {
                throw StateError('الآلية غير متاحة للتوجيه؛ حدّث بياناتها.');
              }
              final now = DateTime.now().toIso8601String();
              tx.update(equipmentRef, {
                'dispatchStatus': 'dispatched',
                'dispatchMunicipality': municipality,
                'dispatchRequestId': docId,
                'dispatchBy': actorId,
                'dispatchAt': now,
              });
              tx.set(ref, {
                ...cloudPayload,
                'id': docId,
                '_entity': 'equipment_dispatch',
                'requestedBy': actorId,
                'equipmentId': equipmentId,
                'municipality': municipality,
                'status': 'applied',
                'updatedAt': now,
              });
            });
          } else if (item.entity == 'equipment_return' &&
              item.operation == 'return') {
            final actorId = FirebaseAuth.instance.currentUser?.uid ?? '';
            final equipmentId = '${payload['equipmentId'] ?? ''}'.trim();
            final sourceRequestId = '${payload['sourceDispatchRequestId'] ?? ''}'.trim();
            final returnNote = '${payload['returnNote'] ?? ''}'.trim();
            if (actorId.isEmpty || equipmentId.isEmpty ||
                sourceRequestId.isEmpty || returnNote.isEmpty ||
                payload['requestedBy'] != actorId) {
              throw StateError('طلب استعادة الآلية غير مكتمل أو يخص مستخدمًا آخر.');
            }
            final db = FirebaseFirestore.instance;
            final equipmentRef = db.collection('equipment').doc(equipmentId);
            await db.runTransaction((tx) async {
              final existing = await tx.get(ref);
              final equipment = await tx.get(equipmentRef);
              if (existing.exists) {
                final saved = existing.data();
                if (saved?['_entity'] == 'equipment_return' &&
                    saved?['equipmentId'] == equipmentId &&
                    saved?['sourceDispatchRequestId'] == sourceRequestId &&
                    saved?['requestedBy'] == actorId &&
                    saved?['status'] == 'applied') return;
                throw StateError('معرّف طلب الاستعادة مستخدم لعملية أخرى.');
              }
              final current = equipment.data();
              if (current == null || current['isDeleted'] == true ||
                  current['dispatchStatus'] != 'dispatched' ||
                  current['dispatchRequestId'] != sourceRequestId) {
                throw StateError('الآلية لم تعد في حالة التوجيه المسجلة؛ حدّث بياناتها.');
              }
              final now = DateTime.now().toIso8601String();
              tx.update(equipmentRef, {
                'dispatchStatus': 'available',
                'lastReturnRequestId': docId,
                'returnedBy': actorId,
                'returnedAt': now,
                'returnNote': returnNote,
              });
              tx.set(ref, {
                ...cloudPayload,
                'id': docId,
                '_entity': 'equipment_return',
                'equipmentId': equipmentId,
                'sourceDispatchRequestId': sourceRequestId,
                'requestedBy': actorId,
                'returnNote': returnNote,
                'status': 'applied',
                'updatedAt': now,
              });
            });
          } else if (item.entity == 'attendance_checkout') {
            await FirebaseFunctions.instance.httpsCallable('recordAttendanceCheckout').call(<String, dynamic>{'attendanceId': docId});
          } else if (item.entity == 'work_report' || item.entity == 'report_approval') {
            // These records use a trusted callable because the deployed rules are
            // intentionally unchanged and only permit existing report workflows.
            final expectedRevision = cloudPayload.remove('_expectedRevision');
            final result = await FirebaseFunctions.instance.httpsCallable('saveOperationalReport').call(<String, dynamic>{
              'requestId': item.id,
              if (expectedRevision != null) 'expectedRevision': expectedRevision,
              'sourceEntity': item.entity,
              'operation': item.operation,
              'report': <String, dynamic>{...cloudPayload, 'reportKind': item.entity},
            });
            final response = Map<String, dynamic>.from(result.data as Map);
            if (response['ok'] != true || response['id'] != docId) throw StateError('لم يؤكد الخادم حفظ التقرير.');
            // A retry may acknowledge an older revision after another device has
            // already returned, resubmitted or closed it. Use the current stored copy.
            final saved = await ref.get(const GetOptions(source: Source.server));
            if (!saved.exists) throw StateError('تعذر قراءة النسخة المؤكدة.');
            cloudPayload
              ..clear()
              ..addAll(Map<String,dynamic>.from(_toJsonSafe(saved.data()) as Map))
              ..['id'] = docId;
          } else if (item.operation == 'delete') {
            await ref.set({
              ...cloudPayload,
              'isDeleted': true,
              'updatedAt': FieldValue.serverTimestamp(),
              '_entity': item.entity
            }, SetOptions(merge: true));
          } else {
            await ref.set({
              ...cloudPayload,
              'updatedAt': FieldValue.serverTimestamp(),
              '_entity': item.entity
            }, SetOptions(merge: true));
          }

          if (item.entity == 'emergency') _emergencySyncErrors.remove(docId);
          completed++;
          if (item.entity == 'cart_redirect') {
            await _applyConfirmedCartRedirect(
              payload,
              coordinatorId: FirebaseAuth.instance.currentUser?.uid,
            );
            // The Firestore transaction committed the real cart assignment. Refresh the scoped
            // equipment cache instead of showing a synthetic local redirect record.
            final uid = FirebaseAuth.instance.currentUser?.uid;
            if (uid != null && payload['cartCollection'] == 'equipment') {
              try {
                final snapshot = await FirebaseFirestore.instance.collection('equipment')
                    .where('municipalityCoordinatorId', isEqualTo: uid).limit(1000).get();
                await store.saveCachedEquipmentCarts(uid, snapshot.docs.map((doc) => {
                  ...doc.data(), 'id': doc.id, '_cartCollection': 'equipment', '_entity': 'equipment',
                }).where((cart) => cart['isDeleted'] != true).toList());
              } catch (error) {
                debugPrint('Cart cache refresh deferred: $error');
              }
            }
          } else if (item.entity != 'equipment_dispatch' &&
              item.entity != 'equipment_return') {
            _applyLocalOperation(item.entity == 'attendance_checkout' ? 'attendance' : item.entity, item.operation, cloudPayload);
          }
          queue = queue.where((e) => e.id != item.id).toList();
          await store.saveQueue(queue);
          if (attachmentPath != null && attachmentPath.isNotEmpty) {
            try {
              final file = File(attachmentPath);
              if (await file.exists()) await file.delete();
            } catch (error) {
              debugPrint('Unable to remove uploaded local attachment: $error');
            }
          }
        } catch (itemError) {
          if ((item.entity == 'report_approval' || (item.entity == 'work_report' && item.operation == 'update')) &&
              itemError is FirebaseFunctionsException &&
              const {'permission-denied','invalid-argument','failed-precondition','already-exists','not-found'}.contains(itemError.code)) {
            queue = [for (final q in queue)
              if (q.id == item.id) SyncItem.fromJson({...q.toJson(), 'reportError': itemError.message ?? itemError.code}) else q];
            await store.saveQueue(queue);
          }
          if (item.entity == 'emergency') {
            Map? failed;
            try { failed = jsonDecode(item.payload) as Map; } catch (_) {}
            _emergencySyncErrors['${failed?['id'] ?? item.id}'] =
                itemError is FirebaseException && itemError.code == 'permission-denied'
                    ? 'رفض الخادم البلاغ بسبب الصلاحيات. البلاغ محفوظ؛ راجع مسؤول النظام ثم أعد المحاولة.'
                    : 'تعذر تأكيد إرسال البلاغ. تحقق من الاتصال ثم أعد المحاولة؛ البلاغ محفوظ محليًا.';
          }
          lastSyncError = '$itemError';
          debugPrint('تعذر مزامنة العنصر ${item.id}: $itemError');
        }
      }

      if (queue.isEmpty) lastSyncError = null;
      if (completed > 0) {
        lastSync = DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now());
        await store.saveLastSync(lastSync);
        await refreshOperations();
        await refreshSosInbox();
        await notifyUser('المزامنة مكتملة', 'تمت مزامنة $completed عملية بنجاح.', level: 'success');
        await addActivity('مزامنة البيانات', 'تم رفع $completed عملية إلى السحابة.', level: 'success');
      }
    } finally {
      syncing = false;
      notifyListeners();
      // An enqueue during this batch cannot start a second sync. Drain those
      // new items now, without immediately looping on failed older items.
      if (online && queue.any((item) => !batchIds.contains(item.id))) {
        unawaited(sync());
      }
    }
  }
}
