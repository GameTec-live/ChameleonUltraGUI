import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/active_slot_label.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/replace.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/slot_dump.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Lets the user choose a slot of the connected device and loads [card] into
/// it. Closes with true once that has succeeded or failed.
class LoadToSlotMenu extends StatefulWidget {
  final CardSave card;

  const LoadToSlotMenu({super.key, required this.card});

  @override
  State<LoadToSlotMenu> createState() => _LoadToSlotMenuState();
}

class _LoadToSlotMenuState extends State<LoadToSlotMenu> {
  late final ChameleonCommunicator device;
  late final Future<
    ({List<SlotTypes> types, List<SlotNames> names, int active})
  >
  slots;

  /// Upload progress from 0 to 100, or null while choosing a slot.
  int? progress;

  @override
  void initState() {
    super.initState();
    device = context.read<ChameleonGUIState>().communicator!;
    slots = readSlots();
  }

  Future<({List<SlotTypes> types, List<SlotNames> names, int active})>
  readSlots() async => (
    types: await device.getSlotTagTypes(),
    names: await device.getSlotTagNames(),
    active: await device.getActiveSlot(),
  );

  Future<void> load(int slot, SlotTypes types, SlotNames names) async {
    final card = widget.card;
    final localizations = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final log = context.read<ChameleonGUIState>().log;

    if (!await confirmSlotReplace(
          context,
          slot: slot,
          types: types,
          names: names,
          card: card,
        ) ||
        !mounted) {
      return;
    }
    setState(() => progress = 0);

    String message;
    try {
      await loadCardToSlot(
        device,
        slot,
        card,
        fallbackName: localizations.no_name,
        onProgress: (value) {
          if (mounted) setState(() => progress = value);
        },
      );
      message = localizations.card_loaded_to_slot(
        card.name.isEmpty ? localizations.no_name : card.name,
        slot + 1,
      );
    } catch (e) {
      log?.e("Failed to load card to slot: $e");
      message = "${localizations.error}: $e";
    }

    messenger.showSnackBar(SnackBar(content: Text(message)));
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    final progress = this.progress;

    return PopScope(
      // Nothing else may use the active slot during the upload
      canPop: progress == null,
      child: AlertDialog(
        title: Text(localizations.load_to_slot),
        content: progress != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(localizations.uploading_dump),
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: progress / 100),
                ],
              )
            : FutureBuilder(
                future: slots,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Text("${localizations.error}: ${snapshot.error}");
                  }
                  final data = snapshot.data;
                  if (data == null) {
                    return const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [CircularProgressIndicator()],
                    );
                  }

                  String content(String name, TagType type) =>
                      type == TagType.unknown
                      ? localizations.empty
                      : slotContentToString(name, type, localizations);

                  return SingleChildScrollView(
                    child: Column(
                      children: [
                        for (final (i, types) in data.types.indexed)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text("${localizations.slot} ${i + 1}"),
                                if (i == data.active) const ActiveSlotLabel(),
                              ],
                            ),
                            subtitle: Text(
                              "${localizations.hf}: ${content(data.names[i].hf, types.hf)}\n"
                              "${localizations.lf}: ${content(data.names[i].lf, types.lf)}",
                            ),
                            onTap: () => load(i, types, data.names[i]),
                          ),
                      ],
                    ),
                  );
                },
              ),
        actions: [
          TextButton(
            onPressed: progress == null ? () => Navigator.pop(context) : null,
            child: Text(localizations.cancel),
          ),
        ],
      ),
    );
  }
}
