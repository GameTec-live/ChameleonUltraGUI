import 'dart:async';
import 'dart:io';

import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

// Regular
Uuid nrfUUID = Uuid.parse("6E400001-B5A3-F393-E0A9-E50E24DCCA9E");
Uuid uartRX = Uuid.parse("6E400002-B5A3-F393-E0A9-E50E24DCCA9E");
Uuid uartTX = Uuid.parse("6E400003-B5A3-F393-E0A9-E50E24DCCA9E");

// DFU
Uuid dfuUUID = Uuid.parse("FE59");
Uuid dfuControl = Uuid.parse("8EC90001-F315-4F60-9FB8-838830DAEA50");
Uuid dfuFirmware = Uuid.parse("8EC90002-F315-4F60-9FB8-838830DAEA50");

// Largest MTU the firmware and the bootloader accept
const int maxBleMtu = 247;
const int attHeaderLength = 3;

/// Converts the result of `requestMtu` to a write length. Android reports the
/// MTU, iOS and macOS report the write length itself. The plugin reports a
/// failed request as 0.
int bleWriteLengthFromMtu(int mtu, {required bool includesHeader}) =>
    (includesHeader ? mtu - attHeaderLength : mtu)
        .clamp(defaultBleWriteLength, maxBleMtu - attHeaderLength);

class BLESerial extends AbstractSerial {
  final FlutterReactiveBle flutterReactiveBle;
  QualifiedCharacteristic? txCharacteristic;
  QualifiedCharacteristic? rxCharacteristic;
  QualifiedCharacteristic? firmwareCharacteristic;
  Stream<List<int>>? receivedDataStream;
  StreamSubscription<ConnectionStateUpdate>? connection;
  Map<String, Chameleon> chameleonMap = {};
  bool inSearch = false;

  @override
  int bleWriteLength = defaultBleWriteLength;

  BLESerial({required super.log, FlutterReactiveBle? ble})
      : flutterReactiveBle = ble ?? FlutterReactiveBle();

  Future<List> availableDevices() async {
    if (inSearch) {
      log.w("Multiple searches in one time not allowed! FIXME");
      return [];
    }

    List<DiscoveredDevice> foundDevices = [];
    await performDisconnect();

    Completer<List<DiscoveredDevice>> completer =
        Completer<List<DiscoveredDevice>>();
    StreamSubscription<DiscoveredDevice> subscription;

    inSearch = true;
    subscription = flutterReactiveBle.scanForDevices(
      withServices: [nrfUUID, dfuUUID],
      scanMode: ScanMode.lowLatency,
    ).listen((device) {
      if (!foundDevices.contains(device)) {
        for (var foundDevice in foundDevices) {
          if (foundDevice.id == device.id) {
            return;
          }
        }
        foundDevices.add(device);
      }
    }, onError: (e) {
      log.e("Got BLE search error: $e");
      inSearch = false;
      if (completer.isCompleted) {
        return;
      }
      if (Platform.isIOS) {
        completer.completeError(e); // BLE is primary there, show the error
      } else {
        completer.complete([]); // Other platforms: we don't care
      }
    });

    Timer(const Duration(seconds: 2), () {
      subscription.cancel();
      inSearch = false;
      try {
        completer.complete(foundDevices);
        log.d('Found BLE devices: ${foundDevices.length}');
      } catch (_) {}
    });

    return completer.future;
  }

  @override
  bool isManualConnectionSupported() {
    return false;
  }

  @override
  Future<List<Chameleon>> availableChameleons(bool onlyDFU) async {
    List<Chameleon> output = [];
    for (var bleDevice in await availableDevices()) {
      var dfuMode = false;
      if (bleDevice.name.startsWith('ChameleonUltra')) {
        device = ChameleonDevice.ultra;
      } else if (bleDevice.name.startsWith('ChameleonLite')) {
        device = ChameleonDevice.lite;
      } else if (bleDevice.name.startsWith('CU-')) {
        device = ChameleonDevice.ultra;
        dfuMode = true;
      } else if (bleDevice.name.startsWith('CL-')) {
        device = ChameleonDevice.lite;
        dfuMode = true;
      } else {
        // regular nRF device with UART
        continue;
      }

      connectionType = ConnectionType.ble;

      log.d("Found Chameleon ${chameleonDeviceName(device)}!");
      if (!onlyDFU || onlyDFU && dfuMode) {
        output.add(Chameleon(
            port: bleDevice.id,
            device: device,
            type: connectionType,
            dfu: dfuMode));
      }

      chameleonMap[bleDevice.id] = Chameleon(
          port: bleDevice.id,
          device: device,
          type: connectionType,
          dfu: dfuMode);
    }

    return output;
  }

  @override
  Future<bool> connectSpecificDevice(dynamic devicePort) async {
    // As BLE is unstable, we try to connect 5 times
    // And fail only then
    bool ret = false;
    for (var i = 0; i < 5; i++) {
      ret = await connectSpecificInternal(devicePort);
      if (ret) {
        break;
      }
    }

    return ret;
  }

  /// Requests larger packets and, for DFU, a shorter connection interval.
  /// Best effort: failures are logged and leave the connection as it is.
  /// Returns the usable write length.
  Future<int> _tuneConnection(String deviceId, {required bool dfu}) async {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    var writeLength = defaultBleWriteLength;

    try {
      writeLength = bleWriteLengthFromMtu(
          await flutterReactiveBle.requestMtu(
              deviceId: deviceId, mtu: maxBleMtu),
          includesHeader: isAndroid);
    } catch (e) {
      log.w("MTU request failed: $e");
    }
    log.d("BLE write length: $writeLength");

    // Only the bootloader wants the 11.25-15 ms interval of high priority. The
    // application asks for 20-75 ms: it renegotiates a shorter interval after
    // 5 s, and disconnects if the phone keeps refusing.
    if (isAndroid && dfu && pendingConnection) {
      try {
        await flutterReactiveBle.requestConnectionPriority(
            deviceId: deviceId, priority: ConnectionPriority.highPerformance);
      } catch (e) {
        log.w("Connection priority request failed: $e");
      }
    }

    return writeLength;
  }

  Future<bool> connectSpecificInternal(dynamic devicePort) async {
    Completer<bool> completer = Completer<bool>();
    List<Uuid> services = [nrfUUID, uartRX, uartTX];
    if (chameleonMap[devicePort]!.dfu) {
      services = [dfuUUID, dfuControl, dfuFirmware];
    }

    await performDisconnect();
    pendingConnection = true;
    connection = flutterReactiveBle
        .connectToAdvertisingDevice(
      id: devicePort,
      withServices: services,
      prescanDuration: const Duration(seconds: 5),
    )
        .listen((connectionState) async {
      log.w(connectionState);
      if (connectionState.connectionState == DeviceConnectionState.connected) {
        final writeLength = await _tuneConnection(connectionState.deviceId,
            dfu: chameleonMap[devicePort]!.dfu);
        if (!pendingConnection || completer.isCompleted) {
          return; // Disconnected in the meantime
        }
        bleWriteLength = writeLength;

        if (chameleonMap[devicePort]!.dfu) {
          connected = true;
          pendingConnection = false;
          txCharacteristic = QualifiedCharacteristic(
              serviceId: dfuUUID,
              characteristicId: dfuControl,
              deviceId: connectionState.deviceId);
          receivedDataStream =
              flutterReactiveBle.subscribeToCharacteristic(txCharacteristic!);
          receivedDataStream!.listen((data) async {
            if (messageCallback != null) {
              try {
                await messageCallback(Uint8List.fromList(data));
              } catch (_) {
                log.w(
                    "Received unexpected data: ${bytesToHex(Uint8List.fromList(data))}");
              }
            }
          }, onError: (dynamic error) async {
            await performDisconnect();
            log.e(error);
          });

          rxCharacteristic = QualifiedCharacteristic(
              serviceId: dfuUUID,
              characteristicId: dfuControl,
              deviceId: connectionState.deviceId);

          firmwareCharacteristic = QualifiedCharacteristic(
              serviceId: dfuUUID,
              characteristicId: dfuFirmware,
              deviceId: connectionState.deviceId);

          portName = devicePort;
          device = chameleonMap[devicePort]!.device;
          activeDevicePort = devicePort;

          isDFU = true;
          completer.complete(true);
        } else {
          txCharacteristic = QualifiedCharacteristic(
              serviceId: nrfUUID,
              characteristicId: uartTX,
              deviceId: connectionState.deviceId);
          receivedDataStream =
              flutterReactiveBle.subscribeToCharacteristic(txCharacteristic!);
          receivedDataStream!.listen((data) async {
            if (messageCallback != null) {
              try {
                await messageCallback(Uint8List.fromList(data));
              } catch (_) {
                log.w(
                    "Received unexpected data: ${bytesToHex(Uint8List.fromList(data))}");
              }
            }
          }, onError: (dynamic error) async {
            await performDisconnect();
            log.e(error);
          });

          rxCharacteristic = QualifiedCharacteristic(
              serviceId: nrfUUID,
              characteristicId: uartRX,
              deviceId: connectionState.deviceId);

          try {
            await flutterReactiveBle.writeCharacteristicWithResponse(
                rxCharacteristic!,
                value: Uint8List.fromList([
                  0x11,
                  0xef,
                  0x03,
                  0xfb,
                  0x00,
                  0x00,
                  0x00,
                  0x00,
                  0x02,
                  0x00
                ]));

            connected = true;
            portName = devicePort;
            device = chameleonMap[devicePort]!.device;
            activeDevicePort = devicePort;

            connectionType = ConnectionType.ble;
            isDFU = false;

            completer.complete(true);
          } catch (_) {
            try {
              completer.complete(false);
            } catch (_) {}
          }
        }
      } else if (connectionState.connectionState ==
          DeviceConnectionState.disconnected) {
        await performDisconnect();
        try {
          completer.complete(false);
        } catch (_) {}
      }
    }, onError: (Object error) {
      log.e(error);
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    });

    return completer.future;
  }

  @override
  Future<bool> performDisconnect() async {
    final hadState = hasConnectionState || connection != null;
    resetConnectionState();
    bleWriteLength = defaultBleWriteLength;
    txCharacteristic = null;
    rxCharacteristic = null;
    firmwareCharacteristic = null;
    receivedDataStream = null;
    if (connection != null) {
      await connection!.cancel();
      connection = null;
      connected = false;
      if (hadState) {
        notifyConnectionStateChanged();
      }
      return true;
    }
    connected = false; // For debug button
    if (hadState) {
      notifyConnectionStateChanged();
    }
    return false;
  }

  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async {
    if (firmware) {
      await flutterReactiveBle.writeCharacteristicWithoutResponse(
          firmwareCharacteristic!,
          value: command);
    } else {
      await flutterReactiveBle
          .writeCharacteristicWithResponse(rxCharacteristic!, value: command);
    }

    return true;
  }
}
