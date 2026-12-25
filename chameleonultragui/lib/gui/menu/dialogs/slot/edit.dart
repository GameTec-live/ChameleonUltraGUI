import 'package:chameleonultragui/gui/component/error_page.dart';
import 'package:chameleonultragui/gui/component/toggle_buttons.dart';
import 'package:chameleonultragui/gui/menu/pages/mfkey32.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/helpers/mifare_ultralight/general.dart';
import 'package:chameleonultragui/helpers/validators.dart';
import 'package:flutter/material.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:chameleonultragui/main.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class SlotEditMenu extends StatefulWidget {
  final String name;
  final bool isEnabled;
  final TagType slotType;
  final TagFrequency frequency;
  final int slot;
  final dynamic update;

  const SlotEditMenu(
      {super.key,
      required this.name,
      required this.isEnabled,
      required this.slotType,
      required this.frequency,
      required this.slot,
      required this.update});

  @override
  SlotEditMenuState createState() => SlotEditMenuState();
}

class SlotEditMenuState extends State<SlotEditMenu> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  TextEditingController nameController = TextEditingController();
  TextEditingController uidController = TextEditingController();
  TextEditingController sakController = TextEditingController();
  TextEditingController atqaController = TextEditingController();
  TextEditingController atsController = TextEditingController();

  TextEditingController ultralightVersionController = TextEditingController();
  TextEditingController ultralightSignatureController = TextEditingController();
  List<TextEditingController> ultralightCounterControllers = [];

  TextEditingController hidTypeController = TextEditingController();
  TextEditingController facilityCodeController = TextEditingController();
  TextEditingController issueLevelController = TextEditingController();
  TextEditingController oemController = TextEditingController();

  TagType? selectedType;
  // Type the shown values were loaded for, unknown while there are none
  TagType previousTagType = TagType.unknown;
  EmulatorSettings? emulatorSettings;
  Mf1PrngType? mf1PrngType;
  int detectionCount = 0;

  Future<void>? _info;
  // Loading or saving
  bool _busy = false;
  // Why the last change failed, shown until a change succeeds
  String? _error;
  // Type the slot has on the device. A save can fail after changing it.
  late TagType _slotType;
  bool _typeChangeUnfinished = false;

  @override
  void initState() {
    super.initState();
    selectedType = _slotType = widget.slotType;
    nameController.text = widget.name;
    loadInfo();
  }

  @override
  void dispose() {
    for (var controller in [
      nameController,
      uidController,
      sakController,
      atqaController,
      atsController,
      ultralightVersionController,
      ultralightSignatureController,
      ...ultralightCounterControllers,
      hidTypeController,
      facilityCodeController,
      issueLevelController,
      oemController,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  String getMf1PrngLabel(Mf1PrngType type, AppLocalizations localizations) {
    switch (type) {
      case Mf1PrngType.static:
        return localizations.prng_type_static;
      case Mf1PrngType.weak:
        return localizations.prng_type_weak;
      case Mf1PrngType.hard:
        return localizations.prng_type_hard;
    }
  }

  /// Loads the values [selectedType] needs on top of the ones already shown.
  void loadInfo() {
    if (previousTagType == selectedType ||
        isMifareClassic(previousTagType) && isMifareClassic(selectedType!)) {
      previousTagType = selectedType!;
      return;
    }

    _busy = true;
    previousTagType = TagType.unknown;
    emulatorSettings = null;
    mf1PrngType = null;
    detectionCount = 0;
    _info = updateInfo().whenComplete(() {
      _busy = false;
      if (mounted) {
        setState(() {});
      }
    })
      // The FutureBuilder shows the error, but may subscribe after it occurs
      ..ignore();
  }

  /// Shows a value from the device, unless there already is one, as that may
  /// have been typed.
  void _fill(TextEditingController controller, String value) {
    if (mounted && controller.text.isEmpty) {
      controller.text = value;
    }
  }

  /// Like [_fill], but also replaces a UID that can't be valid for the type.
  void _fillUid(Uint8List uid) {
    if (mounted &&
        uid.isNotEmpty &&
        validateUid(uidController.text, AppLocalizations.of(context)!,
                selectedType!) !=
            null) {
      uidController.text = bytesToHexSpace(uid);
    }
  }

  /// Reads the slot. The device answers without data, causing a [RangeError],
  /// if it has no such value, usually because the slot still has another type.
  /// The value stays empty then, while other errors fail the load.
  Future<void> updateInfo() async {
    var appState = context.read<ChameleonGUIState>();

    await appState.communicator!.activateSlot(widget.slot);

    if (isEM410X(selectedType!)) {
      try {
        _fillUid(await appState.communicator!.getEM410XEmulatorID());
      } on RangeError catch (_) {}
    } else if (selectedType! == TagType.hidProx) {
      try {
        HIDCard hidCard = await appState.communicator!.getHIDProxEmulatorID();
        _fillUid(hidCard.uid);
        _fill(hidTypeController, hidCard.hidType.toString());
        _fill(facilityCodeController, hidCard.facilityCode.toString());
        _fill(issueLevelController, hidCard.issueLevel.toString());
        _fill(oemController, hidCard.oem.toString());
      } on RangeError catch (_) {}
    } else if (selectedType! == TagType.viking) {
      try {
        VikingCard vikingCard =
            await appState.communicator!.getVikingEmulatorID();
        _fillUid(vikingCard.uid);
      } on RangeError catch (_) {}
    } else if (selectedType! == TagType.jablotron) {
      try {
        JablotronCard jablotronCard =
            await appState.communicator!.getJablotronEmulatorID();
        _fillUid(jablotronCard.uid);
      } on RangeError catch (_) {}
    } else if (selectedType! == TagType.pac) {
      try {
        PacCard pacCard = await appState.communicator!.getPacEmulatorID();
        _fillUid(pacCard.uid);
      } on RangeError catch (_) {}
    } else if (selectedType! == TagType.ioProx) {
      try {
        IoProxCard ioProxCard =
            await appState.communicator!.getIoProxEmulatorID();
        _fillUid(ioProxCard.uid);
      } on RangeError catch (_) {}
    } else if (selectedType! == TagType.idteck) {
      try {
        IdteckCard idteckCard =
            await appState.communicator!.getIdteckEmulatorID();
        _fillUid(idteckCard.uid);
      } on RangeError catch (_) {}
    } else if (isMifareClassic(selectedType!) ||
        isMifareUltralight(selectedType!) ||
        selectedType! == TagType.hf14a4) {
      try {
        CardData data = await appState.communicator!.mf1GetAntiCollData();
        _fillUid(data.uid);
        _fill(sakController, bytesToHex(u8ToBytes(data.sak)));
        _fill(atqaController, bytesToHexSpace(data.atqa));
        _fill(atsController, bytesToHexSpace(data.ats));

        if (isMifareClassic(selectedType!)) {
          emulatorSettings =
              await appState.communicator!.getMf1EmulatorSettings();

          if (emulatorSettings!.isDetectionEnabled) {
            detectionCount =
                await appState.communicator!.getMf1DetectionCount();
          }

          try {
            mf1PrngType = await appState.communicator!.getMf1PrngType();
          } catch (_) {}
        } else if (isMifareUltralight(selectedType!)) {
          Uint8List version =
              await appState.communicator!.mf0EmulatorGetVersionData();
          _fill(ultralightVersionController, bytesToHexSpace(version));

          Uint8List signature =
              await appState.communicator!.mf0EmulatorGetSignatureData();
          _fill(ultralightSignatureController, bytesToHexSpace(signature));

          if (mfUltralightHasCounters(selectedType!)) {
            int counterCount = mfUltralightGetCounterCount(selectedType!);

            for (int i = ultralightCounterControllers.length;
                i < counterCount;
                i++) {
              var counterData =
                  await appState.communicator!.mf0EmulatorGetCounterData(i);
              if (!mounted) {
                return;
              }
              ultralightCounterControllers
                  .add(TextEditingController(text: counterData.$1.toString()));
            }
          }

          emulatorSettings =
              await appState.communicator!.mf0NtagGetEmulatorConfig();

          if (emulatorSettings!.isDetectionEnabled) {
            detectionCount =
                await appState.communicator!.mf0NtagGetDetectionCount();
          }
        }
      } on RangeError catch (_) {}
    }

    previousTagType = selectedType!;
  }

  /// Writes everything to the slot. Returns false if only the name wasn't
  /// accepted.
  Future<bool> save(String name) async {
    var appState = Provider.of<ChameleonGUIState>(context, listen: false);

    await appState.communicator!.activateSlot(widget.slot);
    if (_slotType != selectedType || _typeChangeUnfinished) {
      _typeChangeUnfinished = true;
      await appState.communicator!.setSlotType(widget.slot, selectedType!);
      bool oldIsClassic = isMifareClassic(_slotType);
      bool newIsClassic = isMifareClassic(selectedType!);
      bool oldIsUltralight = isMifareUltralight(_slotType);
      bool newIsUltralight = isMifareUltralight(selectedType!);

      if (!((oldIsClassic && newIsClassic) ||
          (oldIsUltralight && newIsUltralight))) {
        await appState.communicator!
            .setDefaultDataToSlot(widget.slot, selectedType!);
      }
      _slotType = selectedType!;
      _typeChangeUnfinished = false;
    }

    if (isEM410X(selectedType!)) {
      await appState.communicator!
          .setEM410XEmulatorID(hexToBytes(uidController.text));
    } else if (selectedType! == TagType.hidProx) {
      int hidType = int.tryParse(hidTypeController.text) ?? 1;
      int facilityCode = int.parse(facilityCodeController.text);
      int issueLevel = int.parse(issueLevelController.text);
      int oem = int.parse(oemController.text);

      Uint8List uid = hexToBytes(uidController.text.replaceAll(' ', ''));

      HIDCard hidCard = HIDCard(
        hidType: hidType,
        facilityCode: facilityCode,
        uid: uid,
        issueLevel: issueLevel,
        oem: oem,
      );

      await appState.communicator!
          .setHIDProxEmulatorID(hexToBytes(hidCard.toString()));
    } else if (selectedType! == TagType.viking) {
      await appState.communicator!.setVikingEmulatorID(
          hexToBytes(uidController.text.replaceAll(' ', '')));
    } else if (selectedType! == TagType.jablotron) {
      await appState.communicator!.setJablotronEmulatorID(
          hexToBytes(uidController.text.replaceAll(' ', '')));
    } else if (selectedType! == TagType.pac) {
      await appState.communicator!
          .setPacEmulatorID(hexToBytes(uidController.text.replaceAll(' ', '')));
    } else if (selectedType! == TagType.ioProx) {
      await appState.communicator!.setIoProxEmulatorID(
          hexToBytes(uidController.text.replaceAll(' ', '')));
    } else if (selectedType! == TagType.idteck) {
      await appState.communicator!.setIdteckEmulatorID(
          hexToBytes(uidController.text.replaceAll(' ', '')));
    } else if (isMifareClassic(selectedType!) ||
        isMifareUltralight(selectedType!) ||
        selectedType! == TagType.hf14a4) {
      var cardData = CardData(
          uid: hexToBytes(uidController.text),
          atqa: hexToBytes(atqaController.text),
          sak: bytesToU8(hexToBytes(sakController.text)),
          ats: hexToBytes(atsController.text));
      await appState.communicator!.setMf1AntiCollision(cardData);

      // Save Ultralight-specific data
      if (isMifareUltralight(selectedType!)) {
        await appState.communicator!.mf0EmulatorSetVersionData(
            hexToBytes(ultralightVersionController.text));

        await appState.communicator!.mf0EmulatorSetSignatureData(
            hexToBytes(ultralightSignatureController.text));

        if (mfUltralightHasCounters(selectedType!)) {
          for (final (i, controller) in shownCounters.indexed) {
            int counterValue = int.tryParse(controller.text) ?? 0;
            await appState.communicator!
                .mf0EmulatorSetCounterData(i, counterValue, true);
          }
        }
      }
    }

    // The rest is worth keeping if the name is refused, so save it either way
    bool nameStored = await appState.communicator!
        .setSlotTagName(widget.slot, name, widget.frequency);
    await appState.communicator!.saveSlotData();
    return nameStored;
  }

  /// Saves and closes the dialog, or shows why saving failed.
  Future<void> saveAndClose() async {
    var localizations = AppLocalizations.of(context)!;
    var scaffoldMessenger = ScaffoldMessenger.of(context);
    String name = nameController.text;
    String? error;

    setState(() => _busy = true);
    try {
      if (!await save(name)) {
        error = localizations.slot_name_rejected;
      }
    } catch (e) {
      error = "${localizations.error}: $e";
    }

    if (mounted) {
      setState(() {
        _busy = false;
        _error = error;
      });
    } else if (error != null) {
      scaffoldMessenger.showSnackBar(SnackBar(content: Text(error)));
    }

    // The type may have changed even if something after it failed
    if (error == null || _slotType != widget.slotType) {
      widget.update(
          error == null ? name : widget.name, widget.frequency, _slotType);
    }

    if (error == null && mounted) {
      Navigator.pop(context);
    }
  }

  /// Changes an emulator setting, which applies right away. Returns whether it
  /// worked, for the toggle to go back otherwise.
  Future<bool> changeSetting(Future<void> Function() change) async {
    var localizations = AppLocalizations.of(context)!;
    String? error;
    try {
      await change();
    } catch (e) {
      error = "${localizations.error}: $e";
    }
    if (mounted) {
      setState(() => _error = error);
    }
    return error == null;
  }

  /// The controllers also hold counters typed for a type with more of them.
  Iterable<TextEditingController> get shownCounters =>
      ultralightCounterControllers
          .take(mfUltralightGetCounterCount(selectedType!));

  @override
  Widget build(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;
    var appState = context.watch<ChameleonGUIState>();

    return AlertDialog(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(localizations.edit_slot_data),
          // Up here it's visible wherever the content is scrolled to
          if (_error != null)
            Text(_error!,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: Theme.of(context).colorScheme.error)),
        ],
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: Column(
            children: [
              TextFormField(
                controller: nameController,
                validator: (value) => validateName(value, localizations),
              ),
              const SizedBox(height: 8),
              DropdownButton<TagType>(
                value: selectedType,
                items: [
                  ...getTagTypesByFrequency(widget.frequency),
                  TagType.unknown
                ].map<DropdownMenuItem<TagType>>((TagType type) {
                  return DropdownMenuItem<TagType>(
                    value: type,
                    child: Text(
                      chameleonTagToString(type, localizations),
                    ),
                  );
                }).toList(),
                onChanged: _busy
                    ? null
                    : (TagType? newValue) {
                        if (newValue! != TagType.unknown) {
                          setState(() {
                            selectedType = newValue;
                            loadInfo();
                          });
                        }
                      },
              ),
              FutureBuilder(
                  future: _info,
                  builder: (BuildContext context, AsyncSnapshot snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Column(
                          children: [CircularProgressIndicator()]);
                    } else if (snapshot.hasError) {
                      return Column(children: [
                        ErrorPage(errorMessage: snapshot.error.toString()),
                        TextButton(
                            onPressed: () => setState(loadInfo),
                            child: Text(localizations.retry)),
                      ]);
                    } else {
                      return Visibility(
                          visible: selectedType != TagType.unknown,
                          child: Column(children: [
                            Column(children: [
                              const SizedBox(height: 8),
                              TextFormField(
                                controller: uidController,
                                decoration: InputDecoration(
                                    labelText: localizations.uid,
                                    hintText: localizations
                                        .enter_something(localizations.uid)),
                                inputFormatters: hexFormatter,
                                validator: (value) => validateUid(
                                    value,
                                    localizations,
                                    selectedType ?? widget.slotType),
                              ),
                              Visibility(
                                  visible: chameleonTagToFrequency(
                                          selectedType ?? widget.slotType) !=
                                      TagFrequency.lf,
                                  child: Column(
                                    children: [
                                      const SizedBox(height: 20),
                                      TextFormField(
                                        controller: sakController,
                                        decoration: InputDecoration(
                                            labelText: localizations.sak,
                                            hintText:
                                                localizations.enter_something(
                                                    localizations.sak)),
                                        inputFormatters: hexFormatter,
                                        validator: (value) =>
                                            chameleonTagToFrequency(
                                                        selectedType ??
                                                            widget.slotType) ==
                                                    TagFrequency.lf
                                                ? null
                                                : validateHex(
                                                    value, localizations,
                                                    exactBytes: 1,
                                                    fieldName:
                                                        localizations.sak,
                                                    required: true),
                                      ),
                                      const SizedBox(height: 20),
                                      TextFormField(
                                        controller: atqaController,
                                        decoration: InputDecoration(
                                            labelText: localizations.atqa,
                                            hintText:
                                                localizations.enter_something(
                                                    localizations.atqa)),
                                        inputFormatters: hexFormatter,
                                        validator: (value) =>
                                            chameleonTagToFrequency(
                                                        selectedType ??
                                                            widget.slotType) ==
                                                    TagFrequency.lf
                                                ? null
                                                : validateHex(
                                                    value, localizations,
                                                    exactBytes: 2,
                                                    fieldName:
                                                        localizations.atqa,
                                                    required: true),
                                      ),
                                      const SizedBox(height: 20),
                                      TextFormField(
                                          controller: atsController,
                                          decoration: InputDecoration(
                                              labelText: localizations.ats,
                                              hintText:
                                                  localizations.enter_something(
                                                      localizations.ats)),
                                          inputFormatters: hexFormatter,
                                          validator: (value) => validateHex(
                                              value, localizations)),
                                      if (isMifareUltralight(
                                          selectedType!)) ...[
                                        const SizedBox(height: 20),
                                        TextFormField(
                                            controller:
                                                ultralightVersionController,
                                            decoration: InputDecoration(
                                                labelText: localizations
                                                    .ultralight_version,
                                                hintText: localizations
                                                    .enter_something(localizations
                                                        .ultralight_version)),
                                            validator: (value) => validateHex(
                                                value, localizations)),
                                        const SizedBox(height: 20),
                                        TextFormField(
                                            controller:
                                                ultralightSignatureController,
                                            decoration: InputDecoration(
                                                labelText: localizations
                                                    .ultralight_signature,
                                                hintText: localizations
                                                    .enter_something(localizations
                                                        .ultralight_signature)),
                                            validator: (value) => validateHex(
                                                value, localizations)),
                                        if (mfUltralightHasCounters(
                                            selectedType!)) ...[
                                          const SizedBox(height: 20),
                                          ...shownCounters.indexed.map((entry) {
                                            final (index, controller) = entry;
                                            return Padding(
                                              padding: const EdgeInsets.only(
                                                  bottom: 10),
                                              child: TextFormField(
                                                controller: controller,
                                                decoration: InputDecoration(
                                                    labelText: localizations
                                                        .ultralight_counter(
                                                            index),
                                                    hintText: localizations
                                                        .ultralight_counter_value),
                                                validator: (value) =>
                                                    validateIntRange(
                                                        value, localizations,
                                                        min: 0,
                                                        max: 16777215,
                                                        emptyMessage: localizations
                                                            .counter_value_empty),
                                              ),
                                            );
                                          }),
                                        ],
                                      ],
                                      if (isMifareClassic(selectedType!) &&
                                          emulatorSettings != null)
                                        Column(children: [
                                          const SizedBox(height: 20),
                                          Text(
                                            localizations
                                                .mifare_classic_emulator_settings,
                                            textScaler:
                                                const TextScaler.linear(1.1),
                                          ),
                                          const SizedBox(height: 8),
                                          Text(localizations.mode_gen1a),
                                          const SizedBox(height: 8),
                                          ToggleButtonsWrapper(
                                              items: [
                                                localizations.yes,
                                                localizations.no
                                              ],
                                              selectedValue:
                                                  emulatorSettings!.isGen1a
                                                      ? 0
                                                      : 1,
                                              onChange: (int index) =>
                                                  changeSetting(() => appState
                                                      .communicator!
                                                      .setMf1Gen1aMode(
                                                          index == 0))),
                                          const SizedBox(height: 8),
                                          Text(localizations.mode_gen2),
                                          const SizedBox(height: 8),
                                          ToggleButtonsWrapper(
                                              items: [
                                                localizations.yes,
                                                localizations.no
                                              ],
                                              selectedValue:
                                                  emulatorSettings!.isGen2
                                                      ? 0
                                                      : 1,
                                              onChange: (int index) =>
                                                  changeSetting(() => appState
                                                      .communicator!
                                                      .setMf1Gen2Mode(
                                                          index == 0))),
                                          if (mf1PrngType != null) ...[
                                            const SizedBox(height: 8),
                                            Text(localizations.prng_type),
                                            const SizedBox(height: 8),
                                            ToggleButtonsWrapper(
                                                items: Mf1PrngType.values
                                                    .map((type) =>
                                                        getMf1PrngLabel(type,
                                                            localizations))
                                                    .toList(),
                                                selectedValue:
                                                    mf1PrngType!.value,
                                                onChange: (int index) =>
                                                    changeSetting(() => appState
                                                        .communicator!
                                                        .setMf1PrngType(
                                                            Mf1PrngType.values[
                                                                index]))),
                                          ],
                                          const SizedBox(height: 8),
                                          Text(localizations.use_from_block),
                                          const SizedBox(height: 8),
                                          ToggleButtonsWrapper(
                                              items: [
                                                localizations.yes,
                                                localizations.no
                                              ],
                                              selectedValue:
                                                  emulatorSettings!.isAntiColl
                                                      ? 0
                                                      : 1,
                                              onChange: (int index) =>
                                                  changeSetting(() => appState
                                                      .communicator!
                                                      .setMf1UseFirstBlockColl(
                                                          index == 0))),
                                          const SizedBox(height: 8),
                                          Text(localizations
                                              .collect_nonces('Mfkey32')),
                                          const SizedBox(height: 8),
                                          ToggleButtonsWrapper(
                                              items: [
                                                localizations.yes,
                                                localizations.no
                                              ],
                                              selectedValue: emulatorSettings!
                                                      .isDetectionEnabled
                                                  ? 0
                                                  : 1,
                                              onChange: (int index) =>
                                                  changeSetting(() => appState
                                                      .communicator!
                                                      .setMf1DetectionStatus(
                                                          index == 0))),
                                          ...(emulatorSettings!
                                                  .isDetectionEnabled)
                                              ? [
                                                  ...(detectionCount == 0)
                                                      ? [
                                                          const SizedBox(
                                                              height: 8),
                                                          Text(
                                                              localizations
                                                                  .present_cham_reader_keys,
                                                              textScaler:
                                                                  const TextScaler
                                                                      .linear(
                                                                      0.8))
                                                        ]
                                                      : [
                                                          const SizedBox(
                                                              height: 8),
                                                          Row(
                                                              mainAxisAlignment:
                                                                  MainAxisAlignment
                                                                      .center,
                                                              children: [
                                                                TextButton(
                                                                    onPressed:
                                                                        () {
                                                                      Navigator.pop(
                                                                          context);
                                                                      Navigator
                                                                          .push(
                                                                        context,
                                                                        MaterialPageRoute(
                                                                          builder: (context) =>
                                                                              const Mfkey32Menu(),
                                                                        ),
                                                                      );
                                                                    },
                                                                    child: Row(
                                                                      children: [
                                                                        const Icon(
                                                                            Icons.lock_open),
                                                                        Text(localizations
                                                                            .recover_keys),
                                                                      ],
                                                                    )),
                                                              ]),
                                                        ],
                                                ]
                                              : [
                                                  const SizedBox(height: 8),
                                                  Text(
                                                      localizations
                                                          .ena_coll_recover_keys,
                                                      textScaler:
                                                          const TextScaler
                                                              .linear(0.8))
                                                ],
                                          const SizedBox(height: 8),
                                          Text(localizations.write_mode),
                                          const SizedBox(height: 8),
                                          ToggleButtonsWrapper(
                                              items: [
                                                localizations.normal,
                                                localizations.decline,
                                                localizations.deceive,
                                                localizations.shadow
                                              ],
                                              selectedValue: emulatorSettings!
                                                  .writeMode.value,
                                              onChange: (int index) =>
                                                  changeSetting(() => appState
                                                      .communicator!
                                                      .setMf1WriteMode(
                                                          MifareWriteMode
                                                              .values[index]))),
                                        ]),
                                      if (isMifareUltralight(selectedType!) &&
                                          emulatorSettings != null)
                                        Column(children: [
                                          const SizedBox(height: 20),
                                          Text(
                                            localizations
                                                .mifare_ultralight_emulator_settings,
                                            textScaler:
                                                const TextScaler.linear(1.1),
                                          ),
                                          const SizedBox(height: 8),
                                          Text(localizations.mode_gen2),
                                          const SizedBox(height: 8),
                                          ToggleButtonsWrapper(
                                              items: [
                                                localizations.yes,
                                                localizations.no
                                              ],
                                              selectedValue:
                                                  emulatorSettings!.isGen2
                                                      ? 0
                                                      : 1,
                                              onChange: (int index) =>
                                                  changeSetting(() => appState
                                                      .communicator!
                                                      .mf0SetMagicMode(
                                                          index == 0))),
                                          if (selectedType !=
                                              TagType.ultralightC) ...[
                                            const SizedBox(height: 8),
                                            Text(localizations
                                                .password_detection),
                                            const SizedBox(height: 8),
                                            ToggleButtonsWrapper(
                                                items: [
                                                  localizations.yes,
                                                  localizations.no
                                                ],
                                                selectedValue: emulatorSettings!
                                                        .isDetectionEnabled
                                                    ? 0
                                                    : 1,
                                                onChange: (int index) =>
                                                    changeSetting(() => appState
                                                        .communicator!
                                                        .mf0NtagSetDetectionEnable(
                                                            index == 0))),
                                            ...(emulatorSettings!
                                                    .isDetectionEnabled)
                                                ? [
                                                    ...(detectionCount == 0)
                                                        ? [
                                                            const SizedBox(
                                                                height: 8),
                                                            Text(
                                                                localizations
                                                                    .present_cham_reader_keys,
                                                                textScaler:
                                                                    const TextScaler
                                                                        .linear(
                                                                        0.8))
                                                          ]
                                                        : [
                                                            const SizedBox(
                                                                height: 8),
                                                            Text(
                                                                '${localizations.passwords_detected}: $detectionCount',
                                                                textScaler:
                                                                    const TextScaler
                                                                        .linear(
                                                                        0.9)),
                                                            const SizedBox(
                                                                height: 8),
                                                            Row(
                                                                mainAxisAlignment:
                                                                    MainAxisAlignment
                                                                        .center,
                                                                children: [
                                                                  TextButton(
                                                                      onPressed:
                                                                          () async {
                                                                        List<String>
                                                                            passwords =
                                                                            await appState.communicator!.mf0NtagGetDetectionLog(0);

                                                                        if (!context
                                                                            .mounted) {
                                                                          return;
                                                                        }

                                                                        showDialog(
                                                                          context:
                                                                              context,
                                                                          builder:
                                                                              (BuildContext context) {
                                                                            TextEditingController
                                                                                passwordController =
                                                                                TextEditingController();
                                                                            passwordController.text =
                                                                                passwords.join('\n').toUpperCase();

                                                                            return AlertDialog(
                                                                              title: Text(localizations.detected_passwords),
                                                                              content: SizedBox(
                                                                                width: double.maxFinite,
                                                                                child: TextFormField(
                                                                                  maxLines: null,
                                                                                  controller: passwordController,
                                                                                  readOnly: true,
                                                                                  style: const TextStyle(fontFamily: 'RobotoMono', fontSize: 16.0),
                                                                                ),
                                                                              ),
                                                                              actions: [
                                                                                TextButton(
                                                                                  onPressed: () {
                                                                                    Navigator.of(context).pop();
                                                                                  },
                                                                                  child: Text(localizations.close),
                                                                                ),
                                                                              ],
                                                                            );
                                                                          },
                                                                        );
                                                                      },
                                                                      child:
                                                                          Row(
                                                                        children: [
                                                                          const Icon(
                                                                              Icons.visibility),
                                                                          Text(localizations
                                                                              .view_passwords),
                                                                        ],
                                                                      )),
                                                                ]),
                                                          ],
                                                  ]
                                                : [
                                                    const SizedBox(height: 8),
                                                    Text(
                                                        localizations
                                                            .enable_password_detection,
                                                        textScaler:
                                                            const TextScaler
                                                                .linear(0.8))
                                                  ],
                                          ],
                                          const SizedBox(height: 8),
                                          Text(localizations.write_mode),
                                          const SizedBox(height: 8),
                                          ToggleButtonsWrapper(
                                              items: [
                                                localizations.normal,
                                                localizations.decline,
                                                localizations.deceive,
                                                localizations.shadow
                                              ],
                                              selectedValue: emulatorSettings!
                                                  .writeMode.value,
                                              onChange: (int index) =>
                                                  changeSetting(() => appState
                                                      .communicator!
                                                      .mf0NtagSetWriteMode(
                                                          MifareWriteMode
                                                              .values[index]))),
                                        ]),
                                    ],
                                  )),
                            ]),
                            if (selectedType == TagType.hidProx)
                              Column(children: [
                                const SizedBox(height: 20),
                                DropdownButton<int>(
                                  value:
                                      int.tryParse(hidTypeController.text) ?? 1,
                                  items: hidProxFormats.keys
                                      .map<DropdownMenuItem<int>>((int type) {
                                    return DropdownMenuItem<int>(
                                      value: type,
                                      child: Text(getNameForHIDProxType(type)),
                                    );
                                  }).toList(),
                                  onChanged: (int? newValue) {
                                    if (newValue != null) {
                                      setState(() {
                                        hidTypeController.text =
                                            newValue.toString();
                                      });
                                    }
                                  },
                                  isExpanded: true,
                                ),
                                const SizedBox(height: 20),
                                TextFormField(
                                  controller: facilityCodeController,
                                  decoration: InputDecoration(
                                      labelText: localizations.facility_code,
                                      hintText: localizations.enter_something(
                                          localizations.facility_code)),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly
                                  ],
                                  validator: (value) => validateIntRange(
                                      value, localizations,
                                      min: 0, max: 4294967295),
                                ),
                                const SizedBox(height: 20),
                                TextFormField(
                                  controller: issueLevelController,
                                  decoration: InputDecoration(
                                      labelText: localizations.issue_level,
                                      hintText: localizations.enter_something(
                                          localizations.issue_level)),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly
                                  ],
                                  validator: (value) => validateIntRange(
                                      value, localizations,
                                      min: 0, max: 255),
                                ),
                                const SizedBox(height: 20),
                                TextFormField(
                                  controller: oemController,
                                  decoration: InputDecoration(
                                      labelText: "OEM",
                                      hintText:
                                          localizations.enter_something('OEM')),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly
                                  ],
                                  validator: (value) => validateIntRange(
                                      value, localizations,
                                      min: 0, max: 65535),
                                ),
                              ])
                          ]));
                    }
                  })
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(localizations.cancel),
        ),
        TextButton(
          // Without its values loaded, the slot would be saved with empty ones
          onPressed: _busy || previousTagType != selectedType
              ? null
              : () async {
                  if (_formKey.currentState!.validate()) {
                    await saveAndClose();
                  }
                },
          child: Text(localizations.save),
        ),
      ],
    );
  }
}
