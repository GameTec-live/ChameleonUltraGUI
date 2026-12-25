import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/settings.dart';
import 'package:chameleonultragui/gui/menu/pages/dump_editor.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/slot_device.dart';

/// Remembers the slot that was active for every read of the emulator memory,
/// and holds the reads back until [gate] completes.
class _SlotDevice extends FakeSlotDevice {
  final readFrom = <int>{};
  Future<void>? gate;

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    if (cmd == ChameleonCommand.mf1GetAntiCollData) {
      await gate;
      readFrom.add(activeSlot);
    }
    return super.sendCmd(cmd, data: data);
  }
}

void main() {
  late _SlotDevice device;

  /// Opens the settings of the second slot, which holds an HF card, while the
  /// sixth one is active.
  Future<void> openSettings(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    device = _SlotDevice()..activeSlot = 5;
    device.type = device.slotTypes[1].hf = TagType.mifareMini;
    device.slotNames[1].hf = 'Door';
    for (final slot in [1, 3, 5]) {
      device.enabledSlots[slot].hf = true;
    }
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ChameleonGUIState(preferences)
          ..communicator = device
          ..log = Logger(level: Level.off),
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => SlotSettings(slot: 1, refresh: () {}),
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
    expect(find.text('Door'), findsOneWidget);
  }

  testWidgets('opening the settings does not activate the slot', (
    tester,
  ) async {
    await openSettings(tester);
    expect(device.names, isNot(contains(ChameleonCommand.setActiveSlot)));
  });

  testWidgets('the dump editor reads its slot and restores the active one', (
    tester,
  ) async {
    await openSettings(tester);
    await tester.tap(find.byTooltip('Dump Editor'));
    await tester.pumpAndSettle();

    expect(find.byType(DumpEditor), findsOneWidget);
    expect(device.readFrom, {1});
    expect(device.activeSlot, 5);
  });

  testWidgets('a failed read restores the active slot', (tester) async {
    await openSettings(tester);
    device.rejected.add(ChameleonCommand.mf1GetBlockData);
    await tester.tap(find.byTooltip('Dump Editor'));
    await tester.pumpAndSettle();

    expect(find.textContaining('mf1GetBlockData failed'), findsOneWidget);
    expect(device.payloads(ChameleonCommand.setActiveSlot), [
      [1],
      [5],
    ]);
  });

  testWidgets('exporting blocks the UI until the active slot is restored', (
    tester,
  ) async {
    await openSettings(tester);
    final gate = Completer<void>();
    device.gate = gate.future;
    await tester.tap(find.byTooltip('Export Slot Data'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export to new card'));
    // The spinner never settles
    await tester.pump(const Duration(seconds: 1));

    // Neither the back button nor a tap outside closes it early
    await tester.binding.handlePopRoute();
    await tester.tapAt(Offset.zero);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(device.activeSlot, 1);

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Enter name of card'), findsOneWidget);
    expect(device.readFrom, {1});
    expect(device.activeSlot, 5);
  });

  testWidgets('disabling an inactive slot keeps the active one', (
    tester,
  ) async {
    await openSettings(tester);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect(device.enabledSlots[1].hf, isFalse);
    expect(device.activeSlot, 5);
  });
}
