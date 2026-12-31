import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/create.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/edit.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/view.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/edit.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/t55xx/write/base.dart';
import 'package:chameleonultragui/helpers/write.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Country code 999 (test transponder), national code 112233, animal flag set.
// Proxmark3 prints the same bytes as "Raw" for this tag.
const _testFrame = '96 6D 80 00 03 9F 00 01 12 3B 00 00 00';

// Frames built by the firmware's CLI (fdxb_build_frame) for the same fields.
const _cliFrames = {
  (999, 112233): '966D8000039F0001123B000000',
  (985, 123456789012): '2858997D3A6F0001450B000000',
  (1023, 274877906943): 'FFFFFFFFFFFF0001ABCF000000',
  (0, 0): '00000000000000011021000000',
};

// Answers scans with [frame] and keeps the requests, like a firmware with the
// FDX-B commands. With [supported] false it answers like one without them.
class _FdxbCommunicator extends ChameleonCommunicator {
  Uint8List frame = Uint8List(0);
  bool supported = true;
  final requests = <(ChameleonCommand, Uint8List?)>[];

  _FdxbCommunicator() : super(Logger(level: Level.off));

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    requests.add((cmd, data));
    final scan = cmd == ChameleonCommand.scanFdxbTag;
    return ChameleonMessage(
      command: cmd.value,
      status: scan && !supported ? 0x67 : 0,
      data: scan && supported ? frame : Uint8List(0),
    );
  }
}

void main() {
  test('fdxbCrc16 is the CRC of the identification code bytes', () {
    final frame = hexToBytes(_testFrame);
    expect(fdxbCrc16(frame.sublist(0, 8)), 0x123B);
    expect(fdxbCrc16(Uint8List(8)), 0);
  });

  test('FdxbCard reads the fields of a frame', () {
    final card = FdxbCard.fromUID(_testFrame);

    expect(card.type, TagType.fdxb);
    expect(card.countryCode, 999);
    expect(card.nationalCode, 112233);
    expect(card.isAnimal, isTrue);
    expect(card.hasDataBlock, isFalse);
    expect(card.trailer, 0);
    expect(card.crcValid, isTrue);
    expect(card.animalCode, '999 000000112233');
    expect(card.toString(), _testFrame);
    expect(card.toViewableString(), '999 000000112233 ($_testFrame)');
  });

  test('FdxbCard reads the data block flag and the trailer', () {
    // Built by the firmware's CLI: 999, national code 1, extended data 0x016A
    final card = FdxbCard.fromUID('80000000039F800139EC568000');

    expect(card.countryCode, 999);
    expect(card.nationalCode, 1);
    expect(card.hasDataBlock, isTrue);
    expect(card.trailer, 0x016A);
    expect(card.crcValid, isTrue);
  });

  test('FdxbCard.fromFields builds the frames of the firmware CLI', () {
    for (final entry in _cliFrames.entries) {
      final card = FdxbCard.fromFields(
        countryCode: entry.key.$1,
        nationalCode: entry.key.$2,
      );
      expect(bytesToHex(card.uid).toUpperCase(), entry.value);
      expect(card.countryCode, entry.key.$1);
      expect(card.nationalCode, entry.key.$2);
      expect(card.isAnimal, isTrue);
      expect(card.crcValid, isTrue);
    }
  });

  test('FdxbCard.fromFields refuses codes that do not fit', () {
    for (final codes in [(-1, 1), (1024, 1), (999, -1), (999, 274877906944)]) {
      expect(
        () =>
            FdxbCard.fromFields(countryCode: codes.$1, nationalCode: codes.$2),
        throwsRangeError,
      );
    }
  });

  test('withCodes keeps the other fields and computes the CRC again', () {
    final scanned = FdxbCard.fromUID('80000000039F800139EC568000');
    final changed = scanned.withCodes(countryCode: 985, nationalCode: 42);

    expect(changed.countryCode, 985);
    expect(changed.nationalCode, 42);
    expect(changed.hasDataBlock, isTrue);
    expect(changed.trailer, 0x016A);
    expect(changed.isAnimal, isTrue);
    expect(changed.crcValid, isTrue);
    // The frame it came from is left alone
    expect(scanned.nationalCode, 1);

    // Built by the firmware's CLI without the animal flag: 999/7, then 999/8
    final notAnimal = FdxbCard.fromUID('E0000000039F0000BFED000000');
    expect(notAnimal.isAnimal, isFalse);
    expect(
      bytesToHex(notAnimal.withCodes(countryCode: 999, nationalCode: 8).uid)
          .toUpperCase(),
      '10000000039F0000F260000000',
    );
  });

  test('a damaged bit is seen by the CRC', () {
    final frame = hexToBytes(_testFrame);
    for (var bit = 0; bit < 80; bit++) {
      final damaged = Uint8List.fromList(frame);
      damaged[bit ~/ 8] ^= 0x80 >> (bit % 8);
      expect(FdxbCard.fromBytes(damaged).crcValid, isFalse, reason: 'bit $bit');
    }
  });

  test('a UID of another length is shown as it is', () {
    final card = FdxbCard.fromUID('96 6D 80');
    expect(card.isFrame, isFalse);
    expect(card.toViewableString(), '96 6D 80');
  });

  test('FDX-B is an LF type that can be saved and written, not emulated', () {
    // The number the firmware reserves for TAG_TYPE_FDXB; saved cards hold it
    expect(TagType.fdxb.value, 105);
    expect(numberToChameleonTag(TagType.fdxb.value), TagType.fdxb);
    expect(chameleonTagToFrequency(TagType.fdxb), TagFrequency.lf);
    expect(getTagTypesByFrequency(TagFrequency.lf), contains(TagType.fdxb));
    expect(uidSizeForLfTag(TagType.fdxb), 13);
    expect(isEmulatable(TagType.fdxb), isFalse);
    for (final type in TagType.values.where((t) => t != TagType.fdxb)) {
      expect(isEmulatable(type), isTrue, reason: type.name);
    }

    final saved = CardSave(uid: _testFrame, name: 'FDX-B', tag: TagType.fdxb);
    final imported = CardSave.fromJson(saved.toJson());
    expect(imported.tag, TagType.fdxb);
    expect(
      getLFCardFromUID(imported.tag, imported.uid).toViewableString(),
      '999 000000112233 ($_testFrame)',
    );
  });

  test(
    'readFdxb returns a frame, or null without a tag or the command',
    () async {
      final communicator = _FdxbCommunicator();
      expect(await communicator.readFdxb(), isNull);

      communicator.frame = hexToBytes(_testFrame);
      final card = await communicator.readFdxb();
      expect(card!.type, TagType.fdxb);
      expect(card.toString(), _testFrame);
      expect(communicator.requests.map((r) => r.$1.value), [3024, 3024]);

      // A firmware without the command answers with an error and no data
      communicator.supported = false;
      expect(await communicator.readFdxb(), isNull);
    },
  );

  test('a T55xx write sends the frame and is verified by reading back',
      () async {
    final communicator = _FdxbCommunicator();
    final frame = hexToBytes(_testFrame);
    communicator.frame = frame;
    final card = CardSave(uid: _testFrame, name: 'FDX-B', tag: TagType.fdxb);
    final writer = BaseT55XXCardHelper(communicator);
    writer.currentKey = '11223344';
    writer.newKey = '55667788';

    expect(await writer.writeData(card, (_) {}), isTrue);
    expect(communicator.requests.first.$1.value, 3025);
    // Older firmware: the new key, then the current key, the factory passwords
    // and no password, with no flags byte.
    expect(communicator.requests.first.$2, [
      ...frame,
      ...hexToBytes('55667788'),
      ...hexToBytes('11223344'),
      ...hexToBytes('51243648'),
      ...hexToBytes('19920427'),
      ...hexToBytes('00000000'),
    ]);
    expect(communicator.requests.last.$1.value, 3024);

    // Another tag, or none, in the field after the write
    communicator.frame = hexToBytes('2858997D3A6F0001450B000000');
    expect(await writer.writeData(card, (_) {}), isFalse);
    communicator.frame = Uint8List(0);
    expect(await writer.writeData(card, (_) {}), isFalse);
  });

  test('a frame of another length is not sent to the T55xx write', () async {
    final communicator = _FdxbCommunicator();
    final key = hexToBytes('51243648');
    for (final length in [0, 5, 12, 14]) {
      await expectLater(
          communicator.writeFdxbToT55XX(Uint8List(length), key, [key]),
          throwsArgumentError);
    }
    // A saved card with such a UID, with enough keys behind it to make up a
    // request of a length the firmware accepts
    final writer = BaseT55XXCardHelper(communicator);
    writer.currentKey = '11223344';
    writer.newKey = '55667788';
    final card = CardSave(uid: '01 02 03 04 05', name: 'x', tag: TagType.fdxb);
    await expectLater(writer.writeData(card, (_) {}), throwsArgumentError);
    expect(communicator.requests.where((request) => request.$1.value == 3025),
        isEmpty);
  });

  testWidgets('FDX-B gets the T55xx writer', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesProvider().load();
    final app = ChameleonGUIState(SharedPreferencesProvider())
      ..communicator = _FdxbCommunicator();
    late AppLocalizations localizations;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) {
            localizations = AppLocalizations.of(context)!;
            return const SizedBox();
          },
        ),
      ),
    );

    expect(
      AbstractWriteHelper.getClassByCardType(
        TagType.fdxb,
        app,
        () {},
        localizations,
      ),
      isA<BaseT55XXCardHelper>(),
    );
    expect(chameleonTagToString(TagType.fdxb, localizations), 'FDX-B');
  });

  testWidgets('the slot editor does not offer FDX-B as an LF type', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesProvider().load();
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ChameleonGUIState(SharedPreferencesProvider())
          ..communicator = _FdxbCommunicator(),
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDialog(
                context: context,
                builder: (_) => SlotEditMenu(
                  name: 'Empty',
                  isEnabled: false,
                  slotType: TagType.unknown,
                  frequency: TagFrequency.lf,
                  slot: 0,
                  update: (_, _, _) {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final dropdown = tester.widget<DropdownButton<TagType>>(
      find.byType(DropdownButton<TagType>),
    );
    final offered = dropdown.items!.map((item) => item.value).toList();
    expect(offered, contains(TagType.em410X));
    expect(offered, isNot(contains(TagType.fdxb)));
  });

  testWidgets('create an FDX-B card from its country and national code', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    await tester.binding.setSurfaceSize(const Size(1200, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => ChameleonGUIState(preferences),
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: CardCreateMenu(folderId: 'folder')),
        ),
      ),
    );
    final state = tester.state<CardCreateMenuState>(
      find.byType(CardCreateMenu),
    );
    await tester.tap(find.byType(DropdownButton<TagType>));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('FDX-B').last,
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('FDX-B').last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextFormField, 'UID'), findsNothing);
    expect(find.widgetWithText(TextFormField, 'Country code'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'National code'), findsOneWidget);
    state.nameController.text = 'Test tag';
    for (final values in [
      ('', ''),
      ('999', ''),
      ('1024', '112233'),
      ('999', '274877906944'),
    ]) {
      state.fdxbCountryCodeController.text = values.$1;
      state.fdxbNationalCodeController.text = values.$2;
      await tester.tap(find.text('Create').last);
      await tester.pumpAndSettle();
      expect(preferences.getCards(), isEmpty);
    }
    state.fdxbCountryCodeController.text = '999';
    state.fdxbNationalCodeController.text = '112233';
    await tester.tap(find.text('Create').last);
    await tester.pumpAndSettle();
    final saved = preferences.getCards().single;
    expect(saved.uid, _testFrame);
    expect(saved.tag, TagType.fdxb);
    expect(saved.folderId, 'folder');
    expect(tester.takeException(), isNull);
  });

  testWidgets('view and edit an FDX-B card, keeping the rest of its frame', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    // Built by the firmware's CLI: 999, national code 1, extended data 0x016A
    final saved = CardSave(
      name: 'Test tag',
      tag: TagType.fdxb,
      uid: '80 00 00 00 03 9F 80 01 39 EC 56 80 00',
      folderId: 'folder',
    );
    preferences.setCards([saved]);
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => ChameleonGUIState(preferences),
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CardViewMenu(tagSave: saved, onMove: (_) async {}),
          ),
        ),
      ),
    );
    expect(find.text('Country code: 999'), findsOneWidget);
    expect(find.text('National code: 000000000001'), findsOneWidget);
    expect(find.text('UID: ${saved.uid}'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.edit));
    await tester.pumpAndSettle();
    final edit = tester.state<CardEditMenuState>(find.byType(CardEditMenu));
    expect(edit.fdxbCountryCodeController.text, '999');
    expect(edit.fdxbNationalCodeController.text, '1');
    expect(find.widgetWithText(TextFormField, 'UID'), findsNothing);
    edit.nameController.text = 'Renamed';
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect(preferences.getCards().single.uid, saved.uid);
    expect(find.text('Renamed'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.edit));
    await tester.pumpAndSettle();
    final changed = tester.state<CardEditMenuState>(find.byType(CardEditMenu));
    for (final values in [('', '1'), ('1024', '1'), ('999', '274877906944')]) {
      changed.fdxbCountryCodeController.text = values.$1;
      changed.fdxbNationalCodeController.text = values.$2;
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(find.byType(CardEditMenu), findsOneWidget);
      expect(preferences.getCards().single.uid, saved.uid);
    }
    changed.fdxbCountryCodeController.text = '985';
    changed.fdxbNationalCodeController.text = '42';
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    final updated = preferences.getCards().single;
    // Built by the firmware's CLI: 985, national code 42, extended data 0x016A
    expect(updated.uid, '54 00 00 00 02 6F 80 01 95 82 56 80 00');
    expect(updated.id, saved.id);
    expect(updated.folderId, 'folder');
    expect(find.text('Country code: 985'), findsOneWidget);
    expect(find.text('National code: 000000000042'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
