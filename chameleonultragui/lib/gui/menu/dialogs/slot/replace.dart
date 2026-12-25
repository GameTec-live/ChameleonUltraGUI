import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';

/// Whether [card] may be loaded into [slot], which holds [types] and [names].
/// Asks the user only if that overwrites something, so if the slot already
/// holds a card of the same frequency.
Future<bool> confirmSlotReplace(
  BuildContext context, {
  required int slot,
  required SlotTypes types,
  required SlotNames names,
  required CardSave card,
}) async {
  final (type, name) = chameleonTagToFrequency(card.tag) == TagFrequency.hf
      ? (types.hf, names.hf)
      : (types.lf, names.lf);
  if (type == TagType.unknown) return true;

  final localizations = AppLocalizations.of(context)!;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(localizations.replace_slot_title),
      content: Text(
        localizations.replace_slot_message(
          card.name.isEmpty ? localizations.no_name : card.name,
          slotContentToString(name, type, localizations),
          slot + 1,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(localizations.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(localizations.replace),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
