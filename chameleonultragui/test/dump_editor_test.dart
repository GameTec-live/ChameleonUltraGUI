import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/pages/dump_editor.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/ndef.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _empty = Uint8List(0);
Uint8List _block(int value, [int length = 16]) =>
    Uint8List.fromList(List.filled(length, value));

/// MIFARE Classic dump whose blocks are filled with their own number.
List<Uint8List> _classic(int count, {Set<int> missing = const {}}) => [
  for (int i = 0; i < count; i++) missing.contains(i) ? _empty : _block(i),
];

/// Opens the editor and returns the list that receives every saved dump.
Future<List<List<Uint8List>>> _open(
  WidgetTester tester,
  TagType tag,
  List<Uint8List> data, {
  List<CardSave> savedCards = const [],
}) async {
  SharedPreferences.setMockInitialValues({
    'cards': savedCards.map((card) => card.toJson()).toList(),
  });
  final preferences = SharedPreferencesProvider();
  await preferences.load();
  final saved = <List<Uint8List>>[];
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => ChameleonGUIState(preferences),
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: DumpEditor(
          cardSave: CardSave(uid: '', name: 'Current', tag: tag, data: data),
          onSave: saved.add,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return saved;
}

DumpEditorState _state(WidgetTester tester) =>
    tester.state(find.byType(DumpEditor));

/// Types [text] at [offset] through the text input, like a keyboard would.
Future<void> _type(
  WidgetTester tester,
  int controllerIndex,
  int offset,
  String text,
) async {
  final controller = _state(tester).controllers[controllerIndex];
  final field = find.byWidgetPredicate(
    (widget) => widget is EditableText && widget.controller == controller,
  );
  await tester.showKeyboard(field);
  controller.selection = TextSelection.collapsed(offset: offset);
  await tester.pump();
  tester.testTextInput.updateEditingValue(
    TextEditingValue(
      text: controller.text.replaceRange(offset, offset, text),
      selection: TextSelection.collapsed(offset: offset + text.length),
    ),
  );
  await tester.pump();
}

Future<void> _save(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.save));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final font = rootBundle.load('assets/fonts/RobotoMono-Regular.ttf');
    await (FontLoader('RobotoMono')..addFont(font)).load();
  });

  const missingLine = '-- -- -- -- -- -- -- -- -- -- -- -- -- -- -- --';

  testWidgets(
    'missing Classic blocks keep their line and stay missing on save',
    (tester) async {
      // 60 of 64 blocks: the last sector is absent altogether.
      final data = _classic(60, missing: {0, 1, 7});
      final saved = await _open(tester, TagType.mifare1K, data);
      final controllers = _state(tester).controllers;

      final sector0 = controllers[0].text.split('\n');
      expect(sector0.sublist(0, 2), [missingLine, missingLine]);
      expect(sector0[2], startsWith('02 02'));
      expect(controllers[1].text.split('\n')[3], missingLine);
      expect(controllers[15].text.split('\n'), List.filled(4, missingLine));

      await _type(tester, 0, 2 * 48, 'FF');
      await _save(tester);
      expect(
        saved.single.sublist(0, 60),
        [...data]..[2] = Uint8List.fromList([0xFF, ...List.filled(15, 2)]),
      );
      expect(saved.single.sublist(60), everyElement(isEmpty));
    },
  );

  testWidgets('a missing block can be filled in, but only completely', (
    tester,
  ) async {
    final saved = await _open(
      tester,
      TagType.mifare1K,
      _classic(64, missing: {1, 2}),
    );

    // "-A" must not reach int.parse, which would read it as -10.
    await _type(tester, 0, 48 + 1, 'A');
    await _save(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(saved, isEmpty);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(_state(tester).hasUnsavedChanges, isTrue);

    await _type(tester, 0, 48, 'AB' * 16);
    await _save(tester);
    expect(saved.single[1], _block(0xAB));
    expect(saved.single[2], isEmpty);
  });

  testWidgets('partial Ultralight dumps can be saved', (tester) async {
    final data = [
      for (int page = 0; page < 16; page++)
        page == 5 ? _empty : _block(page, 4),
    ];
    final saved = await _open(tester, TagType.ultralight, data);
    final controller = _state(tester).controllers.single;
    expect(controller.text.split('\n')[5], '-- -- -- --');

    await _type(tester, 0, 6 * 12, 'FF');
    await _save(tester);
    expect(saved.single, [...data]..[6] = Uint8List.fromList([0xFF, 6, 6, 6]));
  });

  for (final insertMode in [false, true]) {
    testWidgets('odd digit counts are accepted (insert mode: $insertMode)', (
      tester,
    ) async {
      final data = _classic(64)..[0] = _block(0, 2);
      await _open(tester, TagType.mifare1K, data);
      final state = _state(tester)..isInsertMode = insertMode;

      await _type(tester, 0, 5, 'A');
      await _type(tester, 0, 7, ' ');
      expect(tester.takeException(), isNull);
      expect(state.controllers[0].text, startsWith('00 00 A\n01 01'));

      await _type(tester, 0, 7, 'BCD');
      expect(state.controllers[0].text, startsWith('00 00 AB CD\n01 01'));
    });

    testWidgets('edits never add lines (insert mode: $insertMode)', (
      tester,
    ) async {
      await _open(tester, TagType.mifare1K, _classic(64));
      final controller = (_state(
        tester,
      )..isInsertMode = insertMode).controllers[0];

      // Pasting several lines fills the current one.
      final line = List.filled(16, 'AA').join(' ');
      await _type(tester, 0, 0, '$line\n$line');
      final pasted = controller.text;
      expect(pasted.split('\n'), hasLength(4));
      expect(pasted, startsWith('$line\n01 01'));

      await _type(tester, 0, 4, '\n');
      expect(controller.text, pasted);
      expect(controller.selection.baseOffset, 4);
    });
  }

  testWidgets('a keystroke does not measure text again', (tester) async {
    await _open(tester, TagType.mifare4K, _classic(256));
    await _type(tester, 0, 0, 'A');

    int created = 0;
    void count(ObjectEvent event) {
      if (event is ObjectCreated && event.object is TextPainter) created++;
    }

    FlutterMemoryAllocations.instance.addListener(count);
    addTearDown(() => FlutterMemoryAllocations.instance.removeListener(count));
    await _type(tester, 0, 1, 'B');
    expect(_state(tester).controllers[0].text, startsWith('AB 00'));
    expect(created, 0);
  });

  testWidgets('blocks stay on one line on a phone', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _open(tester, TagType.mifare1K, _classic(64));

    final editable = tester
        .state<EditableTextState>(find.byType(EditableText).first)
        .renderEditable;
    expect(editable.size.height, closeTo(4 * editable.preferredLineHeight, 1));
  });

  testWidgets('unsaved state and NDEF button follow the text', (tester) async {
    final message = NdefCodec.encodeMessage([NdefRecord.uri('tel:1')]);
    final bytes = [0x03, message.length, ...message, 0xFE];
    final data = [for (int page = 0; page < 16; page++) _block(0, 4)];
    data[3] = Uint8List.fromList([0xE1, 0x10, 0x06, 0x00]);
    for (int i = 0; i < bytes.length; i++) {
      data[4 + i ~/ 4][i % 4] = bytes[i];
    }
    await _open(tester, TagType.ultralight, data);
    expect(find.text('NDEF'), findsOneWidget);

    await _type(tester, 0, 3 * 12, '0');
    expect(_state(tester).hasUnsavedChanges, isTrue);
    expect(find.text('NDEF'), findsNothing);

    await _type(tester, 0, 3 * 12, 'E');
    expect(_state(tester).hasUnsavedChanges, isFalse);
    expect(find.text('NDEF'), findsOneWidget);
  });

  testWidgets('compare lines up blocks after a missing one', (tester) async {
    final other = CardSave(
      uid: '',
      name: 'Other',
      tag: TagType.mifare1K,
      data: _classic(64, missing: {1})..[2] = _block(0xEE),
    );
    await _open(
      tester,
      TagType.mifare1K,
      _classic(64, missing: {1}),
      savedCards: [other],
    );
    await tester.tap(find.text('Compare'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();

    final text = tester
        .widget<SelectableText>(find.byType(SelectableText).first)
        .textSpan!
        .toPlainText();
    // Only block 2 differs; block 1 is missing from both dumps.
    expect('Other'.allMatches(text), hasLength(1));
    expect(text, contains('  1: $missingLine\n     Current\n  2: 02 02'));
    expect(text, contains('     Other\n  2: EE EE'));
    expect(text, contains('\n  3: 03 03'));
  });

  testWidgets('ACL dialog resets only invalid access bits to the default', (
    tester,
  ) async {
    Uint8List trailer(List<int> access) =>
        Uint8List.fromList([..._block(0, 6), ...access, ..._block(0, 7)]);
    final data = _classic(64, missing: {11})
      ..[3] = trailer([0x78, 0x77, 0x88])
      ..[7] = trailer([0, 0, 0]);
    await _open(tester, TagType.mifare1K, data);
    await tester.tap(find.text('ACL'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final trailers = [
      for (final controller in _state(tester).controllers)
        controller.text.split('\n').last,
    ];
    expect(trailers[0], contains('00 78 77 88 00'));
    expect(trailers[1], contains('00 FF 07 80 00'));
    expect(trailers[2], missingLine);
  });
}
