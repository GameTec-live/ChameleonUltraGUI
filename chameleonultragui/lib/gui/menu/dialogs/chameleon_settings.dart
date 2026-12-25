import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/gui/component/error_page.dart';
import 'package:chameleonultragui/gui/component/long_press_threshold_input.dart';
import 'package:chameleonultragui/gui/component/toggle_buttons.dart';
import 'package:chameleonultragui/gui/menu/dialogs/firmware_picker.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/flash.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/github.dart';
import 'package:chameleonultragui/helpers/validators.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:chameleonultragui/main.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class ChameleonSettings extends StatefulWidget {
  const ChameleonSettings({super.key});

  @override
  ChameleonSettingsState createState() => ChameleonSettingsState();
}

class ChameleonSettingsState extends State<ChameleonSettings> {
  final _bleKeyFormKey = GlobalKey<FormState>();
  final _wakeTimeFormKey = GlobalKey<FormState>();
  final _bleKeyController = TextEditingController();
  final _wakeTimeController = TextEditingController();

  late Future<DeviceSettings> _settingsFuture;

  /// Why the last change failed, shown until a change succeeds.
  String? _error;

  /// Part of the toggles' keys: they select a tapped item on their own, so a
  /// failed change has to recreate them to show the device's value again.
  int _failedChanges = 0;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _bleKeyController.dispose();
    _wakeTimeController.dispose();
    super.dispose();
  }

  void _loadSettings() {
    // The FutureBuilder shows the error, but may subscribe only after it occurs
    _settingsFuture = getSettingsData()..ignore();
  }

  Future<DeviceSettings> getSettingsData() async {
    var appState = context.read<ChameleonGUIState>();
    var settings = await appState.communicator!.getDeviceSettings();

    // Long press threshold is not part of device settings and older firmware
    // does not support it, so failing here leaves the setting hidden
    try {
      var capabilities = await appState.communicator!.getDeviceCapabilities();
      if (capabilities.contains(ChameleonCommand.getLongPressThreshold.value)) {
        settings.longPressThreshold =
            await appState.communicator!.getLongPressThreshold();
      }
    } catch (_) {}

    if (mounted) {
      _bleKeyController.text = settings.key;
      _wakeTimeController.text = settings.wakeTimeSeconds?.toString() ?? "";
    }

    return settings;
  }

  Future<void> flashWithProgress(
      ChameleonGUIState appState,
      ScaffoldMessengerState scaffoldMessenger,
      AppLocalizations localizations,
      {FirmwareBuild? firmware}) async {
    var snackBar = SnackBar(
      content: Text(localizations
          .downloading_fw(chameleonDeviceName(appState.connector!.device))),
      action: SnackBarAction(
        label: localizations.close,
        onPressed: () {},
      ),
    );

    scaffoldMessenger.showSnackBar(snackBar);
    try {
      await flashFirmware(appState,
          scaffoldMessenger: scaffoldMessenger, build: firmware);
    } catch (e) {
      scaffoldMessenger.hideCurrentSnackBar();
      snackBar = SnackBar(
        content: Text('${localizations.update_error}: ${e.toString()}'),
        action: SnackBarAction(
          label: localizations.close,
          onPressed: () {},
        ),
      );

      scaffoldMessenger.showSnackBar(snackBar);
    }
  }

  @override
  Widget build(BuildContext context) {
    var appState = context.watch<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;
    var scaffoldMessenger = ScaffoldMessenger.of(context);
    final buttonActions = [
      localizations.disable,
      localizations.forward,
      localizations.backward,
      localizations.clone_uid,
      localizations.charge,
      localizations.nfc_field_generator,
    ]
        .indexed
        .map((item) => DropdownMenuItem(
            value: getButtonConfigType(item.$1), child: Text(item.$2)))
        .toList();

    // Changes something on the device. If that fails, shows why and returns
    // false, so callers keep the dialog open for a retry.
    Future<bool> change(Future<void> Function() action) async {
      try {
        await action();
      } catch (e) {
        if (mounted) {
          setState(() {
            _error = "${localizations.error}: $e";
            _failedChanges++;
          });
        } else {
          scaffoldMessenger.showSnackBar(
              SnackBar(content: Text("${localizations.error}: $e")));
        }
        return false;
      }

      if (mounted) {
        setState(() => _error = null);
      }
      appState.changesMade();
      return true;
    }

    // Writes and persists a setting. onSaved updates the shown value, which
    // stays as it was on failure.
    Future<bool> changeSetting(
            Future<void> Function() write, void Function() onSaved) =>
        change(() async {
          await write();
          await appState.communicator!.saveSettings();
          onSaved();
        });

    return FutureBuilder(
        future: _settingsFuture,
        builder: (BuildContext buildContext,
            AsyncSnapshot<DeviceSettings> snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return AlertDialog(
                title: Text(localizations.device_settings),
                content: const Column(children: [CircularProgressIndicator()]));
          } else {
            // Missing if loading failed. The firmware and reset actions stay
            // available then, they may be what fixes the device.
            final settings = snapshot.data;
            return AlertDialog(
                title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(localizations.device_settings),
                    // Up here it's visible wherever the content is scrolled to
                    if (_error != null)
                      Text(_error!,
                          style: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(
                                  color: Theme.of(context).colorScheme.error)),
                  ],
                ),
                content: SingleChildScrollView(
                    child: Column(
                  children: [
                    Text("${localizations.firmware_management}:"),
                    const SizedBox(height: 10),
                    FittedBox(
                        alignment: Alignment.centerRight,
                        fit: BoxFit.scaleDown,
                        child: ElevatedButton(
                            onPressed: () async {
                              if (!await change(() =>
                                  appState.communicator!.enterDFUMode())) {
                                return;
                              }
                              appState.connector!.performDisconnect();
                              if (buildContext.mounted) {
                                Navigator.pop(buildContext);
                              }
                              appState.changesMade();
                            },
                            child: Row(
                              children: [
                                const Icon(Icons.medical_services_outlined),
                                Text(localizations.enter_dfu),
                              ],
                            ))),
                    const SizedBox(height: 10),
                    FittedBox(
                        alignment: Alignment.centerRight,
                        fit: BoxFit.scaleDown,
                        child: ElevatedButton(
                            onPressed: () async {
                              Navigator.pop(buildContext);
                              await flashWithProgress(
                                  appState, scaffoldMessenger, localizations);
                            },
                            child: Row(
                              children: [
                                const Icon(Icons.system_security_update),
                                Text(localizations.flash_via_dfu),
                              ],
                            ))),
                    const SizedBox(height: 10),
                    FittedBox(
                        alignment: Alignment.centerRight,
                        fit: BoxFit.scaleDown,
                        child: ElevatedButton(
                            onPressed: () async {
                              var device = appState.connector!.device;
                              var installedVersion = "";
                              try {
                                installedVersion = await appState
                                    .communicator!
                                    .getGitCommitHash();
                              } catch (_) {}

                              if (!buildContext.mounted) {
                                return;
                              }

                              // Fetched once here, so rebuilding the picker
                              // does not query GitHub again
                              var builds = fetchFirmwareBuilds(
                                  device,
                                  appState.sharedPreferencesProvider
                                      .getFirmwareRepository());
                              var firmware = await showDialog<FirmwareBuild>(
                                  context: buildContext,
                                  builder: (_) => FirmwarePicker(
                                      builds: builds,
                                      installedVersion: installedVersion));

                              if (firmware == null) {
                                return;
                              }

                              if (!buildContext.mounted) {
                                return;
                              }

                              Navigator.pop(buildContext);

                              // The list only fits the device it was fetched
                              // for, which may have been swapped meanwhile
                              if (!appState.connector!.connected ||
                                  appState.connector!.device != device) {
                                scaffoldMessenger.showSnackBar(SnackBar(
                                  content:
                                      Text(localizations.chameleon_changed),
                                  action: SnackBarAction(
                                    label: localizations.close,
                                    onPressed: () {},
                                  ),
                                ));
                                return;
                              }

                              await flashWithProgress(
                                  appState, scaffoldMessenger, localizations,
                                  firmware: firmware);
                            },
                            child: Row(
                              children: [
                                const Icon(Icons.history),
                                Text(localizations.flash_specific_version_dfu),
                              ],
                            ))),
                    const SizedBox(height: 10),
                    FittedBox(
                        alignment: Alignment.centerRight,
                        fit: BoxFit.scaleDown,
                        child: ElevatedButton(
                            onPressed: () async {
                              Navigator.pop(buildContext);
                              try {
                                await flashFirmwareZip(appState,
                                    scaffoldMessenger: scaffoldMessenger);
                              } catch (e) {
                                scaffoldMessenger.hideCurrentSnackBar();
                                var snackBar = SnackBar(
                                  content: Text(
                                      '${localizations.update_error}: ${e.toString()}'),
                                  action: SnackBarAction(
                                    label: localizations.close,
                                    onPressed: () {},
                                  ),
                                );
                                scaffoldMessenger.showSnackBar(snackBar);
                              }
                            },
                            child: Row(
                              children: [
                                const Icon(Icons.system_security_update_good),
                                Text(localizations.flash_zip_dfu),
                              ],
                            ))),
                    if (settings == null) ...[
                      const SizedBox(height: 10),
                      ErrorPage(errorMessage: snapshot.error.toString()),
                      TextButton(
                          onPressed: () => setState(_loadSettings),
                          child: Text(localizations.retry)),
                    ] else ...[
                      const SizedBox(height: 10),
                      Text("${localizations.animations}:"),
                      const SizedBox(height: 10),
                      ToggleButtonsWrapper(
                          key: ValueKey(('animation', _failedChanges)),
                          items: [
                            localizations.full,
                            localizations.mini,
                            localizations.none,
                            localizations.symmetric
                          ],
                          selectedValue: settings.animation.value,
                          onChange: (int index) async {
                            var animation = getAnimationModeType(index);

                            await changeSetting(
                                () => appState.communicator!
                                    .setAnimationMode(animation),
                                () => settings.animation = animation);
                          }),
                      ...(settings.wakeTimeSeconds != null)
                          ? [
                              const SizedBox(height: 10),
                              Text(localizations.wake_time_after_button_press),
                              const SizedBox(height: 10),
                              Form(
                                  key: _wakeTimeFormKey,
                                  autovalidateMode:
                                      AutovalidateMode.onUserInteraction,
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: TextFormField(
                                            controller: _wakeTimeController,
                                            keyboardType: TextInputType.number,
                                            validator: (value) =>
                                                validateIntRange(
                                                  value,
                                                  localizations,
                                                  min: 5,
                                                  max: 60,
                                                ),
                                            inputFormatters: [
                                              FilteringTextInputFormatter
                                                  .digitsOnly
                                            ],
                                            decoration: InputDecoration(
                                              labelText:
                                                  localizations.wake_time,
                                              hintText: "5-60",
                                            )),
                                      ),
                                      ElevatedButton(
                                        onPressed: () async {
                                          if (!_wakeTimeFormKey.currentState!
                                              .validate()) {
                                            return;
                                          }

                                          final seconds = int.parse(
                                              _wakeTimeController.text);
                                          await changeSetting(
                                              () => appState.communicator!
                                                  .setSleepTimeout(seconds),
                                              () => settings.wakeTimeSeconds =
                                                  seconds);
                                        },
                                        child: Text(localizations.save),
                                      ),
                                    ],
                                  )),
                            ]
                          : [],
                      const SizedBox(height: 10),
                      Text("${localizations.button_config}:"),
                      const SizedBox(height: 7),
                      Text("${localizations.button_x("A")}:",
                          textScaler: const TextScaler.linear(0.8)),
                      const SizedBox(height: 7),
                      DropdownButton<ButtonConfig>(
                          isExpanded: true,
                          items: buttonActions,
                          value: settings.aPress,
                          onChanged: (ButtonConfig? mode) async {
                            if (mode == null) return;

                            await changeSetting(
                                () => appState.communicator!
                                    .setButtonConfig(ButtonType.a, mode),
                                () => settings.aPress = mode);
                          }),
                      const SizedBox(height: 7),
                      Text("${localizations.button_x("B")}:",
                          textScaler: const TextScaler.linear(0.8)),
                      const SizedBox(height: 7),
                      DropdownButton<ButtonConfig>(
                          isExpanded: true,
                          items: buttonActions,
                          value: settings.bPress,
                          onChanged: (ButtonConfig? mode) async {
                            if (mode == null) return;

                            await changeSetting(
                                () => appState.communicator!
                                    .setButtonConfig(ButtonType.b, mode),
                                () => settings.bPress = mode);
                          }),
                      const SizedBox(height: 7),
                      Text(localizations.long_press,
                          textScaler: const TextScaler.linear(0.9)),
                      const SizedBox(height: 7),
                      Text("${localizations.button_x("A")}:",
                          textScaler: const TextScaler.linear(0.8)),
                      const SizedBox(height: 7),
                      DropdownButton<ButtonConfig>(
                          isExpanded: true,
                          items: buttonActions,
                          value: settings.aLongPress,
                          onChanged: (ButtonConfig? mode) async {
                            if (mode == null) return;

                            await changeSetting(
                                () => appState.communicator!
                                    .setLongButtonConfig(ButtonType.a, mode),
                                () => settings.aLongPress = mode);
                          }),
                      const SizedBox(height: 7),
                      Text("${localizations.button_x("B")}:",
                          textScaler: const TextScaler.linear(0.8)),
                      const SizedBox(height: 7),
                      DropdownButton<ButtonConfig>(
                          isExpanded: true,
                          items: buttonActions,
                          value: settings.bLongPress,
                          onChanged: (ButtonConfig? mode) async {
                            if (mode == null) return;

                            await changeSetting(
                                () => appState.communicator!
                                    .setLongButtonConfig(ButtonType.b, mode),
                                () => settings.bLongPress = mode);
                          }),
                      ...(settings.longPressThreshold != null)
                          ? [
                              const SizedBox(height: 7),
                              Text(localizations.long_press_threshold,
                                  textScaler: const TextScaler.linear(0.8)),
                              // Keyed so typed value survives when the toggles
                              // around it get new keys
                              LongPressThresholdInput(
                                  key: const ValueKey('long_press_threshold'),
                                  initialValue: settings.longPressThreshold!,
                                  onSave: (int threshold) async {
                                    await changeSetting(
                                        () => appState.communicator!
                                            .setLongPressThreshold(threshold),
                                        () => settings.longPressThreshold =
                                            threshold);
                                  }),
                            ]
                          : [],
                      const SizedBox(height: 10),
                      const Text("BLE:"),
                      const SizedBox(height: 10),
                      Text('${localizations.ble_pairing}:'),
                      const SizedBox(height: 10),
                      ToggleButtonsWrapper(
                          key: ValueKey(('ble_pairing', _failedChanges)),
                          items: [
                            localizations.enabled,
                            localizations.disabled,
                          ],
                          selectedValue: settings.pairingEnabled ? 0 : 1,
                          onChange: (int index) async {
                            await changeSetting(
                                () => appState.communicator!
                                    .setBLEPairEnabled(index == 0),
                                () => settings.pairingEnabled = index == 0);
                          }),
                      ...(settings.pairingEnabled)
                          ? [
                              const SizedBox(height: 10),
                              FittedBox(
                                  alignment: Alignment.centerRight,
                                  fit: BoxFit.scaleDown,
                                  child: ElevatedButton(
                                      onPressed: () async {
                                        showDialog(
                                          context: context,
                                          builder: (BuildContext context) =>
                                              AlertDialog(
                                            title: Text(
                                                localizations.clear_ble_bonds),
                                            content: Text(localizations
                                                .clear_ble_bonds_confirmation),
                                            actions: <Widget>[
                                              TextButton(
                                                onPressed: () async {
                                                  if (await change(() => appState
                                                          .communicator!
                                                          .clearBLEBoundedDevices()) &&
                                                      appState.connector!
                                                              .connectionType ==
                                                          ConnectionType.ble) {
                                                    await appState.connector!
                                                        .performDisconnect();
                                                  }

                                                  // On failure too, the error
                                                  // is in the settings below
                                                  if (context.mounted) {
                                                    Navigator.pop(context);
                                                  }

                                                  appState.changesMade();
                                                },
                                                child: Text(localizations.yes),
                                              ),
                                              TextButton(
                                                onPressed: () {
                                                  if (context.mounted) {
                                                    Navigator.pop(context);
                                                  }
                                                },
                                                child: Text(localizations.no),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
                                      child: Row(
                                        children: [
                                          const Icon(Icons.settings_bluetooth),
                                          Text(localizations.clear_ble_bonds),
                                        ],
                                      ))),
                              Form(
                                  key: _bleKeyFormKey,
                                  autovalidateMode:
                                      AutovalidateMode.onUserInteraction,
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: TextFormField(
                                            controller: _bleKeyController,
                                            maxLength: 6,
                                            validator: (value) =>
                                                validateBlePin(
                                                    value, localizations),
                                            inputFormatters: [
                                              FilteringTextInputFormatter
                                                  .digitsOnly
                                            ],
                                            decoration: InputDecoration(
                                              labelText: localizations.ble_pin,
                                              hintText: localizations.enter_pin,
                                            )),
                                      ),
                                      ElevatedButton(
                                        onPressed: () async {
                                          if (_bleKeyFormKey.currentState!
                                              .validate()) {
                                            if (await changeSetting(
                                                    () => appState.communicator!
                                                        .setBLEConnectKey(
                                                            _bleKeyController
                                                                .text),
                                                    () {}) &&
                                                context.mounted) {
                                              Navigator.pop(context);
                                            }
                                          }
                                        },
                                        child: Text(localizations.save),
                                      ),
                                    ],
                                  )),
                            ]
                          : [],
                    ],
                    const SizedBox(height: 10),
                    Text("${localizations.other}:"),
                    const SizedBox(height: 10),
                    FittedBox(
                        alignment: Alignment.centerRight,
                        fit: BoxFit.scaleDown,
                        child: ElevatedButton(
                            onPressed: () async {
                              if (await change(() =>
                                      appState.communicator!.resetSettings()) &&
                                  context.mounted) {
                                Navigator.pop(context);
                              }
                            },
                            child: Row(
                              children: [
                                const Icon(Icons.lock_reset),
                                Text(localizations.reset_settings),
                              ],
                            ))),
                    const SizedBox(height: 10),
                    FittedBox(
                        alignment: Alignment.centerRight,
                        fit: BoxFit.scaleDown,
                        child: ElevatedButton(
                            onPressed: () async {
                              // Ask for confirmation
                              Navigator.pop(context);
                              showDialog(
                                context: context,
                                builder: (BuildContext context) => AlertDialog(
                                  title: Text(localizations.factory_reset),
                                  content: Text(
                                      localizations.factory_reset_confirmation),
                                  actions: <Widget>[
                                    TextButton(
                                      onPressed: () async {
                                        if (!await change(() => appState
                                            .communicator!
                                            .factoryReset())) {
                                          return;
                                        }
                                        await appState.connector!
                                            .performDisconnect();

                                        if (context.mounted) {
                                          Navigator.pop(context);
                                        }

                                        appState.changesMade();
                                      },
                                      child: Text(localizations.yes),
                                    ),
                                    TextButton(
                                      onPressed: () => Navigator.pop(
                                          context, localizations.cancel),
                                      child: Text(localizations.no),
                                    ),
                                  ],
                                ),
                              );
                            },
                            child: Row(
                              children: [
                                const Icon(Icons.restore_from_trash_outlined),
                                Text(localizations.factory_reset),
                              ],
                            ))),
                  ],
                )));
          }
        });
  }
}
