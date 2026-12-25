import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/gui/component/error_page.dart';
import 'package:chameleonultragui/gui/component/battery_tooltip.dart';
import 'package:chameleonultragui/gui/menu/dialogs/chameleon_settings.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/firmware_update.dart';
import 'package:chameleonultragui/helpers/flash.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/github.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/gui/component/slot_changer.dart';
import 'dart:math';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

typedef HomeData = ({
  List<SlotTypes> slots,
  int activeSlot,
  List<int> capabilities,
  BatteryCharge battery,
  FirmwareVersion firmware,
  String commit, // Empty if the firmware is too old to report it
});

/// Gives every connection its own [HomeView], so nothing read from one device
/// can be shown for the next one.
class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final communicator =
        context.select((ChameleonGUIState state) => state.communicator);
    return communicator == null
        ? const SizedBox()
        : HomeView(key: ObjectKey(communicator), communicator: communicator);
  }
}

class HomeView extends StatefulWidget {
  final ChameleonCommunicator communicator;

  const HomeView({super.key, required this.communicator});

  @override
  HomeViewState createState() => HomeViewState();
}

class HomeViewState extends State<HomeView> {
  // The page can be created several times per connection, warn only once
  static ChameleonCommunicator? _legacyWarningShownFor;

  Future<HomeData>? _data;
  bool _visible = false;
  bool _checkingForUpdates = false;
  bool isReaderDeviceMode = false;

  /// Loads when the page is opened. If it is kept alive while hidden (by
  /// [Visibility] or [IndexedStack]), it also reloads when shown again, as
  /// other pages can edit slots or change the device mode in the meantime.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = Visibility.of(context);
    if (visible && !_visible) {
      _data = loadData();
    }
    _visible = visible;
  }

  Future<HomeData> loadData() async {
    final appState = context.read<ChameleonGUIState>();
    final communicator = widget.communicator;

    // Runs one command. Without a fallback, its failure fails the whole load.
    Future<T> query<T>(Future<T> Function() command, {T? fallback}) async {
      if (!mounted) {
        // The connector may already belong to the next connection
        throw StateError('Home page was closed');
      }
      try {
        return await command();
      } catch (e) {
        if (fallback == null) rethrow;
        appState.log?.e(e);
        return fallback;
      }
    }

    try {
      final slots = await query(communicator.getSlotTagTypes,
          fallback: <SlotTypes>[]);
      final activeSlot = await query(communicator.getActiveSlot, fallback: 0);
      final capabilities =
          await query(communicator.getDeviceCapabilities, fallback: <int>[]);
      final battery = await query(
          () => communicator.getBatteryCharge(capabilities: capabilities),
          fallback: BatteryCharge(percent: 0, voltage: 0));
      final firmware = await query(communicator.getFirmwareVersion);
      final commit = await query(communicator.getGitCommitHash, fallback: '');
      isReaderDeviceMode = await query(communicator.isReaderDeviceMode);

      if (firmware.legacyProtocol &&
          mounted &&
          _legacyWarningShownFor != communicator) {
        _legacyWarningShownFor = communicator;
        showLegacyFirmwareDialog();
      }

      return (
        slots: slots,
        activeSlot: activeSlot,
        capabilities: capabilities,
        battery: battery,
        firmware: firmware,
        commit: commit,
      );
    } catch (e) {
      if (mounted) {
        appState.log?.e(e);
        await appState.disconnect();
      }
      rethrow;
    }
  }

  bool areCapabilitiesSupported(List<int> capabilities) {
    // Checks that firmware supports all functions of current app
    // If not, prompt user to update firmware (as outdated firmware might break app)

    int ultraCapability = ChameleonCommand.mf0UlcAuth.value;
    int liteCapability = ChameleonCommand.setIdteckEmulatorID.value;

    return switch (context.read<ChameleonGUIState>().connector!.device) {
      ChameleonDevice.ultra => capabilities.contains(ultraCapability),
      ChameleonDevice.lite => capabilities.contains(liteCapability),
      ChameleonDevice.none => true,
    };
  }

  IconData getBatteryIcon(int percent) => switch (percent) {
        > 98 => Icons.battery_full,
        > 87 => Icons.battery_6_bar,
        > 75 => Icons.battery_5_bar,
        > 62 => Icons.battery_4_bar,
        > 50 => Icons.battery_3_bar,
        > 37 => Icons.battery_2_bar,
        > 10 => Icons.battery_1_bar,
        > 3 => Icons.battery_0_bar,
        > 0 => Icons.battery_alert,
        _ => Icons.battery_unknown,
      };

  String getUsedSlotsOut8(List<SlotTypes> slots) => slots.isEmpty
      ? AppLocalizations.of(context)!.unknown
      : slots.where((slot) => slot.notMatch()).length.toString();

  String getVersion(HomeData data) =>
      "${numToVerCode(data.firmware.version)} (${data.commit.isEmpty ? AppLocalizations.of(context)!.outdated_fw : data.commit})";

  void showLegacyFirmwareDialog() {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        var localizations = AppLocalizations.of(context)!;
        return AlertDialog(
          title: Text(localizations.outdated_protocol),
          content: SingleChildScrollView(
            child: ListBody(
              children: <Widget>[
                Text(localizations.outdated_protocol_description_1),
                Text(localizations.outdated_protocol_description_2),
                Text(localizations.outdated_protocol_description_3),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              child: Text(localizations.update),
              onPressed: () {
                Navigator.of(context).pop();
                flashLatestFirmware();
              },
            ),
            TextButton(
              child: Text(localizations.skip),
              onPressed: () {
                Navigator.of(context).pop();
              },
            ),
          ],
        );
      },
    );
  }

  void showMessage(ScaffoldMessengerState scaffoldMessenger,
      AppLocalizations localizations, String message) {
    scaffoldMessenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        action: SnackBarAction(label: localizations.close, onPressed: () {}),
      ));
  }

  /// Compares the installed firmware with the latest one and offers to flash
  /// it. Nothing is flashed without confirmation.
  Future<void> checkForUpdates(HomeData data) async {
    if (_checkingForUpdates) return;
    _checkingForUpdates = true;
    try {
      if (await confirmUpdate(data)) {
        await flashLatestFirmware();
      }
    } finally {
      _checkingForUpdates = false;
    }
  }

  Future<bool> confirmUpdate(HomeData data) async {
    var appState = context.read<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;
    var scaffoldMessenger = ScaffoldMessenger.of(context);
    final repository =
        appState.sharedPreferencesProvider.getFirmwareRepository();
    String latestCommit;
    String installedCommit = data.commit;

    try {
      latestCommit =
          await latestAvailableCommit(appState.connector!.device, repository);
    } catch (e) {
      showMessage(
          scaffoldMessenger, localizations, '${localizations.update_error}: $e');
      return false;
    }

    if (latestCommit.isEmpty) {
      showMessage(
          scaffoldMessenger, localizations, localizations.update_check_failed);
      return false;
    }

    try {
      installedCommit = await resolveCommit(installedCommit, repository);
    } catch (_) {}

    appState.log?.i(
        "Latest commit: $latestCommit, current commit $installedCommit");

    if (!mounted) return false;

    if (installedCommit.isNotEmpty &&
        latestCommit.startsWith(installedCommit)) {
      showMessage(
          scaffoldMessenger,
          localizations,
          localizations
              .up_to_date(chameleonDeviceName(appState.connector!.device)));
      return false;
    }

    final isOlder =
        await isOlderCommit(installedCommit, latestCommit, repository);
    if (!mounted) return false;

    return await showDialog<bool>(
          context: context,
          builder: (BuildContext context) => AlertDialog(
            title: Text(localizations.update_firmware_title),
            content: SingleChildScrollView(
              child: ListBody(
                children: [
                  Text(localizations.installed_firmware(getVersion(data))),
                  Text(localizations.available_firmware(
                      latestCommit.characters.take(7).string)),
                  if (!isOlder) ...[
                    const SizedBox(height: 16),
                    Text(localizations.unrecognized_firmware_warning(repository)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(localizations.cancel),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(localizations.update),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> flashLatestFirmware() async {
    // The device can disconnect while a dialog is still asking
    if (!mounted) return;

    var appState = context.read<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;
    var scaffoldMessenger = ScaffoldMessenger.of(context);

    showMessage(
        scaffoldMessenger,
        localizations,
        localizations
            .downloading_fw(chameleonDeviceName(appState.connector!.device)));
    try {
      await flashFirmware(appState, scaffoldMessenger: scaffoldMessenger);
    } catch (e) {
      showMessage(
          scaffoldMessenger, localizations, '${localizations.update_error}: $e');
    }
  }

  Future<void> toggleReaderDeviceMode() async {
    final readerMode = !isReaderDeviceMode;
    await widget.communicator.setReaderDeviceMode(readerMode);
    if (mounted) {
      setState(() => isReaderDeviceMode = readerMode);
    }
  }

  @override
  Widget build(BuildContext context) {
    var appState = context.read<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;
    return FutureBuilder(
        future: _data,
        builder: (BuildContext context, AsyncSnapshot<HomeData> snapshot) {
          if (snapshot.hasError) {
            return Scaffold(
              appBar: AppBar(
                title: Text(localizations.home),
              ),
              body: Center(
                  child: ErrorPage(errorMessage: snapshot.error.toString())),
            );
          } else {
            // Null while loading, a reload must not keep showing old data
            final data = snapshot.connectionState == ConnectionState.done
                ? snapshot.data
                : null;
            final battery =
                data?.battery ?? BatteryCharge(percent: 0, voltage: 0);

            return Scaffold(
              appBar: AppBar(
                title: Text(localizations.home),
              ),
              body: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: const EdgeInsets.all(8.0),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                IconButton(
                                  tooltip: localizations.disconnect,
                                  onPressed: () async {
                                    // Disconnect
                                    await appState.disconnect(manual: true);
                                  },
                                  icon: const Icon(Icons.close),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Expanded(
                                    flex: 1,
                                    child: FittedBox(
                                        alignment: Alignment.centerRight,
                                        fit: BoxFit.scaleDown,
                                        child: Row(children: [
                                          Text(
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              appState.connector!.portName,
                                              style:
                                                  const TextStyle(fontSize: 20))
                                        ]))),
                                Icon(appState.connector!.connectionType ==
                                        ConnectionType.ble
                                    ? Icons.bluetooth
                                    : Icons.usb),
                                BatteryTooltip(
                                  battery: battery,
                                  child: Icon(getBatteryIcon(battery.percent)),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                            "Chameleon ${chameleonDeviceName(appState.connector!.device)}",
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: min(
                                MediaQuery.of(context).size.width / 25,
                                MediaQuery.of(context).size.height / 20,
                              ),
                            )),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Text("${localizations.used_slots}: ${data == null ? "…" : getUsedSlotsOut8(data.slots)}/8",
                        style: TextStyle(
                          fontSize: min(
                            MediaQuery.of(context).size.width / 35,
                            MediaQuery.of(context).size.height / 20,
                          ),
                        )),
                    FittedBox(
                        alignment: Alignment.center,
                        fit: BoxFit.scaleDown,
                        child: SlotChanger(
                            key: ObjectKey(data?.slots),
                            slots: data?.slots,
                            activeSlot: data?.activeSlot ?? 0)),
                    Expanded(
                      child: FractionallySizedBox(
                        widthFactor: 0.4,
                        child: Image.asset(
                          appState.connector!.device == ChameleonDevice.ultra
                              ? 'assets/black-ultra-standing-front.webp'
                              : 'assets/black-lite-standing-front.webp',
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (appState.connector!.portName != "Demo")
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text("${localizations.firmware_version}: ",
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: min(
                                  MediaQuery.of(context).size.width / 50,
                                  MediaQuery.of(context).size.height / 30,
                                ),
                              )),
                          Text(data == null ? "…" : getVersion(data),
                              style: TextStyle(
                                fontSize: min(
                                  MediaQuery.of(context).size.width / 50,
                                  MediaQuery.of(context).size.height / 30,
                                ),
                              )),
                          Padding(
                            padding: const EdgeInsets.all(4.0),
                            child: IconButton(
                              onPressed: data == null
                                  ? null
                                  : () => checkForUpdates(data),
                              tooltip: localizations.check_updates,
                              icon: const Icon(Icons.update),
                            ),
                          ),
                        ],
                      ),
                    if (appState.connector!.portName == "Demo")
                      Container(
                        height: 48,
                        decoration: BoxDecoration(
                          color: appState.sharedPreferencesProvider
                              .getThemeComplementaryColor(),
                          borderRadius:
                              const BorderRadius.all(Radius.circular(8.0)),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 16.0),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Icon(
                              Icons.error_outline,
                            ),
                            const SizedBox(width: 16.0),
                            Expanded(
                              child: Text(
                                localizations.demo_firmware,
                                style: const TextStyle(
                                  fontSize: 16.0,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (data != null &&
                        !areCapabilitiesSupported(data.capabilities) &&
                        appState.connector!.portName != "Demo")
                      Container(
                        height: 48,
                        decoration: BoxDecoration(
                          color: appState.sharedPreferencesProvider
                              .getThemeComplementaryColor(),
                          borderRadius:
                              const BorderRadius.all(Radius.circular(8.0)),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 16.0),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Icon(
                              Icons.error_outline,
                            ),
                            const SizedBox(width: 16.0),
                            Expanded(
                              child: Text(
                                localizations.please_update_firmware,
                                style: const TextStyle(
                                  fontSize: 16.0,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => checkForUpdates(data),
                              child: Text(localizations.update),
                            ),
                          ],
                        ),
                      ),
                    Align(
                      alignment: Alignment.bottomRight,
                      child: Row(
                        children: [
                          const Spacer(),
                          Padding(
                            padding: const EdgeInsets.all(8.0),
                            child: IconButton(
                              onPressed:
                                  data == null ? null : toggleReaderDeviceMode,
                              tooltip: isReaderDeviceMode
                                  ? localizations.emulator_mode
                                  : localizations.reader_mode,
                              icon: Icon(isReaderDeviceMode
                                  ? Icons.nfc_sharp
                                  : Icons.barcode_reader),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(8.0),
                            child: IconButton(
                              tooltip: localizations.device_settings,
                              onPressed: data == null
                                  ? null
                                  : () => showDialog<String>(
                                      context: context,
                                      builder: (BuildContext dialogContext) =>
                                          const ChameleonSettings()),
                              icon: const Icon(Icons.settings),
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
        });
  }
}
