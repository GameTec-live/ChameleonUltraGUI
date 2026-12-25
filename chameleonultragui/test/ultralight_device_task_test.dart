import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/mifare/ultralight.dart';
import 'package:chameleonultragui/gui/page/read_card.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Answers no page until [hold] completes, then reports an empty field.
class _SlowReader extends ChameleonCommunicator {
  _SlowReader() : super(Logger(level: Level.off));

  final hold = Completer<void>();

  @override
  Future<bool> isReaderDeviceMode() async => true;

  @override
  Future<Uint8List> send14ARaw(
    Uint8List data, {
    int respTimeoutMs = 100,
    int? bitLen,
    bool activateRfField = true,
    bool waitResponse = true,
    bool appendCrc = true,
    bool autoSelect = true,
    bool keepRfField = false,
    bool checkResponseCrc = true,
  }) async {
    await hold.future;
    return Uint8List(0);
  }
}

void main() {
  testWidgets('an Ultralight dump keeps the device busy until it returns', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = SharedPreferencesProvider();
    await prefs.load();
    final reader = _SlowReader();
    final appState = ChameleonGUIState(prefs)..communicator = reader;

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: appState,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: MifareUltralightHelper(
              hfInfo: HFCardInfo(type: TagType.ultralight),
            ),
          ),
        ),
      ),
    );
    expect(appState.deviceTaskActive, isFalse);

    await tester.tap(find.text('Read without key'));
    await tester.pump();
    expect(appState.deviceTaskActive, isTrue);

    reader.hold.complete();
    await tester.pumpAndSettle();
    expect(appState.deviceTaskActive, isFalse);
  });
}
