import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:flutter/material.dart';

/// Marks the slot the device emulates, by icon and text as well as by colour.
class ActiveSlotLabel extends StatelessWidget {
  const ActiveSlotLabel({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.check_circle, color: color),
        const SizedBox(width: 5),
        Text(
          AppLocalizations.of(context)!.active_slot,
          style: TextStyle(color: color, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }
}
