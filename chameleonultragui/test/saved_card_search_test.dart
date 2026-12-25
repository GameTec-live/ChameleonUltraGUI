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

/// Counts how often the library is decoded.
class _AppState extends ChameleonGUIState {
  int reads = 0;

  _AppState(super.sharedPreferencesProvider);

  @override
  SharedPreferencesProvider get sharedPreferencesProvider {
    reads++;
    return super.sharedPreferencesProvider;
  }
}

void main() {
  late SharedPreferencesProvider prefs;
  late _AppState appState;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = SharedPreferencesProvider();
    await prefs.load();
    prefs.setCardFolders([
      CardFolder(id: 'building', name: 'Building'),
      CardFolder(id: 'floor', name: 'Second floor', parentId: 'building'),
      CardFolder(id: 'loop', name: 'Loop', parentId: 'loop'),
    ]);
    prefs.setCards([
      CardSave(
        id: 'office',
        uid: '04 A1 B2 C3',
        name: 'Office',
        tag: TagType.mifare1K,
        folderId: 'floor',
      ),
      CardSave(uid: '0102030405', name: 'Garage', tag: TagType.em410X),
      CardSave(
        uid: '99 99 99 99',
        name: 'Lost',
        tag: TagType.mifare1K,
        folderId: 'loop',
      ),
    ]);
    appState = _AppState(prefs);
  });

  Future<void> openSearch(WidgetTester tester, Size size) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<ChameleonGUIState>.value(
        value: appState,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SavedCardsPage(),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Search cards by name or UID'));
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.pumpAndSettle();
  }

  for (final (layout, size) in [
    ('wide', const Size(1200, 900)),
    ('narrow', const Size(400, 900)),
  ]) {
    testWidgets('$layout: finds cards by name and UID in every folder', (
      tester,
    ) async {
      await openSearch(tester, size);
      expect(find.byType(ListTile), findsNWidgets(3));

      for (final query in ['offi', ' OFFICE ', 'a1b2', 'A1 B2', '04:a1:b2']) {
        await search(tester, query);
        expect(find.byType(ListTile), findsOneWidget, reason: query);
        expect(find.text('Office'), findsOneWidget, reason: query);
        expect(find.text('Building / Second floor'), findsOneWidget);
      }

      await search(tester, '01 02');
      expect(find.text('Garage'), findsOneWidget);
      expect(find.byIcon(Icons.folder), findsNothing);

      await search(tester, '-');
      expect(find.text('No matching cards'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNWidgets(3));
    });
  }

  testWidgets('a result has the actions of a tile and stays up to date', (
    tester,
  ) async {
    await openSearch(tester, const Size(1200, 900));
    await search(tester, 'office');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    Finder action(String tooltip) => find.descendant(
      of: find.byType(CardViewMenu),
      matching: find.byTooltip(tooltip),
    );

    await tester.tap(find.text('Office'));
    await tester.pumpAndSettle();
    for (final tooltip in ['Move card', 'Edit Card', 'Export', 'Delete']) {
      expect(action(tooltip), findsOneWidget, reason: tooltip);
    }

    await tester.tap(action('Move card'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SimpleDialogOption, 'Building'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Building'), findsOneWidget);
    expect(find.text('Building / Second floor'), findsNothing);

    await tester.tap(find.text('Office'));
    await tester.pumpAndSettle();
    await tester.tap(action('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('No matching cards'), findsOneWidget);
    expect(prefs.getCards().map((card) => card.id), isNot(contains('office')));
  });

  testWidgets('typing does not decode the library again', (tester) async {
    prefs.setCards([
      for (var i = 0; i < 500; i++)
        CardSave(uid: '01 02 03 04', name: 'Card $i', tag: TagType.mifare1K),
    ]);
    await openSearch(tester, const Size(1200, 900));

    final reads = appState.reads;
    await search(tester, 'c');
    expect(find.byType(ListTile).evaluate().length, lessThan(40));
    await search(tester, 'card 49');
    expect(find.text('Card 499'), findsOneWidget);
    expect(appState.reads, reads);
  });
}
