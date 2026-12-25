import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:chameleonultragui/main.dart';

/// Shows the 8 slots and switches the active one.
///
/// Sends nothing but the slot changes. The parent loads [slots] and
/// [activeSlot], and gives the widget a new key when it has reloaded them.
class SlotChanger extends StatefulWidget {
  /// Null while loading, empty if they could not be read
  final List<SlotTypes>? slots;
  final int activeSlot; // 0-7

  const SlotChanger({super.key, required this.slots, required this.activeSlot});

  @override
  SlotChangerState createState() => SlotChangerState();
}

class SlotChangerState extends State<SlotChanger> {
  // Shown right away on tap, while the device may still be catching up
  late int selectedSlot = widget.activeSlot;
  // Last slot the device is known to use
  late int _deviceSlot = widget.activeSlot;

  Future<void> _queue = Future.value();
  int _lastTap = 0;

  void selectSlot(int slot) {
    final appState = context.read<ChameleonGUIState>();
    final communicator = appState.communicator;
    if (slot < 0 || slot > 7 || communicator == null) return;

    final tap = ++_lastTap;
    setState(() => selectedSlot = slot);
    _queue = _queue.then(
      (_) => _activateSlot(appState, communicator, slot, tap),
    );
  }

  Future<void> _activateSlot(
    ChameleonGUIState appState,
    ChameleonCommunicator communicator,
    int slot,
    int tap,
  ) async {
    // Reconnected while waiting, the tap was meant for the previous connection
    if (appState.communicator != communicator) return;

    try {
      await communicator.activateSlot(slot);
      _deviceSlot = slot;
    } catch (e) {
      appState.log?.e(e);
      // A newer tap selects its own slot, so only the last one has to be undone
      if (tap != _lastTap) return;
      try {
        // The command may have worked even though its reply was lost
        _deviceSlot = await communicator.getActiveSlot();
      } catch (_) {}
      if (mounted && tap == _lastTap) {
        setState(() => selectedSlot = _deviceSlot);
      }
    }
  }

  Icon _slotIcon(int slot, SlotTypes types) => slot == selectedSlot
      ? const Icon(Icons.circle_outlined, color: Colors.red)
      : Icon(types.notMatch() ? Icons.circle : Icons.circle_outlined);

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    final slots = widget.slots;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: localizations.previous_slot,
          onPressed: slots == null ? null : () => selectSlot(selectedSlot - 1),
          icon: const Icon(Icons.arrow_back),
        ),
        if (slots == null)
          for (var i = 0; i < 8; i++) const Icon(Icons.circle_outlined)
        else if (slots.isEmpty)
          const Icon(Icons.warning)
        else
          for (final (i, types) in slots.indexed) _slotIcon(i, types),
        IconButton(
          tooltip: localizations.next_slot,
          onPressed: slots == null ? null : () => selectSlot(selectedSlot + 1),
          icon: const Icon(Icons.arrow_forward),
        ),
      ],
    );
  }
}
