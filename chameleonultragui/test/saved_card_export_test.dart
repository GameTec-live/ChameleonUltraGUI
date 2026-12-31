import 'dart:typed_data';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/element_button.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final lfCard =
      CardSave(uid: 'DE AD BE EF 88', name: 'LF card', tag: TagType.em410X);
  final uidOnlyCard = CardSave(
      uid: '04 11 22 33 44 55 66', name: 'UID only', tag: TagType.ntag213);
  final dumpCard = CardSave(
      uid: '04 11 22 33 44 55 66',
      name: 'With dump',
      tag: TagType.ntag213,
      data: [
        Uint8List.fromList([0x04, 0x11, 0x22, 0xBF]),
        Uint8List.fromList([0x33, 0x44, 0x55, 0x66]),
      ]);

  test('the .bin export of a card is empty when the card has no dump', () {
    expect(getTagBinDump(lfCard), isEmpty);
    expect(getTagBinDump(uidOnlyCard), isEmpty);
    expect(getTagBinDump(dumpCard),
        [0x04, 0x11, 0x22, 0xBF, 0x33, 0x44, 0x55, 0x66]);
    // A MIFARE Classic card is exported in full, missing blocks as zeros
    final classic = CardSave(
        uid: '01 02 03 04', name: 'Classic', tag: TagType.mifare1K, data: []);
    expect(getTagBinDump(classic), Uint8List(1024));
  });

  testWidgets('the saved cards list offers .bin only for a card with a dump',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    preferences.setCards([lfCard, uidOnlyCard, dumpCard]);
    await tester.binding.setSurfaceSize(const Size(1400, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ChangeNotifierProvider(
      create: (_) => ChameleonGUIState(preferences),
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: SavedCardsPage()),
      ),
    ));
    await tester.pumpAndSettle();

    Future<void> openExport(String name) async {
      final card = find.ancestor(
          of: find.text(name), matching: find.byType(ElementButton));
      await tester
          .tap(find.descendant(of: card, matching: find.byTooltip('Export')));
      await tester.pumpAndSettle();
      expect(find.text('Select save format'), findsOneWidget);
    }

    Future<void> closeExport() async {
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('Select save format'), findsNothing);
    }

    for (final name in ['LF card', 'UID only']) {
      await openExport(name);
      expect(find.text('Save as .bin'), findsNothing, reason: name);
      expect(find.text('Save as .json'), findsOneWidget, reason: name);
      await closeExport();
    }

    await openExport('With dump');
    expect(find.text('Save as .bin'), findsOneWidget);
    expect(find.text('Save as .json'), findsOneWidget);
    await closeExport();
    expect(tester.takeException(), isNull);
  });
}
