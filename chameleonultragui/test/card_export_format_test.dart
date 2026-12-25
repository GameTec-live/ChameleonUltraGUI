import 'dart:typed_data';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/view.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('both export dialogs offer .bin only when there is a dump', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = SharedPreferencesProvider();
    await prefs.load();
    final appState = ChameleonGUIState(prefs);
    final pages = [Uint8List(4)];

    for (final (tag, data, bin) in [
      (TagType.em410X, <Uint8List>[], findsNothing),
      // Changing a card's type to LF keeps its old HF data
      (TagType.viking, pages, findsNothing),
      (TagType.hf14a4, <Uint8List>[], findsNothing),
      (TagType.ntag215, <Uint8List>[], findsNothing),
      (TagType.ntag215, pages, findsOneWidget),
      (TagType.mifare1K, <Uint8List>[], findsOneWidget),
    ]) {
      final card = CardSave(
        uid: '01 02 03 04',
        name: 'x',
        tag: tag,
        data: data,
      );
      prefs.setCards([card]);

      for (final home in [
        const SavedCardsPage(),
        CardViewMenu(tagSave: card, onMove: (_) async {}),
      ]) {
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: appState,
            child: MaterialApp(
              key: UniqueKey(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: home,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Export'));
        await tester.pumpAndSettle();
        expect(find.text('Save as .bin'), bin, reason: '$tag in $home');
        expect(find.text('Save as .json'), findsOneWidget);
      }
    }
  });
}
