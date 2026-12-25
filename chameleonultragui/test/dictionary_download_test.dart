import 'dart:async';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/tools/dictionary_download.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late SharedPreferencesProvider preferences;

  /// Opens the menu, taps the first dictionary and answers the request with [respond].
  Future<void> download(
    WidgetTester tester,
    Future<http.Response> Function() respond,
  ) async {
    SharedPreferences.setMockInitialValues({});
    preferences = SharedPreferencesProvider();
    await preferences.load();
    await http.runWithClient(() async {
      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => ChameleonGUIState(preferences),
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: DictionaryDownloadMenu()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.download).first);
      await tester.pump();
    }, () => MockClient((_) => respond()));
  }

  testWidgets('saves a dictionary and says so', (tester) async {
    await download(tester, () async => http.Response('FFFFFFFFFFFF\n', 200));
    await tester.pumpAndSettle();

    expect(preferences.getDictionaries().single.keys, hasLength(1));
    expect(find.textContaining('is downloaded'), findsOneWidget);
  });

  for (final (name, respond, message) in [
    (
      'an HTTP error',
      () async => http.Response('FFFFFFFFFFFF\n', 404),
      'HTTP 404',
    ),
    (
      'a network error',
      () async => throw http.ClientException('No route to host'),
      'No route to host',
    ),
    (
      'a file without keys',
      () async => http.Response('<html>Sign in</html>', 200),
      'no usable keys',
    ),
  ]) {
    testWidgets('$name is shown and saves nothing', (tester) async {
      await download(tester, respond);
      await tester.pumpAndSettle();

      expect(find.textContaining(message), findsOneWidget);
      expect(find.textContaining('is downloaded'), findsNothing);
      expect(preferences.getDictionaries(), isEmpty);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  }

  testWidgets('a server that never answers times out', (tester) async {
    await download(tester, () => Completer<http.Response>().future);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not download'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('closing the menu drops a running download', (tester) async {
    final response = Completer<http.Response>();
    await download(tester, () => response.future);
    await tester.pumpWidget(const SizedBox());
    response.complete(http.Response('FFFFFFFFFFFF\n', 200));
    await tester.pumpAndSettle();

    expect(preferences.getDictionaries(), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
