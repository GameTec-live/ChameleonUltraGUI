import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/edit.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';

/// One slot of a device, with a fixed ID per LF type. Like the firmware, it
/// answers a read for another type than the slot's with an error and no data.
class _SlotDevice extends ChameleonCommunicator {
  _SlotDevice(this.type) : super(Logger(level: Level.off));

  TagType type;

  /// Commands that get no reply, a rejection or their reply only once released.
  final timingOut = <ChameleonCommand>{};
  final rejected = <ChameleonCommand>{};
  final held = <ChameleonCommand, List<Completer<void>>>{};

  final sent = <(ChameleonCommand, List<int>)>[];

  Iterable<List<int>> dataOf(ChameleonCommand cmd) =>
      sent.where((command) => command.$1 == cmd).map((command) => command.$2);

  List<int>? _read(ChameleonCommand cmd) => switch (cmd) {
    ChameleonCommand.getEM410XemulatorID when type == TagType.em410X => [
      1,
      2,
      3,
      4,
      5,
    ],
    ChameleonCommand.getVikingEmulatorID when type == TagType.viking => [
      1,
      2,
      3,
      4,
    ],
    ChameleonCommand.getHIDProxEmulatorID when type == TagType.hidProx => [
      1, // format
      0, 0, 0, 5, // facility code
      0, 0, 0, 0, 7, // card number
      0, // issue level
      0, 0, // OEM
    ],
    ChameleonCommand.mf1GetAntiCollData when isMifareClassic(type) => [
      4, 0xDE, 0xAD, 0xBE, 0xEF, // UID
      4, 0, // ATQA, reversed
      8, // SAK
      0, // no ATS
    ],
    ChameleonCommand.mf1GetEmulatorConfig when isMifareClassic(type) => [
      0,
      0,
      0,
      0,
      0,
    ],
    ChameleonCommand.getEM410XemulatorID ||
    ChameleonCommand.getVikingEmulatorID ||
    ChameleonCommand.getHIDProxEmulatorID => null,
    _ => [],
  };

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    if (held[cmd] case final replies?) {
      final reply = Completer<void>();
      replies.add(reply);
      await reply.future;
    }
    if (timingOut.contains(cmd)) {
      throw TimeoutException('no reply');
    }
    sent.add((cmd, [...?data]));
    if (cmd == ChameleonCommand.setSlotTagType) {
      type = numberToChameleonTag(data![1] << 8 | data[2]);
    }
    final reply = _read(cmd);
    return ChameleonMessage(
      command: cmd.value,
      status: reply == null || rejected.contains(cmd) ? 0x60 : 0x68,
      data: Uint8List.fromList(reply ?? []),
    );
  }
}

/// What the dialog reported back to the slot settings.
typedef _Update = (String name, TagType type);

Future<({ChameleonGUIState appState, List<_Update> updates})> _open(
  WidgetTester tester,
  _SlotDevice device, {
  bool settle = true,
}) async {
  await tester.binding.setSurfaceSize(const Size(1000, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final appState = ChameleonGUIState(SharedPreferencesProvider())
    ..communicator = device;
  addTearDown(appState.dispose);
  final updates = <_Update>[];
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: appState,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog(
                context: context,
                builder: (_) => SlotEditMenu(
                  name: 'Door',
                  isEnabled: true,
                  slotType: device.type,
                  frequency: chameleonTagToFrequency(device.type),
                  slot: 0,
                  update: (String name, TagFrequency _, TagType type) =>
                      updates.add((name, type)),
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
  settle ? await tester.pumpAndSettle() : await tester.pump();
  return (appState: appState, updates: updates);
}

Finder _field(String label) => find.widgetWithText(TextFormField, label);

String _text(WidgetTester tester, String label) =>
    tester.widget<TextFormField>(_field(label)).controller!.text;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _selectType(WidgetTester tester, String type) async {
  await _tap(tester, find.byType(DropdownButton<TagType>));
  await _tap(tester, find.text(type).last);
}

void main() {
  testWidgets('an app notification while loading does not cost typed values', (
    tester,
  ) async {
    const read = ChameleonCommand.mf1GetAntiCollData;
    final device = _SlotDevice(TagType.mifare1K)..held[read] = [];
    final (:appState, updates: _) = await _open(tester, device, settle: false);
    appState.changesMade();
    await tester.pump();

    // Any second load would finish only after the user has typed
    final replies = device.held.remove(read)!;
    replies.first.complete();
    await tester.pumpAndSettle();
    await tester.enterText(_field('UID'), '11 22 33 44');
    for (final reply in replies.skip(1)) {
      reply.complete();
    }
    await tester.pumpAndSettle();

    expect(_text(tester, 'UID'), '11 22 33 44');
    expect(_text(tester, 'SAK'), '08');
    expect(device.dataOf(read), hasLength(1));
  });

  testWidgets('a type change keeps typed values the new type can have', (
    tester,
  ) async {
    await _open(tester, _SlotDevice(TagType.mifare1K));
    await tester.enterText(_field('UID'), '11 22 33 44 55 66 77');
    await tester.enterText(_field('SAK'), '00');
    await _selectType(tester, 'NTAG213');

    expect(_text(tester, 'UID'), '11 22 33 44 55 66 77');
    expect(_text(tester, 'SAK'), '00');
  });

  testWidgets('a type change replaces a UID the new type cannot have', (
    tester,
  ) async {
    await _open(tester, _SlotDevice(TagType.em410X));
    await _selectType(tester, 'Viking');
    await tester.enterText(_field('UID'), 'AA BB CC DD');
    await _selectType(tester, 'EM410X');

    expect(_text(tester, 'UID'), '01 02 03 04 05');
  });

  testWidgets('a failed load shows the error and cannot be saved', (
    tester,
  ) async {
    final device = _SlotDevice(TagType.viking)
      ..timingOut.add(ChameleonCommand.getVikingEmulatorID);
    await _open(tester, device);

    expect(find.textContaining('no reply'), findsOneWidget);
    expect(_field('UID'), findsNothing);
    final save = find.widgetWithText(TextButton, 'Save');
    expect(tester.widget<TextButton>(save).onPressed, isNull);

    device.timingOut.clear();
    await _tap(tester, find.text('Retry'));
    expect(_text(tester, 'UID'), '01 02 03 04');
    expect(tester.widget<TextButton>(save).onPressed, isNotNull);
  });

  testWidgets('a failed HID Prox save is shown and can be retried', (
    tester,
  ) async {
    final device = _SlotDevice(TagType.hidProx)
      ..timingOut.add(ChameleonCommand.setHIDProxEmulatorID);
    final (appState: _, :updates) = await _open(tester, device);

    await tester.enterText(_field('Facility Code'), '6');
    await _tap(tester, find.text('Save'));
    expect(find.textContaining('no reply'), findsOneWidget);
    expect(_text(tester, 'Facility Code'), '6');
    expect(updates, isEmpty);

    device.timingOut.clear();
    await _tap(tester, find.text('Save'));
    expect(find.byType(SlotEditMenu), findsNothing);
    expect(device.dataOf(ChameleonCommand.setHIDProxEmulatorID), [
      [1, 0, 0, 0, 6, 0, 0, 0, 0, 7, 0, 0, 0],
    ]);
    expect(updates, [('Door', TagType.hidProx)]);
  });

  testWidgets('the old type can be restored after a half-finished save', (
    tester,
  ) async {
    final device = _SlotDevice(TagType.em410X)
      ..timingOut.add(ChameleonCommand.setVikingEmulatorID);
    final (appState: _, :updates) = await _open(tester, device);

    await _selectType(tester, 'Viking');
    await tester.enterText(_field('UID'), 'AA BB CC DD');
    await _tap(tester, find.text('Save'));
    expect(device.type, TagType.viking);
    expect(updates.last, ('Door', TagType.viking));

    await _selectType(tester, 'EM410X');
    await tester.enterText(_field('UID'), '0A 0B 0C 0D 0E');
    await _tap(tester, find.text('Save'));
    expect(find.byType(SlotEditMenu), findsNothing);
    expect(device.type, TagType.em410X);
    expect(updates.last, ('Door', TagType.em410X));
  });

  testWidgets('a rejected name is shown, but the other changes are saved', (
    tester,
  ) async {
    final device = _SlotDevice(TagType.viking)
      ..rejected.add(ChameleonCommand.setSlotTagNick);
    final (appState: _, :updates) = await _open(tester, device);

    await tester.enterText(find.byType(TextFormField).first, 'Garage');
    await tester.enterText(_field('UID'), 'AA BB CC DD');
    await _tap(tester, find.text('Save'));
    expect(find.textContaining('could not store the name'), findsOneWidget);
    expect(find.text('Garage'), findsOneWidget);
    expect(updates, isEmpty);
    expect(device.dataOf(ChameleonCommand.setVikingEmulatorID), [
      [0xAA, 0xBB, 0xCC, 0xDD],
    ]);
    expect(device.sent.last.$1, ChameleonCommand.saveSlotNicks);

    device.rejected.clear();
    await _tap(tester, find.text('Save'));
    expect(find.byType(SlotEditMenu), findsNothing);
    expect(updates, [('Garage', TagType.viking)]);
  });

  testWidgets('an emulator setting that fails to change goes back', (
    tester,
  ) async {
    final device = _SlotDevice(TagType.mifare1K)
      ..timingOut.add(ChameleonCommand.mf1SetGen1aMode);
    await _open(tester, device);

    final gen1a = find.byType(ToggleButtons).first;
    final yes = find.descendant(of: gen1a, matching: find.text('Yes'));
    await _tap(tester, yes);
    expect(find.textContaining('no reply'), findsOneWidget);
    expect(tester.widget<ToggleButtons>(gen1a).isSelected, [false, true]);

    device.timingOut.clear();
    await _tap(tester, yes);
    expect(find.textContaining('no reply'), findsNothing);
    expect(tester.widget<ToggleButtons>(gen1a).isSelected, [true, false]);
  });
}
