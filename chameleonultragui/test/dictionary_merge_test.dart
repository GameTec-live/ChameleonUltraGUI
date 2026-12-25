import 'dart:math';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/dictionary/export.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const targetKey = '000000000001';
const alphaKey = '00000000000a';
const betaKey = '00000000000b';

Dictionary dictionary(String name, List<String> keys) => Dictionary(
  id: name.toLowerCase(),
  name: name,
  keys: keys.map(hexToBytes).toList(),
  keyLength: keys.first.length,
);

/// Two different keys that share an [Object.hashAll] value. The hash is seeded
/// per run, so the pair has to be searched for (~40k attempts expected).
List<String> collidingKeys() {
  final random = Random(1);
  final seen = <int, Uint8List>{};
  while (true) {
    final key = Uint8List.fromList(
      List.generate(6, (_) => random.nextInt(256)),
    );
    final other = seen.putIfAbsent(Object.hashAll(key), () => key);
    if (!listEquals(other, key)) return [bytesToHex(other), bytesToHex(key)];
  }
}

/// Saves [saved] and opens the search UI built by [delegate] on top of it.
Future<ChameleonGUIState> openSearch(
  WidgetTester tester,
  List<Dictionary> saved,
  SearchDelegate<String> Function(List<Dictionary> dicts) delegate,
) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = SharedPreferencesProvider();
  await preferences.load();
  preferences.setDictionaries(saved);
  final app = ChameleonGUIState(preferences);
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: app,
      child: const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(),
      ),
    ),
  );
  showSearch<String>(
    context: tester.element(find.byType(Scaffold)),
    delegate: delegate(preferences.getDictionaries()),
  );
  await tester.pumpAndSettle();
  return app;
}

Future<ChameleonGUIState> openMerge(
  WidgetTester tester,
  List<Dictionary> saved,
) => openSearch(
  tester,
  saved,
  (dicts) =>
      DictMergeDelegate(dicts, dicts.firstWhere((dict) => dict.id == 'target')),
);

Future<void> search(
  WidgetTester tester,
  String query, {
  bool submit = false,
}) async {
  await tester.enterText(find.byType(TextField), query);
  if (submit) await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
}

Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> merge(WidgetTester tester) =>
    tapAndSettle(tester, find.byIcon(Icons.merge));

List<String> savedKeys(ChameleonGUIState app, String id) => app
    .sharedPreferencesProvider
    .getDictionaries()
    .firstWhere((dict) => dict.id == id)
    .keys
    .map(bytesToHex)
    .toList();

bool isTicked(WidgetTester tester, String name) => tester
    .widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, name))
    .value!;

void main() {
  group('merge', () {
    final saved = [
      dictionary('Beta', [betaKey]),
      dictionary('Alpha', [alphaKey]),
      dictionary('Target', [targetKey]),
    ];

    testWidgets('merges the dictionary ticked in a filtered list', (
      tester,
    ) async {
      final app = await openMerge(tester, saved);
      await search(tester, 'alpha');
      await tapAndSettle(tester, find.text('Alpha'));
      await search(tester, '');
      await merge(tester);
      expect(savedKeys(app, 'target'), [targetKey, alphaKey]);
      expect(savedKeys(app, 'beta'), [betaKey]);
    });

    testWidgets('ticks still work after submitting the search', (tester) async {
      final app = await openMerge(tester, saved);
      await search(tester, 'beta', submit: true);
      await tapAndSettle(tester, find.text('Beta'));
      expect(isTicked(tester, 'Beta'), isTrue);

      await merge(tester);
      expect(savedKeys(app, 'target'), [targetKey, betaKey]);
    });

    testWidgets('ticking does not notify the whole app', (tester) async {
      final app = await openMerge(tester, saved);
      var notifications = 0;
      app.addListener(() => notifications++);
      await tapAndSettle(tester, find.text('Alpha'));
      expect(isTicked(tester, 'Alpha'), isTrue);
      expect(notifications, 0);
    });

    testWidgets('only offers dictionaries with the same key length', (
      tester,
    ) async {
      await openMerge(tester, [
        ...saved,
        dictionary('T55xx', ['51243648']),
      ]);
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('T55xx'), findsNothing);
    });
  });

  group('add recovered keys', () {
    testWidgets('works after submitting, skips known keys and keeps order', (
      tester,
    ) async {
      final app = await openSearch(
        tester,
        [
          dictionary('Beta', [betaKey]),
          dictionary('Alpha', [alphaKey]),
        ],
        (dicts) => DictSearchDelegate(
          dicts..sort((a, b) => a.name.compareTo(b.name)),
          [hexToBytes(betaKey), hexToBytes(targetKey)],
        ),
      );
      await search(tester, 'beta', submit: true);
      await tapAndSettle(tester, find.text('Beta'));

      expect(savedKeys(app, 'beta'), [betaKey, targetKey]);
      expect(savedKeys(app, 'alpha'), [alphaKey]);
      expect(
        app.sharedPreferencesProvider.getDictionaries().map((d) => d.name),
        ['Beta', 'Alpha'],
      );
    });

    testWidgets('only offers dictionaries with the same key length', (
      tester,
    ) async {
      await openSearch(tester, [
        dictionary('Alpha', [alphaKey]),
        dictionary('T55xx', ['51243648']),
      ], (dicts) => DictSearchDelegate(dicts, [hexToBytes(targetKey)]));
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('T55xx'), findsNothing);
    });
  });

  testWidgets('merging keeps different keys that share a hash', (tester) async {
    final keys = collidingKeys();
    final app = await openMerge(tester, [
      dictionary('Target', [keys.first]),
      dictionary('Alpha', keys),
    ]);
    await tapAndSettle(tester, find.text('Alpha'));
    await merge(tester);
    expect(savedKeys(app, 'target'), keys);
  });
}
