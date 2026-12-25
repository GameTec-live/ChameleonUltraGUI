import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/firmware_repository_input.dart';
import 'package:chameleonultragui/gui/page/settings.dart';
import 'package:chameleonultragui/helpers/github.dart';
import 'package:chameleonultragui/helpers/validators.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  test('validateRepository accepts only owner/name', () {
    for (var valid in [
      defaultFirmwareRepository,
      "some-one/Chameleon.Ultra_2",
    ]) {
      expect(validateRepository(valid, l10n), isNull, reason: valid);
    }

    for (var invalid in [
      null,
      "",
      "owner",
      "owner/",
      "/name",
      "owner/name/extra",
      "https://github.com/owner/name",
      "some one/name",
    ]) {
      expect(validateRepository(invalid, l10n), l10n.invalid_repository,
          reason: invalid);
    }
  });

  group('FirmwareRepositoryInput', () {
    Future<List<String>> pumpInput(WidgetTester tester) async {
      final saved = <String>[];
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: FirmwareRepositoryInput(
              initialValue: defaultFirmwareRepository, onSave: saved.add),
        ),
      ));
      return saved;
    }

    VoidCallback? onPressed(WidgetTester tester, String label) {
      final button = find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
      return tester.widget<ButtonStyleButton>(button).onPressed;
    }

    testWidgets('saves the trimmed value and resets to the default',
        (tester) async {
      final saved = await pumpInput(tester);
      expect(onPressed(tester, l10n.save), isNull);
      expect(onPressed(tester, l10n.def), isNull);

      await tester.enterText(
          find.byType(TextFormField), "  someone/ChameleonUltra ");
      await tester.pump();
      await tester.tap(find.text(l10n.save));
      await tester.pump();

      expect(saved, ["someone/ChameleonUltra"]);
      expect(onPressed(tester, l10n.save), isNull);

      await tester.tap(find.text(l10n.def));
      await tester.pump();

      expect(saved, ["someone/ChameleonUltra", defaultFirmwareRepository]);
      expect(
          tester
              .widget<TextFormField>(find.byType(TextFormField))
              .controller!
              .text,
          defaultFirmwareRepository);
    });

    testWidgets('fits a small phone with the buttons below the field',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await pumpInput(tester);

      final field = tester.getRect(find.byType(TextFormField));
      expect(field.width, 320);
      for (var label in [l10n.def, l10n.save]) {
        expect(tester.getRect(find.text(label)).top,
            greaterThanOrEqualTo(field.bottom),
            reason: label);
      }
    });

    testWidgets('does not save a value that is not owner/name',
        (tester) async {
      final saved = await pumpInput(tester);

      await tester.enterText(find.byType(TextFormField), "not a repository");
      await tester.pump();
      await tester.tap(find.text(l10n.save));
      await tester.pump();

      expect(saved, isEmpty);
      expect(find.text(l10n.invalid_repository), findsOneWidget);
    });

    testWidgets('the settings page shows an imported repository',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = SharedPreferencesProvider();
      await prefs.load();
      final appState = ChameleonGUIState(prefs);
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: appState,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsMainPage(),
        ),
      ));
      await tester.pump();
      final field = find.descendant(
          of: find.byType(FirmwareRepositoryInput),
          matching: find.byType(TextFormField));
      String shown() => tester.widget<TextFormField>(field).controller!.text;
      expect(shown(), defaultFirmwareRepository);

      prefs.setFirmwareRepository("someone/ChameleonUltra");
      appState.changesMade();
      await tester.pump();
      expect(shown(), "someone/ChameleonUltra");
    });
  });
}
