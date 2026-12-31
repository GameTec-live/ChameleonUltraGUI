import 'dart:convert';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/edit.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _notSaved =
    'The device did not save the slot name. The slot keeps its previous name.';

/// An EM410x slot whose name the firmware takes, or answers with [nameStatus]
/// and leaves as it was (app_cmd.c, cmd_processor_set_slot_tag_nick).
class _SlotDevice extends ChameleonCommunicator {
  _SlotDevice(this.nameStatus) : super(Logger(level: Level.off));

  final int nameStatus;
  String name = 'Door';
  final commands = <ChameleonCommand>[];

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    commands.add(cmd);
    var status = 0x68;
    var response = <int>[];
    if (cmd == ChameleonCommand.setSlotTagNick) {
      status = nameStatus;
      if (status == 0x68) {
        name = utf8.decode(data!.sublist(2));
      }
    } else if (cmd == ChameleonCommand.getSlotTagNick) {
      response = utf8.encode(name);
    } else if (cmd == ChameleonCommand.getEM410XemulatorID) {
      response = [0xDE, 0xAD, 0xBE, 0xEF, 0x88];
    }
    return ChameleonMessage(
      command: cmd.value,
      status: status,
      data: Uint8List.fromList(response),
    );
  }
}

/// Renames the slot to "Office" in the slot edit dialog and returns the name
/// the dialog hands back to the page.
Future<String?> _rename(WidgetTester tester, _SlotDevice device) async {
  String? shown;
  SharedPreferences.setMockInitialValues({});
  await SharedPreferencesProvider().load();
  await tester.binding.setSurfaceSize(const Size(1000, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: ChameleonGUIState(SharedPreferencesProvider())
        ..communicator = device,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDialog(
                context: context,
                builder: (_) => SlotEditMenu(
                  name: 'Door',
                  isEnabled: true,
                  slotType: TagType.em410X,
                  frequency: TagFrequency.lf,
                  slot: 0,
                  update: (name, _, _) => shown = name,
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
  await tester.enterText(find.widgetWithText(TextFormField, 'Door'), 'Office');
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
  expect(find.byType(SlotEditMenu), findsNothing);
  expect(device.commands, contains(ChameleonCommand.setSlotTagNick));
  return shown;
}

void main() {
  testWidgets('a slot name the firmware takes is shown without a message',
      (tester) async {
    final device = _SlotDevice(0x68);
    expect(await _rename(tester, device), 'Office');
    expect(device.name, 'Office');
    expect(find.text(_notSaved), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // STATUS_PAR_ERR and STATUS_FLASH_WRITE_FAIL
  for (final status in [0x60, 0x70]) {
    testWidgets(
        'a slot name the firmware answers with 0x${status.toRadixString(16)} '
        'gives a message and the old name stays', (tester) async {
      final device = _SlotDevice(status);
      expect(await _rename(tester, device), 'Door');
      expect(device.name, 'Door');
      expect(find.text(_notSaved), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
