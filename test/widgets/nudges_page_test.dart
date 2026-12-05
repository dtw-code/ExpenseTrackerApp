import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/money_model.dart';
import 'package:expense_tracker/services/nudges/nudge.dart';
import 'package:expense_tracker/services/nudges/nudge_planner.dart';
import 'package:expense_tracker/services/nudges/nudge_service.dart';
import 'package:expense_tracker/widgets/settings/nudges_page.dart';

/// The screen where somebody decides what the app may say first.
void main() {
  final now = DateTime(2026, 12, 12, 9);

  late MemorySettingsStore store;
  late RecordedNudgeDelivery delivery;
  late _FixedService service;

  setUp(() {
    store = MemorySettingsStore();
    delivery = RecordedNudgeDelivery();
    service = _FixedService(
      settings: NudgeSettings(store: store),
      delivery: delivery,
      clock: () => now,
    );
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: NudgesPage(service: service)));
    await tester.pumpAndSettle();
  }

  testWidgets('every switch starts off', (tester) async {
    await open(tester);

    final switches = tester.widgetList<SwitchListTile>(
      find.byType(SwitchListTile),
    );
    expect(switches, hasLength(NudgeKind.values.length));
    expect(switches.every((tile) => tile.value == false), isTrue);
  });

  testWidgets('each one says what it will actually do', (tester) async {
    await open(tester);

    expect(find.text('Morning summary'), findsOneWidget);
    expect(find.textContaining('what is left to spend today'), findsOneWidget);
    expect(find.text('Loan reminders'), findsOneWidget);
  });

  testWidgets('turning one on is written down and re-plans', (tester) async {
    await open(tester);

    await tester.tap(find.byType(SwitchListTile).first);
    await tester.pumpAndSettle();

    expect(await store.read(NudgeKind.morningDigest.settingKey), 'true');
    expect(delivery.scheduled.map((nudge) => nudge.kind), [
      NudgeKind.morningDigest,
    ]);
  });

  testWidgets('turning it off again clears the schedule', (tester) async {
    await open(tester);

    await tester.tap(find.byType(SwitchListTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SwitchListTile).first);
    await tester.pumpAndSettle();

    expect(await store.read(NudgeKind.morningDigest.settingKey), 'false');
    expect(delivery.scheduled, isEmpty);
  });

  testWidgets('send now shows the real text', (tester) async {
    await open(tester);

    await tester.tap(find.byTooltip('Send now').first);
    await tester.pumpAndSettle();

    expect(find.textContaining('Rs 18000'), findsOneWidget);
    expect(delivery.shown, hasLength(1));
  });

  testWidgets('send now with nothing to say says that instead', (tester) async {
    await open(tester);

    // Unfiled imports: there are none in the fixed data.
    await tester.tap(
      find.byTooltip('Send now').at(NudgeKind.importsWaiting.index),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Nothing to say'), findsOneWidget);
    expect(delivery.shown, isEmpty);
  });
}

/// A service with the figures fixed, so the screen can be tested without a
/// database. What it reads is covered in `nudge_service_test.dart`.
class _FixedService extends NudgeService {
  _FixedService({
    required super.settings,
    required super.delivery,
    required super.clock,
  });

  @override
  Future<NudgeData> readData(DateTime now) async {
    final catalog = TagCatalog(
      groups: [
        ExpenseGroup(
          groupId: 'g_ess',
          slug: 'essentials',
          name: 'Essentials',
          sortOrder: 0,
        ),
      ],
      tags: [
        ExpenseTag(
          tagId: 'tag_food',
          groupId: 'g_ess',
          name: 'Food',
          sortOrder: 0,
        ),
      ],
      revision: 1,
    );

    return NudgeData(
      money: MonthlyMoney(
        month: DateTime(now.year, now.month),
        asOf: now,
        catalog: catalog,
        budget: 30000,
        budgetByGroup: const {'g_ess': 20000},
        budgetByTag: const {},
        spent: 12000,
        spentByGroup: const {'g_ess': 8000},
        spentByTag: const {},
        committedOut: 0,
        expectedIn: 0,
        obligations: const [],
        expectedInflows: const [],
      ),
    );
  }
}
