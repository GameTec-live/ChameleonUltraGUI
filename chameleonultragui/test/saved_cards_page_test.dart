import 'dart:typed_data';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/element_button.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:chameleonultragui/sync/local_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

CardSave card(int i, {String? name}) => CardSave(
  id: 'card-$i',
  uid: '01 02 03 04',
  name: name ?? 'Card $i',
  tag: TagType.mifare1K,
);

void main() {
  late SharedPreferencesProvider prefs;
  late ChameleonGUIState appState;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = SharedPreferencesProvider();
    await prefs.load();
    appState = ChameleonGUIState(prefs);
  });

  Future<void> pumpPage(WidgetTester tester, Size size) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: appState,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SavedCardsPage(),
        ),
      ),
    );
  }

  // The page shows two grids: cards first, dictionaries second.
  Finder gridScrollable(int index) => find.descendant(
    of: find.byType(AlignedGridView).at(index),
    matching: find.byType(Scrollable),
  );

  for (final (name, size, columns) in [
    ('wide', const Size(1200, 900), 2),
    ('narrow', const Size(400, 900), 1),
  ]) {
    testWidgets('$name layout only builds visible tiles', (tester) async {
      prefs.setCards([for (var i = 0; i < 100; i++) card(i)]);
      prefs.setDictionaries([
        for (var i = 0; i < 100; i++)
          Dictionary(id: 'dict-$i', name: 'Dict $i', keyLength: 12),
      ]);
      await pumpPage(tester, size);

      expect(
        tester.widgetList(find.byType(ElementButton, skipOffstage: false)),
        hasLength(lessThan(40)),
      );
      final first = tester.getTopLeft(find.text('Card 0'));
      final second = tester.getTopLeft(find.text('Card 1'));
      expect(second.dy == first.dy, columns == 2);

      for (final (index, label) in ['Card 99', 'Dict 99'].indexed) {
        expect(find.text(label, skipOffstage: false), findsNothing);
        await tester.scrollUntilVisible(
          find.text(label),
          500,
          scrollable: gridScrollable(index),
        );
        expect(find.text(label), findsOneWidget);
      }
    });
  }

  testWidgets('grid that fits does not scroll', (tester) async {
    prefs.setCards([card(0)]);
    await pumpPage(tester, const Size(1200, 900));

    final position = tester.state<ScrollableState>(gridScrollable(0)).position;
    expect(position.physics.shouldAcceptUserOffset(position), isFalse);
  });

  testWidgets('page shows saves, sync writes and imports', (tester) async {
    prefs.setCards([card(0, name: 'Saved')]);
    await pumpPage(tester, const Size(1200, 900));
    expect(find.text('Saved'), findsOneWidget);

    PreferencesSource(prefs.preferences)
        .write('cards', 'card-0', card(0, name: 'Synced').toJson());
    appState.changesMade();
    await tester.pump();
    expect(find.text('Synced'), findsOneWidget);

    final backup = prefs.dumpSettingsToJson().replaceAll('Synced', 'Imported');
    prefs.restoreSettingsFromJson(backup);
    appState.changesMade();
    await tester.pump();
    expect(find.text('Imported'), findsOneWidget);
  });

  test('changing returned cards and dictionaries does not leak', () {
    prefs.setCards([
      card(0)..data = [Uint8List(16)],
    ]);
    prefs.setDictionaries([
      Dictionary(id: 'dict', name: 'Dict', keyLength: 12, keys: [Uint8List(6)]),
    ]);

    prefs.getCards()
      ..first.name = 'changed'
      ..first.data.first[0] = 1
      ..add(card(1));
    prefs.getDictionaries()
      ..first.name = 'changed'
      ..first.keys.first[0] = 1
      ..clear();

    expect(prefs.getCards().single.name, 'Card 0');
    expect(prefs.getCards().single.data.first[0], 0);
    expect(prefs.getDictionaries().single.name, 'Dict');
    expect(prefs.getDictionaries().single.keys.first[0], 0);
  });
}
