import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/chameleon_settings.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';

/// Answers with fixed settings. Commands in [failing] time out.
class _SettingsDevice extends ChameleonCommunicator {
  _SettingsDevice() : super(Logger(level: Level.off));

  final failing = <ChameleonCommand>{};
  final sent = <ChameleonCommand, List<int>>{};

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    if (failing.contains(cmd)) {
      throw TimeoutException('no reply');
    }
    sent[cmd] = [...?data];
    return ChameleonMessage(
      command: cmd.value,
      status: 0x68,
      data: Uint8List.fromList([
        if (cmd == ChameleonCommand.getDeviceSettings) ...[
          6, // version
          0, // full animation
          1, 1, 1, 1, // buttons: cycle forward
          1, // pairing enabled
          ...'123456'.codeUnits,
          8, // wake time
        ],
      ]),
    );
  }
}

Future<ChameleonGUIState> _open(
  WidgetTester tester,
  _SettingsDevice device,
) async {
  await tester.binding.setSurfaceSize(const Size(1000, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final appState = ChameleonGUIState(SharedPreferencesProvider())
    ..communicator = device;
  addTearDown(appState.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: appState,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog(
                context: context,
                builder: (_) => const ChameleonSettings(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return appState;
}

Finder _field(String label) => find.widgetWithText(TextFormField, label);

Finder _saveNextTo(String label) => find.descendant(
  of: find.ancestor(of: _field(label), matching: find.byType(Row)).first,
  matching: find.text('Save'),
);

String _text(WidgetTester tester, String label) =>
    tester.widget<TextFormField>(_field(label)).controller!.text;

/// Whether the toggle button labelled [label] is the selected one of its group.
bool _isSelected(WidgetTester tester, String label) {
  final toggle = tester.widget<ToggleButtons>(
    find.ancestor(of: find.text(label), matching: find.byType(ToggleButtons)),
  );
  return toggle.isSelected[toggle.children.indexWhere(
    (child) => child is Text && child.data == label,
  )];
}

void main() {
  testWidgets('typed values survive other changes and app notifications', (
    tester,
  ) async {
    final device = _SettingsDevice();
    final appState = await _open(tester, device);
    expect(_text(tester, 'Wake time'), '8');
    expect(_text(tester, 'BLE PIN'), '123456');

    await tester.enterText(_field('Wake time'), '42');
    await tester.enterText(_field('BLE PIN'), '654321');
    await tester.tap(find.text('Mini'));
    await tester.pumpAndSettle();
    appState.changesMade();
    await tester.pumpAndSettle();

    expect(device.sent[ChameleonCommand.setAnimationMode], [1]);
    expect(_isSelected(tester, 'Mini'), isTrue);
    expect(_text(tester, 'Wake time'), '42');
    expect(_text(tester, 'BLE PIN'), '654321');

    await tester.tap(_saveNextTo('Wake time'));
    await tester.pumpAndSettle();
    expect(device.sent[ChameleonCommand.setSleepTimeout], [42]);
    expect(_text(tester, 'BLE PIN'), '654321');
  });

  testWidgets('a failed change is shown and the old value stays selected', (
    tester,
  ) async {
    final device = _SettingsDevice()
      ..failing.addAll([
        ChameleonCommand.setAnimationMode,
        ChameleonCommand.setButtonPressConfig,
      ]);
    await _open(tester, device);

    await tester.tap(find.text('Mini'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no reply'), findsOneWidget);
    expect(_isSelected(tester, 'Full'), isTrue);
    expect(_isSelected(tester, 'Mini'), isFalse);

    final button = find.byType(DropdownButton<ButtonConfig>).first;
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disable').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<ButtonConfig>>(button).value,
      ButtonConfig.cycleForward,
    );

    device.failing.clear();
    await tester.tap(find.text('Mini'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no reply'), findsNothing);
    expect(_isSelected(tester, 'Mini'), isTrue);
  });

  testWidgets('a failed PIN save keeps the dialog and PIN for a retry', (
    tester,
  ) async {
    final device = _SettingsDevice()
      ..failing.add(ChameleonCommand.saveSettings);
    await _open(tester, device);

    await tester.enterText(_field('BLE PIN'), '654321');
    await tester.tap(_saveNextTo('BLE PIN'));
    await tester.pumpAndSettle();
    expect(find.textContaining('no reply'), findsOneWidget);
    expect(_text(tester, 'BLE PIN'), '654321');

    device.failing.clear();
    await tester.tap(_saveNextTo('BLE PIN'));
    await tester.pumpAndSettle();
    expect(find.byType(ChameleonSettings), findsNothing);
    expect(device.sent[ChameleonCommand.bleSetConnectKey], '654321'.codeUnits);
  });

  testWidgets('a failed load shows the error instead of defaults', (
    tester,
  ) async {
    final device = _SettingsDevice()
      ..failing.add(ChameleonCommand.getDeviceSettings);
    await _open(tester, device);

    expect(find.textContaining('no reply'), findsOneWidget);
    expect(find.byType(ToggleButtons), findsNothing);
    expect(find.byType(DropdownButton<ButtonConfig>), findsNothing);
    // Reflashing may be the fix, so it must stay reachable
    expect(find.text('Enter DFU mode'), findsOneWidget);

    device.failing.clear();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(_text(tester, 'Wake time'), '8');
    expect(_isSelected(tester, 'Full'), isTrue);
  });
}
