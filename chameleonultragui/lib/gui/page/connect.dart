import 'dart:async';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/connector/serial_android.dart';
import 'package:chameleonultragui/gui/component/error_page.dart';
import 'package:chameleonultragui/gui/menu/dialogs/manual_connect.dart';
import 'package:chameleonultragui/helpers/flash.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({
    super.key,
    this.autoScanInterval = const Duration(seconds: 3),
  });

  final Duration autoScanInterval;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  List<Chameleon> _devices = [];
  Timer? _scanTimer;
  Object? _error;
  bool _isLoading = true; // The first scan or one the user asked for
  bool _scanInProgress = false;
  bool _connectionInProgress = false;
  bool _manualConnectOpen = false;
  bool _showedPermissionsSnackbar = false;
  dynamic _lastAutoConnectAttemptPort;

  ChameleonGUIState get _appState =>
      Provider.of<ChameleonGUIState>(context, listen: false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scanNow());
  }

  @override
  void dispose() {
    _scanTimer?.cancel();
    super.dispose();
  }

  bool _shouldScan(ChameleonGUIState appState) {
    return mounted &&
        !_connectionInProgress &&
        !appState.connector!.connected &&
        !appState.connector!.pendingConnection;
  }

  List<Chameleon> _normalizeDevices(List<Chameleon> devices) {
    final output = <Chameleon>[];
    final seen = <String>{};

    for (final device in devices) {
      final key = '${device.port}|${device.type.name}|${device.dfu}';
      if (seen.add(key)) {
        output.add(device);
      }
    }

    return output;
  }

  void _scheduleNextScan() {
    _scanTimer?.cancel();

    if (!_shouldScan(_appState) ||
        !_appState.sharedPreferencesProvider.getAutoScanEnabled()) {
      return;
    }

    _scanTimer = Timer(widget.autoScanInterval, _scanNow);
  }

  void _showPermissionsWarningIfNeeded(List<Chameleon> devices) {
    final appState = _appState;
    if (appState.connector is! AndroidSerial) {
      _showedPermissionsSnackbar = false;
      return;
    }

    final androidSerial = appState.connector as AndroidSerial;
    final shouldShow = devices.isEmpty && !androidSerial.hasAllPermissions;
    if (!shouldShow) {
      _showedPermissionsSnackbar = false;
      return;
    }

    if (_showedPermissionsSnackbar) {
      return;
    }

    _showedPermissionsSnackbar = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }

      final scaffoldMessenger = ScaffoldMessenger.of(context);
      final localizations = AppLocalizations.of(context)!;
      final snackBar = SnackBar(
        content: Text(localizations.android_ble_permissions_missing),
        action: SnackBarAction(
          label: localizations.close,
          onPressed: () {},
        ),
      );

      scaffoldMessenger.hideCurrentSnackBar();
      scaffoldMessenger.showSnackBar(snackBar);
    });
  }

  Future<void> _scanNow({bool manual = false}) async {
    final appState = _appState;
    if (!_shouldScan(appState)) {
      return;
    }

    // Also when a scan is already running, so that the button always reacts.
    // Automatic scans keep the error until one succeeds.
    if (manual) {
      setState(() {
        _error = null;
        _isLoading = true;
      });
    }

    if (_scanInProgress) {
      return;
    }

    _scanTimer?.cancel();
    _scanInProgress = true;

    try {
      final devices = _normalizeDevices(
          await appState.connector!.availableChameleons(false));
      if (!mounted) {
        return;
      }

      appState.syncAutoReconnectSuppression(
        devices.map((device) => device.port),
      );

      // Try a failed device again only after it was gone.
      if (!devices.any(
        (device) => !device.dfu && device.port == _lastAutoConnectAttemptPort,
      )) {
        _lastAutoConnectAttemptPort = null;
      }

      setState(() {
        _devices = devices;
        _error = null;
      });

      _showPermissionsWarningIfNeeded(devices);
      await _maybeAutoConnect(devices);
    } catch (error) {
      await appState.connector!.performDisconnect();
      if (!mounted) {
        return;
      }

      setState(() {
        _devices = [];
        _error = error;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _scanInProgress = false;
        });
        _scheduleNextScan();
      }
    }
  }

  Future<void> _maybeAutoConnect(List<Chameleon> devices) async {
    final appState = _appState;
    if (!_shouldScan(appState) ||
        _manualConnectOpen ||
        !appState.sharedPreferencesProvider.getAutoConnectFirstFoundDevice()) {
      return;
    }

    Chameleon? connectableDevice;
    for (final device in devices) {
      if (!device.dfu && !appState.isAutoReconnectSuppressed(device.port)) {
        connectableDevice = device;
        break;
      }
    }

    if (connectableDevice == null) {
      _lastAutoConnectAttemptPort = null;
      return;
    }

    if (_lastAutoConnectAttemptPort == connectableDevice.port) {
      return;
    }

    _lastAutoConnectAttemptPort = connectableDevice.port;
    await _connectToDevice(connectableDevice, fromAutoConnect: true);
  }

  Future<void> _connectToDevice(
    Chameleon chameleonDevice, {
    bool fromAutoConnect = false,
  }) async {
    final appState = _appState;

    if (_connectionInProgress) {
      return;
    }

    if (chameleonDevice.dfu) {
      if (!fromAutoConnect) {
        _showDfuDialog(chameleonDevice);
      }
      return;
    }

    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final localizations = AppLocalizations.of(context)!;

    if (chameleonDevice.type == ConnectionType.ble) {
      appState.connector!.pendingConnection = true;
      appState.changesMade();
    }

    if (await _connectToPort(chameleonDevice.port)) {
      return;
    }

    // The pending page replaces this one during a BLE connection, and the new
    // connect page starts auto connect over: don't report every attempt.
    if (fromAutoConnect && !mounted) {
      return;
    }

    scaffoldMessenger.hideCurrentSnackBar();
    scaffoldMessenger.showSnackBar(
      SnackBar(
        content: Text(localizations.connection_failed(chameleonDevice.port)),
      ),
    );
  }

  /// Connects to [port] for the device tiles, auto connect and the manual
  /// connect dialog. If that fails, returns false and leaves the connector
  /// disconnected, so the next attempt starts clean.
  Future<bool> _connectToPort(String port) async {
    final appState = _appState;
    final connector = appState.connector!;
    var connected = false;

    _scanTimer?.cancel();
    setState(() {
      _connectionInProgress = true;
    });

    try {
      connected = await connector.connectSpecificDevice(port);
      if (connected) {
        appState.clearAutoReconnectSuppression(port);
        appState.communicator = ChameleonCommunicator(
          appState.log!,
          port: connector,
        );
      }
    } catch (error, stackTrace) {
      appState.log!.e(
        'Could not connect to $port',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      if (!connected) {
        await connector.performDisconnect();
      }
      connector.pendingConnection = false;
      appState.changesMade();

      if (mounted) {
        setState(() {
          _connectionInProgress = false;
        });
        _scheduleNextScan();
      }
    }

    return connected;
  }

  Future<void> _showManualConnect() async {
    _manualConnectOpen = true;
    await showDialog<void>(
      context: context,
      builder: (_) => ManualConnect(onConnect: _connectToPort),
    );
    _manualConnectOpen = false;
  }

  void _showDfuDialog(Chameleon chameleonDevice) {
    final appState = _appState;
    final localizations = AppLocalizations.of(context)!;
    final scaffoldMessenger = ScaffoldMessenger.of(context);

    showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(localizations.chameleon_is_dfu),
        content: Text(localizations.firmware_is_corrupted),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, localizations.cancel),
            child: Text(localizations.cancel),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(dialogContext, localizations.flash);
              appState.changesMade();

              scaffoldMessenger.hideCurrentSnackBar();
              scaffoldMessenger.showSnackBar(
                SnackBar(
                  content: Text(
                    localizations.downloading_fw(
                      chameleonDeviceName(chameleonDevice.device),
                    ),
                  ),
                  action: SnackBarAction(
                    label: localizations.close,
                    onPressed: scaffoldMessenger.hideCurrentSnackBar,
                  ),
                ),
              );

              await flashFirmware(
                appState,
                scaffoldMessenger: scaffoldMessenger,
                device: chameleonDevice.device,
                enterDFU: false,
              );

              appState.changesMade();
              if (mounted) {
                _scanNow();
              }
            },
            child: Text(localizations.flash),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceGrid(AppLocalizations localizations) {
    return GridView(
      padding: const EdgeInsets.all(20),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 300,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 1,
      ),
      scrollDirection: Axis.vertical,
      children: [
        ..._devices.map<Widget>((chameleonDevice) {
          return ElevatedButton(
            onPressed: () => _connectToDevice(chameleonDevice),
            style: ButtonStyle(
              shape: WidgetStateProperty.all<RoundedRectangleBorder>(
                RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18.0),
                ),
              ),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: FittedBox(
                    alignment: Alignment.centerRight,
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            chameleonDevice.type == ConnectionType.ble
                                ? const Icon(Icons.bluetooth)
                                : const Icon(Icons.usb),
                            Text(chameleonDevice.port ?? ""),
                            if (chameleonDevice.dfu) Text(localizations.dfu),
                          ],
                        )
                      ],
                    ),
                  ),
                ),
                FittedBox(
                  alignment: Alignment.topRight,
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.start,
                    children: [
                      Text(
                        "Chameleon ${chameleonDeviceName(chameleonDevice.device)}",
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 20,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: Image.asset(
                    chameleonDevice.device == ChameleonDevice.ultra
                        ? 'assets/black-ultra-standing-front.webp'
                        : 'assets/black-lite-standing-front.webp',
                    fit: BoxFit.fitHeight,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildContent(AppLocalizations localizations) {
    if (_devices.isNotEmpty) {
      return _buildDeviceGrid(localizations);
    }

    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            _error != null
                ? ErrorPage(errorMessage: _error.toString())
                : Text(
                    localizations.no_chameleon_found,
                    textAlign: TextAlign.center,
                  ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: () => _scanNow(manual: true),
              icon: const Icon(Icons.refresh),
              label: Text(localizations.scan_for_devices),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<ChameleonGUIState>();
    final localizations = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(localizations.connect),
      ),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Align(
              alignment: Alignment.topRight,
              child: IconButton(
                tooltip: localizations.scan_for_devices,
                onPressed: () => _scanNow(manual: true),
                icon: const Icon(Icons.refresh),
              ),
            ),
            Expanded(child: _buildContent(localizations)),
            if (appState.connector!.isManualConnectionSupported())
              Align(
                alignment: Alignment.bottomRight,
                child: Row(
                  children: [
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: IconButton(
                        tooltip: localizations.connect_manually,
                        onPressed: _connectionInProgress
                            ? null
                            : _showManualConnect,
                        icon: const Icon(Icons.add),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
