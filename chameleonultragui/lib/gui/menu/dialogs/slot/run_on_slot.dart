import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/helpers/slot_dump.dart';
import 'package:chameleonultragui/main.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

/// Runs [action] with [slot] active, see [withActiveSlot]. Shows [content]
/// meanwhile in a dialog that can't be dismissed: starting anything else before
/// the previous slot is active again could read or write the wrong slot.
Future<T> runOnSlot<T>(
  BuildContext context,
  int slot,
  Future<T> Function(ChameleonCommunicator device) action, {
  Widget? content,
}) async {
  final device = context.read<ChameleonGUIState>().communicator!;
  final navigator = Navigator.of(context, rootNavigator: true);

  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        content:
            content ??
            Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(AppLocalizations.of(context)!.please_wait),
                ),
              ],
            ),
      ),
    ),
  );

  try {
    return await withActiveSlot(device, slot, () => action(device));
  } finally {
    navigator.pop();
  }
}
