import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/indala_fields.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/create.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/edit.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/view.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/t55xx/write/base.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Genuine 26-bit cards, as listed in RfidResearchGroup/proxmark3#3754.
const _genuineCards = [
  (131, 7124, 'A0 00 00 00 D1 82 1A 72'),
  (171, 53672, 'A0 00 00 00 87 AE 90 E1'),
  (1, 2, 'A0 00 00 00 A0 00 20 21'),
  (200, 20742, 'A0 00 00 00 A0 84 F0 52'),
  (234, 72, 'A0 00 00 00 E3 08 C0 C1'),
  (20, 9045, 'A0 00 00 00 F2 51 16 11'),
  (81, 63635, 'A0 00 00 00 A0 F7 6A 21'),
];

// FC 123, card 1337 as the encoder writes it, and with the other checksum.
const _encoded = 'A0 00 00 00 8F 49 D2 A2';
const _otherChecksum = 'A0 00 00 00 8F 49 D2 A1';

class _IndalaDevice extends ChameleonCommunicator {
  _IndalaDevice() : super(Logger(level: Level.off));

  Uint8List frame = Uint8List(0);
  final requests = <(int, Uint8List?)>[];

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    requests.add((cmd.value, data));
    if (cmd == ChameleonCommand.setIndalaEmulatorID) frame = data!;
    final returnsFrame = cmd == ChameleonCommand.scanIndalaTag ||
        cmd == ChameleonCommand.getIndalaEmulatorID;
    return ChameleonMessage(
      command: cmd.value,
      status: 0,
      data: returnsFrame ? frame : Uint8List(0),
    );
  }
}

Future<SharedPreferencesProvider> _pump(
  WidgetTester tester,
  Widget child, [
  List<CardSave> cards = const [],
]) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = SharedPreferencesProvider();
  await preferences.load();
  preferences.setCards([...cards]);
  await tester.binding.setSurfaceSize(const Size(1200, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(ChangeNotifierProvider(
    create: (_) => ChameleonGUIState(preferences),
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  ));
  await tester.pumpAndSettle();
  return preferences;
}

Finder _field(String label) => find.widgetWithText(TextFormField, label);

String _text(WidgetTester tester, String label) =>
    tester.widget<TextFormField>(_field(label)).controller!.text;

Future<void> _enter(WidgetTester tester, String label, String text) async {
  await tester.enterText(_field(label), text);
  await tester.pumpAndSettle();
}

void main() {
  test('26-bit frames match genuine cards', () {
    for (final (facilityCode, cardNumber, frame) in _genuineCards) {
      final card = IndalaCard.fromUID(frame);
      expect(card.is26Bit, isTrue);
      expect((card.facilityCode, card.cardNumber), (facilityCode, cardNumber));
      expect(
        IndalaCard.fromFields(
          facilityCode: facilityCode,
          cardNumber: cardNumber,
        ).toString(),
        frame,
      );
    }
  });

  test('fields at their limits survive a round trip', () {
    for (final (facilityCode, cardNumber) in [(0, 0), (255, 65535)]) {
      final card = IndalaCard.fromFields(
          facilityCode: facilityCode, cardNumber: cardNumber);
      expect(card.is26Bit, isTrue);
      expect((card.facilityCode, card.cardNumber), (facilityCode, cardNumber));
    }
    for (final (facilityCode, cardNumber) in [(256, 0), (0, 65536), (-1, 0)]) {
      expect(
        () => IndalaCard.fromFields(
            facilityCode: facilityCode, cardNumber: cardNumber),
        throwsRangeError,
      );
    }
  });

  test('saved cards keep their type and frame', () {
    expect(numberToChameleonTag(300), TagType.indala);
    expect(chameleonTagToFrequency(TagType.indala), TagFrequency.lf);
    expect(uidSizeForLfTag(TagType.indala), 8);
    final saved = CardSave.fromJson(
        CardSave(uid: _otherChecksum, name: 'Indala', tag: TagType.indala)
            .toJson());
    final card = getLFCardFromUID(saved.tag, saved.uid);
    expect(card.toString(), _otherChecksum);
    expect(card.toViewableString(), '1337 (26-bit, FC: 123, $_otherChecksum)');
  });

  test('other formats and short frames show only the raw frame', () {
    for (final uid in ['', 'A0', '80 00 00 01 B2 35 23 A6']) {
      final card = IndalaCard.fromUID(uid);
      expect(card.is26Bit, isFalse);
      expect(card.toViewableString(), uid);
    }
  });

  test('bridge uses the firmware commands and verifies T55xx writes',
      () async {
    final device = _IndalaDevice();
    expect(await device.readIndala(), isNull);
    final frame = hexToBytes(_encoded);
    await device.setIndalaEmulatorID(frame);
    expect((await device.getIndalaEmulatorID()).uid, frame);
    expect((await device.readIndala())!.uid, frame);
    expect(device.requests.map((r) => r.$1), [3026, 5016, 5017, 3026]);

    device.requests.clear();
    final writer = BaseT55XXCardHelper(device)
      ..currentKey = '11223344'
      ..newKey = '55667788';
    // Imported cards may be written without spaces
    final card = CardSave(
        uid: 'a00000008f49d2a2', name: 'Indala', tag: TagType.indala);
    expect(await writer.writeData(card, (_) {}), isTrue);
    expect(device.requests.map((r) => r.$1), [3027, 3026]);
    expect(device.requests.first.$2!.sublist(0, 16),
        hexToBytes('${_encoded}5566778811223344'));

    device.frame = hexToBytes(_otherChecksum);
    expect(await writer.writeData(card, (_) {}), isFalse);
  });

  testWidgets('create a card from facility code and card number',
      (tester) async {
    final preferences =
        await _pump(tester, const CardCreateMenu(folderId: 'folder'));
    final state =
        tester.state<CardCreateMenuState>(find.byType(CardCreateMenu));
    await tester.tap(find.byType(DropdownButton<TagType>));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Indala').last, 300,
        scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Indala').last);
    await tester.pumpAndSettle();
    state.nameController.text = 'Door';

    await _enter(tester, 'Facility Code', '256');
    await _enter(tester, 'Card number', '1337');
    await tester.tap(find.text('Create').last);
    await tester.pumpAndSettle();
    expect(preferences.getCards(), isEmpty);

    await _enter(tester, 'Facility Code', '123');
    expect(_text(tester, 'UID'), _encoded);
    await tester.tap(find.text('Create').last);
    await tester.pumpAndSettle();
    expect(preferences.getCards().single.uid, _encoded);
    expect(preferences.getCards().single.tag, TagType.indala);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fields follow the raw frame and restore a scanned one',
      (tester) async {
    final uid = TextEditingController(text: _otherChecksum);
    addTearDown(uid.dispose);
    await _pump(tester, IndalaFields(uidController: uid));
    expect(_text(tester, 'Facility Code'), '123');
    expect(_text(tester, 'Card number'), '1337');

    await _enter(tester, 'Card number', '7124');
    await _enter(tester, 'Facility Code', '131');
    expect(uid.text, 'A0 00 00 00 D1 82 1A 72');

    // Moving the cursor in the UID isn't an edit
    uid.selection = const TextSelection.collapsed(offset: 0);

    // Back at the scanned values: its own check bits, not the encoder's
    await _enter(tester, 'Card number', '1337');
    await _enter(tester, 'Facility Code', '123');
    expect(uid.text, _otherChecksum);

    // Not 26-bit, or not a complete frame
    for (final text in ['80 00 00 01 B2 35 23 A6', 'A0 00', '']) {
      uid.text = text;
      expect(_text(tester, 'Facility Code'), isEmpty);
      expect(_text(tester, 'Card number'), isEmpty);
      expect(uid.text, text);
    }
  });

  testWidgets('renaming a card keeps its frame, clearing a field is refused',
      (tester) async {
    final saved =
        CardSave(uid: _otherChecksum, name: 'Door', tag: TagType.indala);
    final preferences = await _pump(
        tester, CardViewMenu(tagSave: saved, onMove: (_) async {}), [saved]);
    expect(find.text('UID: $_otherChecksum'), findsOneWidget);
    expect(find.text('Facility Code: 123'), findsOneWidget);
    expect(find.text('Card number: 1337'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.edit));
    await tester.pumpAndSettle();
    await _enter(tester, 'Card number', '');
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect(find.byType(CardEditMenu), findsOneWidget);

    await _enter(tester, 'Card number', '1337');
    tester
        .state<CardEditMenuState>(find.byType(CardEditMenu))
        .nameController
        .text = 'Renamed';
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect(preferences.getCards().single.name, 'Renamed');
    expect(preferences.getCards().single.uid, _otherChecksum);
    expect(tester.takeException(), isNull);
  });
}
