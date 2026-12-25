import 'dart:typed_data';

import 'package:chameleonultragui/gui/component/error_page.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/edit.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/export.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/run_on_slot.dart';
import 'package:chameleonultragui/gui/menu/pages/dump_editor.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/helpers/mifare_ultralight/general.dart';
import 'package:chameleonultragui/helpers/slot_dump.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/gui/menu/dialogs/confirm_delete.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class SlotSettings extends StatefulWidget {
  final int slot;
  final dynamic refresh;

  const SlotSettings({super.key, required this.slot, required this.refresh});

  @override
  SlotSettingsState createState() => SlotSettingsState();
}

class SlotSettingsState extends State<SlotSettings> {
  EnabledSlotInfo enabledSlot = EnabledSlotInfo();
  SlotTypes slotTypes = SlotTypes();
  SlotNames names = SlotNames();
  TagFrequency exportFrequency = TagFrequency.hf;

  @override
  void initState() {
    super.initState();
  }

  Future<void> fetchInfo() async {
    var appState = context.read<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;

    try {
      String name = (await appState.communicator!
              .getSlotTagName(widget.slot, TagFrequency.hf))
          .trim();
      if (name.isEmpty) {
        names.hf = localizations.empty;
      } else {
        names.hf = name;
      }
    } catch (_) {}

    try {
      String name = (await appState.communicator!
              .getSlotTagName(widget.slot, TagFrequency.lf))
          .trim();
      if (name.isEmpty) {
        names.lf = localizations.empty;
      } else {
        names.lf = name;
      }
    } catch (_) {}

    enabledSlot = (await appState.communicator!.getEnabledSlots())[widget.slot];
    slotTypes = (await appState.communicator!.getSlotTagTypes())[widget.slot];

    if (mounted) setState(() {});
  }

  void updateSlot(String name, TagFrequency frequency, TagType type) {
    if (frequency == TagFrequency.hf) {
      names.hf = name;
      slotTypes.hf = type;
    } else if (frequency == TagFrequency.lf) {
      names.lf = name;
      slotTypes.lf = type;
    }

    widget.refresh();

    setState(() {});
  }

  Future<void> editSlot(TagFrequency frequency) async {
    var isHf = frequency == TagFrequency.hf;
    await showDialog<String>(
        context: context,
        builder: (BuildContext context) => SlotEditMenu(
            name: isHf ? names.hf : names.lf,
            isEnabled: isHf ? enabledSlot.hf : enabledSlot.lf,
            slotType: isHf ? slotTypes.hf : slotTypes.lf,
            frequency: frequency,
            slot: widget.slot,
            update: updateSlot));

    // The edit dialog leaves this slot active. Going back to the previous one
    // here isn't safe: a save goes on when its dialog is dismissed, and would
    // then write to the wrong slot.
    widget.refresh();
  }

  Future<void> setEnabled(TagFrequency frequency, bool value) async {
    var isHf = frequency == TagFrequency.hf;
    var device = context.read<ChameleonGUIState>().communicator!;

    if (value || (isHf ? enabledSlot.lf : enabledSlot.hf)) {
      await device.enableSlot(widget.slot, frequency, value);
    } else {
      // Disabling a whole slot makes the firmware activate the next enabled
      // one, even if this slot wasn't active
      await runOnSlot(context, widget.slot,
          (device) => device.enableSlot(widget.slot, frequency, value));
    }

    if (mounted) {
      setState(() {
        if (isHf) {
          enabledSlot.hf = value;
        } else {
          enabledSlot.lf = value;
        }
      });
    }
    widget.refresh();
  }

  Future<void> openHfDumpEditor() async {
    var appState = context.read<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;
    var scaffoldMessenger = ScaffoldMessenger.of(context);

    void showError(Object e) {
      scaffoldMessenger.showSnackBar(SnackBar(
        content: Text("${localizations.error}: $e"),
        action: SnackBarAction(label: localizations.close, onPressed: () {}),
      ));
    }

    CardSave card;
    try {
      card = await runOnSlot(context, widget.slot,
          (device) => readHfDumpFromSlot(device, names.hf, slotTypes.hf));
    } catch (e) {
      appState.log!.e("Failed to read slot dump: $e");
      showError(e);
      return;
    }

    if (!mounted) {
      return;
    }

    List<Uint8List>? editedDump;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (BuildContext context) => DumpEditor(
          cardSave: card,
          onSave: (dumpData) {
            editedDump = dumpData;
          },
        ),
      ),
    );

    if (editedDump == null || !mounted) {
      return;
    }

    ValueNotifier<double> progress = ValueNotifier<double>(0);
    try {
      await runOnSlot(
        context,
        widget.slot,
        (device) => writeHfDumpToSlot(
            device, widget.slot, slotTypes.hf, editedDump!,
            onProgress: (p) => progress.value = p / 100),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(localizations.uploading_dump),
            const SizedBox(height: 16),
            ValueListenableBuilder<double>(
              valueListenable: progress,
              builder: (context, value, _) =>
                  LinearProgressIndicator(value: value),
            ),
          ],
        ),
      );
    } catch (e) {
      appState.log!.e("Failed to write slot dump: $e");
      showError(e);
    } finally {
      progress.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    var appState = context.watch<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;

    return FutureBuilder(
        future: (names.hf.isNotEmpty) ? Future.value(null) : fetchInfo(),
        builder: (BuildContext context, AsyncSnapshot<void> snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              names.hf.isEmpty) {
            return AlertDialog(
                title: Text(localizations.slot_settings),
                content: const SingleChildScrollView(
                    child: Column(children: [CircularProgressIndicator()])));
          } else if (snapshot.hasError) {
            appState.connector!.performDisconnect();
            return AlertDialog(
                title: Text(localizations.slot_settings),
                content: ErrorPage(errorMessage: snapshot.error.toString()));
          } else {
            return AlertDialog(
                title: Row(
                  children: [
                    Text(localizations.slot_settings),
                    const Spacer(
                      flex: 1,
                    ),
                    IconButton(
                      tooltip: localizations.export_slot_data,
                      onPressed: (slotTypes.notMatch())
                          ? () {
                              showDialog<String>(
                                  context: context,
                                  builder: (BuildContext context) =>
                                      SlotExportMenu(
                                          slot: widget.slot,
                                          names: names,
                                          enabledSlotInfo: enabledSlot,
                                          slotTypes: slotTypes));
                            }
                          : null,
                      icon: const Icon(Icons.download),
                    ),
                  ],
                ),
                content: SingleChildScrollView(
                    child: Column(children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('${localizations.hf}:'),
                          const Spacer(),
                          IconButton(
                            tooltip: localizations.edit_slot_data,
                            onPressed: () => editSlot(TagFrequency.hf),
                            icon: const Icon(Icons.edit),
                          ),
                          IconButton(
                            tooltip: localizations.dump_editor,
                            onPressed: (isMifareClassic(slotTypes.hf) ||
                                    isMifareUltralight(slotTypes.hf))
                                ? openHfDumpEditor
                                : null,
                            icon: const Icon(Icons.edit_document),
                          ),
                          IconButton(
                            tooltip: localizations.delete,
                            onPressed: () async {
                              if (appState.sharedPreferencesProvider
                                      .getConfirmDelete() ==
                                  true) {
                                var confirm = await showDialog(
                                  context: context,
                                  builder: (BuildContext context) {
                                    return ConfirmDeletionMenu(
                                        thingBeingDeleted: names.hf);
                                  },
                                );

                                if (confirm != true) {
                                  return;
                                }
                              }
                              await appState.communicator!
                                  .deleteSlotInfo(widget.slot, TagFrequency.hf);
                              await appState.communicator!.setSlotTagName(
                                  widget.slot,
                                  localizations.empty,
                                  TagFrequency.hf);
                              await appState.communicator!.saveSlotData();

                              setState(() {
                                names.hf = localizations.empty;
                                slotTypes.hf = TagType.unknown;
                              });

                              widget.refresh();
                            },
                            icon: const Icon(Icons.clear_rounded),
                          ),
                          Switch(
                            value: enabledSlot.hf,
                            onChanged: (bool value) =>
                                setEnabled(TagFrequency.hf, value),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: null,
                          child: Text(
                            names.hf,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text('${localizations.lf}:'),
                          const Spacer(),
                          IconButton(
                            tooltip: localizations.edit_slot_data,
                            onPressed: () => editSlot(TagFrequency.lf),
                            icon: const Icon(Icons.edit),
                          ),
                          IconButton(
                            tooltip: localizations.delete,
                            onPressed: () async {
                              if (appState.sharedPreferencesProvider
                                      .getConfirmDelete() ==
                                  true) {
                                var confirm = await showDialog(
                                  context: context,
                                  builder: (BuildContext context) {
                                    return ConfirmDeletionMenu(
                                        thingBeingDeleted: names.lf);
                                  },
                                );

                                if (confirm != true) {
                                  return;
                                }
                              }
                              await appState.communicator!
                                  .deleteSlotInfo(widget.slot, TagFrequency.lf);
                              await appState.communicator!.setSlotTagName(
                                  widget.slot,
                                  localizations.empty,
                                  TagFrequency.lf);
                              await appState.communicator!.saveSlotData();

                              setState(() {
                                names.lf = localizations.empty;
                                slotTypes.lf = TagType.unknown;
                              });

                              widget.refresh();
                            },
                            icon: const Icon(Icons.clear_rounded),
                          ),
                          Switch(
                            value: enabledSlot.lf,
                            onChanged: (bool value) =>
                                setEnabled(TagFrequency.lf, value),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: null,
                          child: Text(
                            names.lf,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ])));
          }
        });
  }
}
