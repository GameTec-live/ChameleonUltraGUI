import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _File extends PlatformFile {
  @override
  final String name;

  /// Reading fails if this is null.
  final List<int>? bytes;

  _File(this.name, this.bytes);

  @override
  Uri get uri => Uri.parse('content://files/$name');

  @override
  Future<Uint8List> readAsBytes() async => bytes == null
      ? throw FileSystemException('Permission denied', name)
      : Uint8List.fromList(bytes!);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePickerPlatform {
  /// Null is a cancelled dialog.
  PlatformFile? file;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => file;
}

String _hex(int length, [int seed = 1]) =>
    bytesToHex(Uint8List.fromList([for (var i = 0; i < length; i++) i + seed]));

const _block0 = '01020304040804000000000000000000';

String _pm3(int blocks) => jsonEncode({
  'Created': 'proxmark3',
  'FileType': 'mfcard',
  'Card': {'UID': '01020304', 'ATQA': '0400', 'SAK': '08'},
  'blocks': {
    for (var i = 0; i < blocks; i++) '$i': i == 0 ? _block0 : _hex(16),
  },
}).replaceFirst('"Created":"proxmark3"', '"Created": "proxmark3"');

String _flipperNfc(int blocks) => [
  'Filetype: Flipper NFC device',
  'UID: 01 02 03 04',
  'ATQA: 00 04',
  'SAK: 08',
  for (var i = 0; i < blocks; i++)
    'Block $i: ${i == 1 ? List.filled(16, '??').join(' ') : _hex(16)}',
].join('\n');

String _mct(int sectors) => [
  for (var sector = 0; sector < sectors; sector++) ...[
    '+Sector: $sector',
    for (var i = 0; i < 4; i++) sector + i == 0 ? _block0 : _hex(16),
  ],
].join('\n');

String _flipperRfid(String type, String data) =>
    'Filetype: Flipper RFID key\nVersion: 1\nKey type: $type\nData: $data\n';

final _card = CardSave(
  uid: '01 02 03 04',
  name: 'Exported',
  tag: TagType.mifare1K,
  data: [for (var i = 0; i < 64; i++) Uint8List(16)],
);

String _cardFolder({
  String root = 'root',
  String? childParent = 'root',
  String cardFolder = 'child',
  String uid = '01 02 03 04',
}) => CardFolderBundle(
  rootFolderId: root,
  folders: [
    CardFolder(id: 'root', name: 'Building', parentId: 'not exported'),
    CardFolder(id: 'child', name: 'Floor', parentId: childParent),
  ],
  cards: [
    CardSave(uid: uid, name: 'Door', tag: TagType.em410X, folderId: cardFolder),
  ],
).toJson();

String _dictionaryFolder({String dictionaryFolder = 'root'}) =>
    DictionaryFolderBundle(
      rootFolderId: 'root',
      folders: [DictionaryFolder(id: 'root', name: 'Building')],
      dictionaries: [
        Dictionary(
          name: 'Keys',
          keyLength: 12,
          keys: [Uint8List(6)],
          folderId: dictionaryFolder,
        ),
      ],
    ).toJson();

void main() {
  late SharedPreferencesProvider prefs;
  late _Picker picker;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = SharedPreferencesProvider();
    await prefs.load();
    final original = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker = _Picker();
    addTearDown(() => FilePickerPlatform.instance = original);
  });

  Future<void> import(
    WidgetTester tester,
    String button,
    PlatformFile? file,
  ) async {
    picker.file = file;
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1200, 1600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: ChameleonGUIState(prefs),
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SavedCardsPage(),
        ),
      ),
    );
    await tester.tap(find.byTooltip(button));
    await tester.pumpAndSettle();
  }

  void expectNothingSaved() {
    expect(prefs.preferences.getKeys(), isEmpty);
  }

  const badCard = 'Not a supported card file, or it is damaged';
  const badDictionary = 'Not a dictionary, or it has no valid keys';
  const badFolder = 'This is not a valid folder export.';
  const badDictionaryFolder = 'This is not a valid dictionary folder export.';
  String couldNotLoad(String reason) => 'Could not load file.x: $reason';

  for (final button in ['Import card', 'Import dictionary']) {
    testWidgets('$button: cancelling the file dialog is silent', (
      tester,
    ) async {
      await import(tester, button, null);
      expect(find.byType(SnackBar), findsNothing);
      expectNothingSaved();
    });
  }

  for (final (button, problem, bytes, message) in [
    ('Import card', 'empty', <int>[], couldNotLoad('Empty')),
    (
      'Import card',
      'unreadable',
      null,
      couldNotLoad("FileSystemException: Permission denied, path = 'file.x'"),
    ),
    ('Import card', 'binary', [0, 255, 1], couldNotLoad(badCard)),
    for (final (problem, source) in [
      ('plain text', 'hello'),
      ('text with the size of a dump', 'x' * 1024),
      ('unrelated JSON', '{"a": 1}'),
      ('cut off JSON', _card.toJson().substring(0, 1024)),
      ('bad UID', _card.toJson().replaceFirst('01 02', '0Z 02')),
      ('damaged Proxmark3', _pm3(30)),
      ('cut off Flipper NFC', _flipperNfc(30)),
      ('cut off Flipper NFC block', '${_flipperNfc(63)}\nBlock 63: 01 02'),
      ('cut off MIFARE Classic Tool', '${_mct(3)}\n+Sector: 3\n${_hex(16)}'),
      ('cut off Flipper RFID', _flipperRfid('EM4100', '01 02')),
      ('cut off folder', _cardFolder().substring(0, 200)),
      ('dictionary folder', _dictionaryFolder()),
    ])
      ('Import card', problem, utf8.encode(source), couldNotLoad(badCard)),
    for (final (problem, source) in [
      ('folder without its root', _cardFolder(root: 'gone')),
      ('folder with a loop', _cardFolder(childParent: 'child')),
      ('folder with a stray card', _cardFolder(cardFolder: 'gone')),
      ('folder with a broken card', _cardFolder(uid: '01 02')),
    ])
      ('Import card', problem, utf8.encode(source), badFolder),
    ('Import dictionary', 'empty', <int>[], couldNotLoad('Empty')),
    ('Import dictionary', 'binary', [0, 255], couldNotLoad(badDictionary)),
    for (final (problem, source) in [
      ('no keys', '# only a comment\nnot a key'),
      ('card file', _card.toJson()),
      ('cut off folder', _dictionaryFolder().substring(0, 150)),
    ])
      (
        'Import dictionary',
        problem,
        utf8.encode(source),
        couldNotLoad(badDictionary),
      ),
    (
      'Import dictionary',
      'folder with a stray dictionary',
      utf8.encode(_dictionaryFolder(dictionaryFolder: 'gone')),
      badDictionaryFolder,
    ),
  ]) {
    testWidgets('$button: $problem says why it failed', (tester) async {
      await import(tester, button, _File('file.x', bytes));
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text(message), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expectNothingSaved();
    });
  }

  for (final (format, source, tag, blocks) in [
    ('app JSON', _card.toJson(), TagType.mifare1K, 64),
    ('Proxmark3 JSON', _pm3(64), TagType.mifare1K, 64),
    ('Flipper NFC', _flipperNfc(256), TagType.mifare4K, 256),
    ('MIFARE Classic Tool', _mct(16), TagType.mifare1K, 64),
    (
      'MIFARE Classic Tool, last newline',
      '${_mct(16)}\r\n',
      TagType.mifare1K,
      64,
    ),
    ('MIFARE Classic Tool, some sectors', _mct(2), TagType.unknown, 8),
    ('Flipper EM4100', _flipperRfid('EM4100', _hex(5)), TagType.em410X64, 0),
    ('Flipper H10301', _flipperRfid('H10301', _hex(3)), TagType.hidProx, 0),
    ('Flipper, other', _flipperRfid('AWID', _hex(9)), TagType.unknown, 0),
  ]) {
    testWidgets('imports $format', (tester) async {
      await import(
        tester,
        'Import card',
        _File('Front door.x', utf8.encode(source)),
      );
      expect(find.byType(SnackBar), findsNothing);
      final card = prefs.getCards().single;
      expect(card.name, 'Front door');
      expect(card.tag, tag);
      expect(card.data, hasLength(blocks));
    });
  }

  testWidgets('imports a raw dump, but not with a cut off UID', (tester) async {
    final dump = Uint8List(1024)..setAll(0, hexToBytes(_block0));
    await import(tester, 'Import card', _File('dump.bin', dump));

    final uid = find.widgetWithText(TextFormField, '01 02 03 04');
    await tester.enterText(uid, '01 02 0');
    await tester.tap(find.text('Save as 4 byte UID'));
    await tester.pumpAndSettle();
    expect(
      find.text('One of the fields is filled in incorrectly'),
      findsOneWidget,
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expectNothingSaved();

    await tester.enterText(
      find.widgetWithText(TextFormField, '01 02 0'),
      '01 02 03 04',
    );
    await tester.tap(find.text('Save as 4 byte UID'));
    await tester.pumpAndSettle();
    final card = prefs.getCards().single;
    expect(card.uid, '01 02 03 04');
    expect(card.data, hasLength(64));
  });

  testWidgets('a raw dump that does not fit the type is not saved', (
    tester,
  ) async {
    await import(tester, 'Import card', _File('dump.bin', Uint8List(180)));
    await tester.enterText(find.byType(TextFormField).at(1), '08');
    await tester.tap(find.byType(DropdownButton<TagType>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mifare Classic 1K').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save as 7 byte UID'));
    await tester.pumpAndSettle();
    expect(
      find.text('One of the fields is filled in incorrectly'),
      findsOneWidget,
    );
    expectNothingSaved();
  });

  testWidgets('imports a card folder', (tester) async {
    await import(
      tester,
      'Import card',
      _File('Building.json', utf8.encode(_cardFolder(uid: '01 02 03 04 05'))),
    );
    expect(find.byType(SnackBar), findsNothing);
    final [root, child] = prefs.getCardFolders();
    expect(root.parentId, isNull);
    expect(child.parentId, root.id);
    expect(prefs.getCards().single.folderId, child.id);
  });

  testWidgets('imports a dictionary and a dictionary folder', (tester) async {
    await import(
      tester,
      'Import dictionary',
      _File('mifare.dic', utf8.encode('# default\nFFFFFFFFFFFF\nA0A1A2A3A4A5')),
    );
    await import(
      tester,
      'Import dictionary',
      _File('Building.json', utf8.encode(_dictionaryFolder())),
    );
    expect(find.byType(SnackBar), findsNothing);
    final [plain, bundled] = prefs.getDictionaries();
    expect(plain.name, 'mifare');
    expect(plain.keys, hasLength(2));
    expect(bundled.folderId, prefs.getDictionaryFolders().single.id);
  });
}
