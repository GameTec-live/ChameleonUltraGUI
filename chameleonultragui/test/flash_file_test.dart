import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/dfu.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/page/connect.dart';
import 'package:chameleonultragui/helpers/flash.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/protobuf/dfu-cc.pb.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const usb = Chameleon(
  port: '/dev/usb',
  device: ChameleonDevice.ultra,
  type: ConnectionType.usb,
  dfu: true,
);
const ble = Chameleon(
  port: 'AA:BB',
  device: ChameleonDevice.ultra,
  type: ConnectionType.ble,
  dfu: true,
);

/// A Chameleon in DFU mode that accepts any firmware sent over USB framing.
class FakeDFUSerial extends AbstractSerial {
  FakeDFUSerial(this.devices) : super(log: Logger(level: Level.off));

  List<Chameleon> devices;
  bool connects = true;
  bool rejectCommands = false;

  /// Holds back writes until completed, like a device that went silent.
  Completer<void>? stall;
  final attemptedPorts = <Object?>[];
  final commands = <Uint8List>[];
  final flashed = <int>[];
  int _offset = 0;
  int _crc = 0;

  @override
  bool isManualConnectionSupported() => false;

  @override
  Future<List<Chameleon>> availableChameleons(bool onlyDFU) async => devices;

  @override
  Future<bool> connectSpecificDevice(Object? devicePort) async {
    attemptedPorts.add(devicePort);
    pendingConnection = !connects;
    connected = isDFU = connects;
    return connects;
  }

  @override
  Future<bool> performDisconnect() async {
    resetConnectionState();
    notifyConnectionStateChanged();
    return true;
  }

  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async {
    await stall?.future;
    // SLIP frames can be told apart from bare BLE commands by their end marker
    expectSync(command.last, 0xc0);
    final packet = Slip.decode(command);
    if (firmware) {
      flashed.addAll(packet.skip(1));
      _offset += packet.length - 1;
      _crc = calculateCRC32(packet.sublist(1), _crc) & 0xFFFFFFFF;
      return true;
    }

    commands.add(packet);
    final payload = switch (packet[0]) {
      0x03 => _uint32s([_offset, _crc]),
      0x06 => _uint32s([4096, _offset = 0, _crc = 0]),
      0x07 => [0x83, 0x00],
      _ => <int>[],
    };
    messageCallback(
      Slip.encode(
        Uint8List.fromList([
          0x60,
          packet[0],
          rejectCommands ? 0x0a : 0x01,
          ...payload,
        ]),
      ),
    );
    return true;
  }

  static List<int> _uint32s(List<int> values) =>
      Uint32List.fromList(values).buffer.asUint8List();
}

void main() {
  final bin = Uint8List.fromList(List.generate(300, (i) => i & 0xff));
  final dat = Packet(
    signedCommand: SignedCommand(
      command: Command(
        init: InitCommand(
          hash: Hash(
            hashType: HashType.SHA256,
            hash: sha256.convert(bin).bytes.reversed.toList(),
          ),
        ),
      ),
      signatureType: SignatureType.ECDSA_P256_SHA256,
      signature: [0],
    ),
  ).writeToBuffer();

  late ChameleonGUIState appState;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = SharedPreferencesProvider();
    await prefs.load();
    appState = ChameleonGUIState(prefs)..log = Logger(level: Level.off);
  });

  FakeDFUSerial connectSerial(List<Chameleon> devices) {
    final serial = FakeDFUSerial(devices)
      ..connectionStateCallback = appState.onConnectorStateChanged;
    appState.connector = serial;
    return serial;
  }

  /// Flashes on the fake clock of [tester], returns the error or null.
  Future<Object?> flash(WidgetTester tester) async {
    Object? error;
    var done = false;
    Future<void> run() async {
      try {
        await flashFile(
          null,
          appState,
          dat,
          bin,
          (progress) => appState.setProgressBar(progress / 100),
        );
      } catch (e) {
        error = e;
      }
      done = true;
    }

    unawaited(run());
    await tester.pump(dfuTimeout - const Duration(seconds: 1));
    if (!done) {
      await tester.pump(const Duration(seconds: 2));
    }
    expect(done, isTrue, reason: 'flashFile must finish on its own');
    return error;
  }

  void expectReadyToRetry() {
    final serial = appState.connector!;
    // The flashing page, and with it the wakelock, depends on these two
    expect(serial.connected, isFalse);
    expect(serial.isDFU, isFalse);
    expect(serial.pendingConnection, isFalse);
    expect(appState.progress, isNull);
    expect(appState.communicator, isNull);
  }

  testWidgets('flashes over USB when BLE is listed first', (tester) async {
    final serial = connectSerial([ble, usb]);

    expect(await flash(tester), isNull);
    expect(serial.attemptedPorts, [usb.port]);
    expect(serial.flashed, [...dat, ...bin]);
    expectReadyToRetry();
  });

  testWidgets('waits for the device to appear', (tester) async {
    final serial = connectSerial([]);
    Future.delayed(
      const Duration(seconds: 20),
      () => serial.devices = const [usb],
    );

    expect(await flash(tester), isNull);
    expect(serial.flashed, [...dat, ...bin]);
  });

  testWidgets('gives up when the device never appears', (tester) async {
    final serial = connectSerial([]);

    expect(await flash(tester), contains('did not appear in DFU mode'));
    expect(serial.attemptedPorts, isEmpty);
    expectReadyToRetry();
  });

  testWidgets('sends nothing when the connection fails', (tester) async {
    final serial = connectSerial([usb])..connects = false;

    expect(await flash(tester), contains('Could not connect'));
    expect(serial.commands, isEmpty);
    expectReadyToRetry();
  });

  testWidgets('refuses to choose between two devices', (tester) async {
    final serial = connectSerial([usb, usb]);

    expect(await flash(tester), contains('More than one Chameleon'));
    expect(serial.attemptedPorts, isEmpty);
    expectReadyToRetry();
  });

  testWidgets('can retry after the device rejects a command', (tester) async {
    final serial = connectSerial([usb])..rejectCommands = true;

    expect(await flash(tester), contains('DFU error'));
    expectReadyToRetry();

    serial.rejectCommands = false;
    expect(await flash(tester), isNull);
    expect(serial.flashed, [...dat, ...bin]);
  });

  testWidgets('a late failure leaves the running retry connected', (
    tester,
  ) async {
    final serial = connectSerial([usb]);
    final oldStall = serial.stall = Completer();
    final failed = expectLater(
      flashFile(null, appState, dat, bin, (_) {}),
      throwsA('No reply'),
    );
    await tester.pump(const Duration(seconds: 1));
    await serial.performDisconnect(); // unplugged

    final retryStall = serial.stall = Completer();
    final retry = flashFile(null, appState, dat, bin, (_) {});
    await tester.pump(const Duration(seconds: 1));
    oldStall.completeError('No reply');
    await failed;
    expect(serial.connected, isTrue);

    retryStall.complete();
    await tester.pump(const Duration(seconds: 2));
    await retry;
    expect(serial.flashed, [...dat, ...bin]);
    expectReadyToRetry();
  });

  testWidgets('the DFU dialog replaces its message with the error', (
    tester,
  ) async {
    connectSerial([usb]);
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: appState,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ConnectPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Chameleon Ultra'));
    await tester.pumpAndSettle();
    // The test HTTP client answers every request with an error
    await tester.tap(find.text(l10n.flash));
    await tester.pumpAndSettle();

    expect(find.textContaining(l10n.update_error), findsOneWidget);
    expect(find.text(l10n.downloading_fw('Ultra')), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });
}
