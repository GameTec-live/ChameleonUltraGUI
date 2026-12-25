import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/view.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/load.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/slot_device.dart';

void main() {
  late FakeSlotDevice device;
  late ChameleonGUIState app;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    device = FakeSlotDevice()..activeSlot = 2;
    device.slotTypes[1].lf = TagType.em410X;
    device.slotNames[1].lf = 'Garage';
    app = ChameleonGUIState(preferences)
      ..communicator = device
      ..log = Logger(level: Level.off);
  });

  Future<void> openCard(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: app,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => CardViewMenu(
                    tagSave: CardSave(
                      uid: 'DE AD BE EF 88',
                      name: 'Door',
                      tag: TagType.em410X,
                    ),
                    onMove: (_) async {},
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> chooseSlot(WidgetTester tester, String slot) async {
    await tester.tap(find.byTooltip('Load to slot'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(slot));
    await tester.pumpAndSettle();
  }

  testWidgets('loads the card into the chosen empty slot', (tester) async {
    await openCard(tester);
    await tester.tap(find.byTooltip('Load to slot'));
    await tester.pumpAndSettle();
    expect(find.textContaining('LF: Garage (EM410X'), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Slot 3'),
        matching: find.text('Active'),
      ),
      findsOneWidget,
    );
    expect(find.text('Active'), findsOneWidget);

    await tester.tap(find.text('Slot 1'));
    await tester.pumpAndSettle();
    expect(device.slotTypes[0].lf, TagType.em410X);
    expect(device.payloads(ChameleonCommand.setEM410XemulatorID), [
      [0xDE, 0xAD, 0xBE, 0xEF, 0x88],
    ]);
    expect(find.text('Door loaded into slot 1'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('declining to replace a card returns to the chooser', (
    tester,
  ) async {
    await openCard(tester);
    await chooseSlot(tester, 'Slot 2');
    expect(find.text('Replace'), findsOneWidget);

    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect(find.byType(LoadToSlotMenu), findsOneWidget);
    expect(device.names, isNot(contains(ChameleonCommand.setSlotTagType)));
  });

  testWidgets('a failed upload shows the error', (tester) async {
    device.rejected.add(ChameleonCommand.setEM410XemulatorID);
    await openCard(tester);
    await chooseSlot(tester, 'Slot 1');

    expect(find.textContaining('setEM410XemulatorID failed'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('is only offered while a device is connected', (tester) async {
    await openCard(tester);
    expect(find.byTooltip('Load to slot'), findsOneWidget);

    app
      ..communicator = null
      ..changesMade();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Load to slot'), findsNothing);
  });

  testWidgets('is disabled while other work uses the device', (tester) async {
    app.setDeviceTask(device, true);
    await openCard(tester);
    await tester.tap(find.byTooltip('Load to slot'));
    await tester.pumpAndSettle();
    expect(find.byType(LoadToSlotMenu), findsNothing);
  });
}
