import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:solid_waste_operations/core/localization.dart';
import 'package:solid_waste_operations/core/models/core_models.dart';
import 'package:solid_waste_operations/core/services/auth_service.dart';
import 'package:solid_waste_operations/core/services/config_service.dart';
import 'package:solid_waste_operations/core/services/data_service.dart';
import 'package:solid_waste_operations/core/services/local_store.dart';
import 'package:solid_waste_operations/presentation/screens/attendance_reports_home_screen.dart';
import 'package:solid_waste_operations/presentation/screens/group_attendance_report_screen.dart';
import 'package:solid_waste_operations/presentation/widgets/eco_shortcuts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late DataService data;
  late AuthService auth;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('attendance-navigation-');
    Hive.init(directory.path);
    final store = LocalStore(await Hive.openBox('attendance-navigation'));
    data = DataService(store, ConfigService(store));
    auth = AuthService(store)..currentUser = const AppUser(
      id: 'coordinator', username: 'coordinator', name: 'منسق البلدية',
      role: 'municipality_coordinator', scope: 'بني سهيلا', policies: {},
    );
    data.operations = [
      {'_entity': 'group', 'id': 'own', 'name': 'مجموعة النظافة الميدانية في المنطقة الشرقية ذات الاسم الطويل',
        'municipalityCoordinatorId': 'coordinator'},
      {'_entity': 'group', 'id': 'other', 'name': 'مجموعة بلدية أخرى',
        'municipalityCoordinatorId': 'another-coordinator'},
    ];
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Widget screen) async {
    await tester.binding.setSurfaceSize(const Size(320, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthService>.value(value: auth),
        ChangeNotifierProvider<DataService>.value(value: data),
        ChangeNotifierProvider(create: (_) => LocaleController()),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: screen,
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('shortcuts open group filters and retain the scoped empty group', (tester) async {
    await pump(tester, const AttendanceReportsHomeScreen());
    expect(find.byType(EcoShortcutCard), findsNWidgets(5));
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);
    expect(find.text('حضور البلديات'), findsNothing);
    await tester.tap(find.text('حضور المجموعة'));
    await tester.pumpAndSettle();
    expect(find.byType(GroupAttendanceReportScreen), findsOneWidget);
    final dropdown = tester.widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>));
    expect(dropdown.initialValue, 'own');
    expect(find.text('مجموعة بلدية أخرى'), findsNothing);
    expect(find.text('لا توجد سجلات حضور لهذه المجموعة في الفترة المحددة.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long group names and periods fit a narrow phone at larger text', (tester) async {
    await pump(tester, const GroupAttendanceReportScreen());
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    expect(find.text('مجموعة بلدية أخرى'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('مجموعة النظافة الميدانية في المنطقة الشرقية ذات الاسم الطويل').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
