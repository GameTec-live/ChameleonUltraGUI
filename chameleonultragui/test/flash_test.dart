import 'dart:io';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/connector/serial_emulator.dart';
import 'package:chameleonultragui/helpers/flash.dart';
import 'package:chameleonultragui/helpers/github.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Communicator extends ChameleonCommunicator {
  bool enteredDFU = false;

  _Communicator() : super(Logger(level: Level.off));

  @override
  Future<void> enterDFUMode() async => enteredDFU = true;
}

void main() {
  test('stops before DFU mode when the device changes during the download',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    final connector = EmulatorSerial(log: Logger(level: Level.off))
      ..device = ChameleonDevice.ultra;
    final communicator = _Communicator();
    final appState = ChameleonGUIState(preferences)
      ..connector = connector
      ..communicator = communicator;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      connector.device = ChameleonDevice.lite;
      request.response.close();
    });

    await expectLater(
        flashFirmware(appState,
            build: FirmwareBuild(
                name: 'v2.2.0',
                channel: FirmwareChannel.release,
                date: DateTime(2026),
                url: Uri.parse('http://127.0.0.1:${server.port}/'))),
        throwsA(contains('changed during the download')));
    expect(communicator.enteredDFU, isFalse);
  });
}
