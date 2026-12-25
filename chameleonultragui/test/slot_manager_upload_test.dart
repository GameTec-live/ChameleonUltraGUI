import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/page/slot_manager.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/slot_device.dart';

/// Holds back every dump write until [release] is called.
class _PausedDevice extends FakeSlotDevice {
  var _gate = Completer<void>();

  void release() {
    _gate.complete();
    _gate = Completer();
  }

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    if (cmd == ChameleonCommand.mf1LoadBlockData) await _gate.future;
    return super.sendCmd(cmd, data: data);
  }

  @override
  Future<List<SlotTypes>> getSlotTagTypes() async =>
      List.generate(8, (_) => SlotTypes());
  @override
  Future<List<EnabledSlotInfo>> getEnabledSlots() async =>
      List.generate(8, (_) => EnabledSlotInfo());
  @override
  Future<List<SlotNames>> getSlotTagNames() async =>
      List.generate(8, (_) => SlotNames());
}

/// Like main.dart, which leaves the page when the device disconnects.
class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) =>
      context.watch<ChameleonGUIState>().communicator == null
      ? const Text('Disconnected')
      : const SlotManagerPage();
}

void main() {
  late _PausedDevice device;
  late int appRebuilds;
  late ChameleonGUIState app;

  /// Opens Slot Manager and the card picker for the first slot, with a saved
  /// 32-block card.
  Future<void> openPicker(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    preferences.setCards([
      CardSave(
        uid: '01 02 03 04',
        name: 'Door',
        tag: TagType.mifare1K,
        atqa: Uint8List(2),
        data: List.generate(32, (_) => Uint8List(16)),
      ),
    ]);
    device = _PausedDevice();
    appRebuilds = 0;
    app = ChameleonGUIState(preferences)
      ..communicator = device
      ..addListener(() => appRebuilds++);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: app,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: _Home(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Slot 1'));
    await tester.pumpAndSettle();
  }

  Future<void> startUpload(WidgetTester tester) async {
    await openPicker(tester);
    await tester.tap(find.text('Door'));
    // The spinner never settles
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  double progress(WidgetTester tester) => tester
      .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
      .value!;

  testWidgets('progress stays local to the page until the upload is done', (
    tester,
  ) async {
    await startUpload(tester);
    expect(progress(tester), 0);

    device.release();
    await tester.pump();
    expect(progress(tester), 0.5);
    expect(appRebuilds, 0);

    device.release();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Slot 1'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(device.names.last, ChameleonCommand.saveSlotNicks);
    expect(appRebuilds, 1);
  });

  testWidgets('a failed upload ends the progress and shows the error', (
    tester,
  ) async {
    await startUpload(tester);
    device.rejected.add(ChameleonCommand.mf1LoadBlockData);
    device.release();
    await tester.pumpAndSettle();

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Slot 1'), findsOneWidget);
    expect(
      find.textContaining('mf1LoadBlockData failed with status 0x60'),
      findsOneWidget,
    );
  });

  testWidgets('leaving the page does not interrupt the upload', (tester) async {
    await startUpload(tester);
    await tester.pumpWidget(const SizedBox());
    device.release();
    await tester.pump();
    device.release();
    await tester.pump();

    expect(device.names.last, ChameleonCommand.saveSlotNicks);
  });

  testWidgets('picking a card after a disconnect closes the picker', (
    tester,
  ) async {
    await openPicker(tester);
    app
      ..communicator = null
      ..changesMade();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Door'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(device.commands, isEmpty);
  });
}
