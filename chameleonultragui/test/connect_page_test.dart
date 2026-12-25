import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/page/connect.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const usbDevice = Chameleon(
  port: 'COM3',
  device: ChameleonDevice.ultra,
  type: ConnectionType.usb,
  dfu: false,
);
const bleDevice = Chameleon(
  port: 'AA:BB',
  device: ChameleonDevice.ultra,
  type: ConnectionType.ble,
  dfu: false,
);

class FakeConnector extends AbstractSerial {
  FakeConnector() : super(log: Logger(level: Level.off));

  Future<List<Chameleon>> Function() onScan = () async => [];
  Future<bool> Function() onConnect = () async => false;
  int scans = 0;
  final attempts = <Object?>[];
  int disconnects = 0;

  @override
  bool isManualConnectionSupported() => true;

  @override
  Future<List<Chameleon>> availableChameleons(bool onlyDFU) {
    scans++;
    return onScan();
  }

  // Like the real connectors, a failed attempt can leave state behind.
  @override
  Future<bool> connectSpecificDevice(Object? devicePort) async {
    attempts.add(devicePort);
    activeDevicePort = devicePort;
    return connected = await onConnect();
  }

  @override
  Future<bool> performDisconnect() async {
    disconnects++;
    resetConnectionState();
    return true;
  }

  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async => true;
}

void main() {
  late FakeConnector connector;
  late ChameleonGUIState appState;

  final scanButton = find.widgetWithText(ElevatedButton, 'Scan for devices');
  final connectButton = find.widgetWithText(TextButton, 'Connect');
  final failure = find.textContaining('Could not connect to');

  setUp(() => connector = FakeConnector());

  /// Shows the page the way MainPage does: it is replaced while a BLE
  /// connection is pending and once a device is connected.
  Future<void> pumpPage(
    WidgetTester tester, {
    bool autoScan = false,
    bool autoConnect = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = SharedPreferencesProvider();
    await prefs.load();
    prefs.setAutoScanEnabled(autoScan);
    prefs.setAutoConnectFirstFoundDevice(autoConnect);
    appState = ChameleonGUIState(prefs)
      ..log = connector.log
      ..connector = connector;
    connector.connectionStateCallback = appState.onConnectorStateChanged;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: appState,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer<ChameleonGUIState>(
              builder: (_, state, _) => state.connector!.pendingConnection
                  ? const Text('pending')
                  : state.connector!.connected
                  ? const Text('home')
                  : const ConnectPage(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> connectManually(WidgetTester tester, String port) async {
    await tester.tap(find.byTooltip('Connect manually'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), port);
    await tester.pump();
    await tester.tap(connectButton);
    await tester.pumpAndSettle();
  }

  testWidgets('an empty scan is explained and can be repeated', (tester) async {
    await pumpPage(tester);
    expect(find.textContaining('No Chameleon found'), findsOneWidget);

    final scan = Completer<List<Chameleon>>();
    connector.onScan = () => scan.future;
    await tester.tap(scanButton);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    scan.complete([usbDevice]);
    await tester.pumpAndSettle();
    expect(find.text('COM3'), findsOneWidget);
    expect(find.textContaining('No Chameleon found'), findsNothing);
  });

  testWidgets('a failed scan can be repeated without auto scan', (
    tester,
  ) async {
    connector.onScan = () async => throw StateError('no access');
    await pumpPage(tester);
    expect(find.textContaining('no access'), findsOneWidget);

    connector.onScan = () async => [usbDevice];
    await tester.tap(scanButton);
    await tester.pumpAndSettle();
    expect(find.text('COM3'), findsOneWidget);
    expect(find.textContaining('no access'), findsNothing);
  });

  testWidgets('auto scan keeps the error until a scan succeeds', (
    tester,
  ) async {
    connector.onScan = () async => throw StateError('no access');
    await pumpPage(tester, autoScan: true);

    final scan = Completer<List<Chameleon>>();
    connector.onScan = () => scan.future;
    await tester.pump(const Duration(seconds: 3));
    expect(connector.scans, 2);
    expect(find.textContaining('no access'), findsOneWidget);

    // Asking for a scan while one is running shows its progress.
    await tester.tap(scanButton);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    scan.complete([usbDevice]);
    await tester.pump();
    await tester.pump();
    expect(find.text('COM3'), findsOneWidget);
    expect(connector.scans, 2);

    await tester.pumpWidget(const SizedBox()); // Stops the scan timer
  });

  testWidgets('device tiles keep a sensible size on any width', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    connector.onScan = () async => [usbDevice, bleDevice];
    await pumpPage(tester);

    for (final width in [280.0, 800.0, 1600.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpAndSettle();
      final tile = tester.getSize(find.byType(ElevatedButton).first);
      expect(tile.width, inInclusiveRange(200, 300), reason: 'at $width');
    }
    expect(tester.takeException(), isNull);
  });

  for (final device in [usbDevice, bleDevice]) {
    testWidgets('a refused ${device.type.name} connection is reported', (
      tester,
    ) async {
      connector.onScan = () async => [device];
      await pumpPage(tester);
      await tester.tap(find.text('${device.port}'));
      await tester.pumpAndSettle();

      expect(failure, findsOneWidget);
      expect(connector.activeDevicePort, isNull);
      expect(appState.communicator, isNull);

      connector.onConnect = () async => true;
      await tester.tap(find.text('${device.port}'));
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
      expect(appState.communicator, isNotNull);
    });
  }

  testWidgets(
    'a connection that throws is reported and keeps the device list',
    (tester) async {
      connector.onScan = () async => [usbDevice];
      connector.onConnect = () async => throw StateError('broken');
      await pumpPage(tester);
      await tester.tap(find.text('COM3'));
      await tester.pumpAndSettle();

      expect(failure, findsOneWidget);
      expect(find.text('COM3'), findsOneWidget);
      expect(connector.activeDevicePort, isNull);
    },
  );

  testWidgets('auto connect reports a refused device once', (tester) async {
    const second = Chameleon(
      port: 'COM4',
      device: ChameleonDevice.lite,
      type: ConnectionType.usb,
      dfu: false,
    );
    connector.onScan = () async => [usbDevice, second];
    // After a manual disconnect the first device is skipped, so every scan
    // considers the second one.
    connector.activeDevicePort = usbDevice.port;
    await pumpPage(tester, autoScan: true);
    await appState.disconnect(manual: true);
    appState.sharedPreferencesProvider.setAutoConnectFirstFoundDevice(true);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(failure, findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
    }
    expect(connector.scans, greaterThan(4));
    expect(connector.attempts, ['COM4']);
    await tester.pumpWidget(const SizedBox()); // Stops the scan timer
  });

  testWidgets('repeated BLE auto connect attempts show no messages', (
    tester,
  ) async {
    connector.onScan = () async => [bleDevice];
    // Long enough for the pending page to replace the connect page
    connector.onConnect = () =>
        Future.delayed(const Duration(seconds: 1), () => false);
    await pumpPage(tester, autoScan: true, autoConnect: true);
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SnackBar), findsNothing);
    }
    expect(connector.attempts.length, greaterThan(1));
    connector.onScan = () async => [];
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
  });

  group('manual connect', () {
    testWidgets('reports failure, keeps the port and can be retried', (
      tester,
    ) async {
      await pumpPage(tester);
      await connectManually(tester, '/dev/wrong');

      expect(failure, findsOneWidget);
      expect(find.text('/dev/wrong'), findsOneWidget);
      expect(appState.communicator, isNull);
      expect(connector.activeDevicePort, isNull);

      connector.onConnect = () async => true;
      await tester.enterText(find.byType(TextField), '/dev/right');
      await tester.pump();
      expect(failure, findsNothing);
      await tester.tap(connectButton);
      await tester.pumpAndSettle();

      expect(connector.attempts, ['/dev/wrong', '/dev/right']);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('home'), findsOneWidget);
      expect(appState.communicator, isNotNull);
    });

    testWidgets('reports a connection that throws', (tester) async {
      connector.onConnect = () async => throw StateError('broken');
      await pumpPage(tester);
      await connectManually(tester, 'COM9');

      expect(failure, findsOneWidget);
      expect(appState.communicator, isNull);
      expect(connector.activeDevicePort, isNull);
    });

    testWidgets('is not interrupted by auto connect', (tester) async {
      await pumpPage(tester, autoScan: true, autoConnect: true);
      connector.onScan = () async => [usbDevice];
      await tester.tap(find.byTooltip('Connect manually'));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));
      expect(connector.attempts, isEmpty);

      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 3));
      expect(connector.attempts, ['COM3']);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
