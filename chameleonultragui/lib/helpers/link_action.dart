/// An action requested by a deep link (`chameleonultra://` or `cugui://`):
///
/// - `cugui://read/hf` and `cugui://read/lf`: open the Read Card page and
///   start a single read
/// - `cugui://read/hf/continuous` and `cugui://read/lf/continuous`: open the
///   Read Card page and start the continuous scan
/// - `cugui://slots/activate?slot=N`: activate slot N (1 to 8, as the GUI
///   shows it)
/// - `cugui://slots/next` and `cugui://slots/previous` (`prev`): activate the
///   next or previous enabled slot, wrapping around the eight slots
///
/// `cugui://read` and `cugui://slots` without a path are plain page links.
sealed class LinkAction {
  const LinkAction();

  static final _slotPattern = RegExp(r'^[1-8]$');

  /// Returns null when [uri] is not an action link.
  /// Throws [FormatException] when it is one but is malformed.
  /// The caller has already checked the scheme.
  static LinkAction? parse(Uri uri) {
    final segments = uri.pathSegments;
    switch (uri.host.toLowerCase()) {
      case 'read':
        if (segments.isEmpty) return null;
        if (segments.length > 2 ||
            (segments.length == 2 && segments[1] != 'continuous')) {
          throw const FormatException('Unknown read link');
        }
        final lowFrequency = switch (segments[0]) {
          'hf' => false,
          'lf' => true,
          _ => throw const FormatException('Unknown read link'),
        };
        return ReadLinkAction(
          lowFrequency: lowFrequency,
          continuous: segments.length == 2,
        );
      case 'slots':
        if (segments.isEmpty) return null;
        if (segments.length != 1) {
          throw const FormatException('Unknown slot link');
        }
        switch (segments[0]) {
          case 'next':
            return const StepSlotLinkAction(1);
          case 'previous' || 'prev':
            return const StepSlotLinkAction(-1);
          case 'activate':
            final slots = uri.queryParametersAll['slot'] ?? const [];
            if (slots.isEmpty) {
              throw const FormatException('Missing slot number');
            }
            if (slots.length > 1) {
              throw const FormatException('Several slot numbers');
            }
            // Strict on purpose: int.parse would also take "+1", "0x1" or " 1".
            if (!_slotPattern.hasMatch(slots.single)) {
              throw const FormatException('Slot number must be 1 to 8');
            }
            return ActivateSlotLinkAction(int.parse(slots.single));
          default:
            throw const FormatException('Unknown slot link');
        }
      default:
        return null;
    }
  }
}

/// Start a read on the Read Card page, like its Read and Continuous scan
/// buttons.
class ReadLinkAction extends LinkAction {
  final bool lowFrequency;
  final bool continuous;

  const ReadLinkAction({required this.lowFrequency, required this.continuous});
}

/// Activate [slot], numbered 1 to 8 as the GUI shows it. The device counts
/// from 0, so it takes `slot - 1`.
class ActivateSlotLinkAction extends LinkAction {
  final int slot;

  const ActivateSlotLinkAction(this.slot);
}

/// Activate the next ([step] 1) or previous ([step] -1) enabled slot.
class StepSlotLinkAction extends LinkAction {
  /// 1 for `next`, -1 for `previous`.
  final int step;

  const StepSlotLinkAction(this.step);
}

/// The first enabled slot after [active] in the direction of [step], wrapping
/// around all eight slots: next from slot 8 is slot 1, previous from slot 1 is
/// slot 8. Null when no other slot is enabled; the link then sends nothing,
/// because activating the current slot again restarts emulation.
///
/// [active] and the result count from 0 like the device, while the links and
/// the GUI count from 1. [enabled] is `EnabledSlotInfo.any()` per slot.
int? nextEnabledSlot({
  required int active,
  required List<bool> enabled,
  required int step,
}) {
  if (enabled.length != 8 || active < 0 || active > 7) return null;
  if (step != 1 && step != -1) return null;
  for (var distance = 1; distance < 8; distance++) {
    final slot = (active + step * distance) % 8;
    if (enabled[slot]) return slot;
  }
  return null;
}
