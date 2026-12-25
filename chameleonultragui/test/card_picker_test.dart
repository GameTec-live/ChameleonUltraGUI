import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/card_list.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the picker with an HF card (Door) and an LF card (Gate). Tapped cards
/// are added to the returned list.
Future<List<String>> _openPicker(WidgetTester tester) async {
  final tapped = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showSearch<String>(
            context: context,
            delegate: CardSearchDelegate(
              cards: [
                CardSave(uid: '01', name: 'Door', tag: TagType.mifare1K),
                CardSave(uid: '02', name: 'Gate', tag: TagType.em410X),
              ],
              onTap: (card, close, _) {
                tapped.add(card.name);
                close(context, card.name);
              },
            ),
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return tapped;
}

Future<void> _pickFilter(WidgetTester tester, String label) async {
  await tester.tap(find.byType(DropdownButton<SearchFilter>));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the frequency filter applies at once', (tester) async {
    await _openPicker(tester);
    expect(find.text('Door'), findsOneWidget);
    expect(find.text('Gate'), findsOneWidget);

    await _pickFilter(tester, 'LF');
    expect(find.text('Door'), findsNothing);
    expect(find.text('Gate'), findsOneWidget);

    await _pickFilter(tester, 'HF');
    expect(find.text('Door'), findsOneWidget);
    expect(find.text('Gate'), findsNothing);
  });

  testWidgets('a card can be picked after pressing Enter', (tester) async {
    final tapped = await _openPicker(tester);

    await tester.enterText(find.byType(TextField), 'gat');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Door'), findsNothing);

    await tester.tap(find.text('Gate'));
    await tester.pumpAndSettle();
    expect(tapped, ['Gate']);
    expect(find.text('Open'), findsOneWidget);
  });
}
