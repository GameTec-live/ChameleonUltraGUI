/// An action requested by a deep link (`chameleonultra://` or `cugui://`):
///
/// - `cugui://read/hf` and `cugui://read/lf`: open the Read Card page and
///   start a single read
/// - `cugui://read/hf/continuous` and `cugui://read/lf/continuous`: open the
///   Read Card page and start the continuous scan
/// - `cugui://slots/activate?slot=N`: activate slot N (1 to 8, as the GUI
///   shows it)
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
        if (segments.length != 1 || segments[0] != 'activate') {
          throw const FormatException('Unknown slot link');
        }
        final slots = uri.queryParametersAll['slot'] ?? const [];
        if (slots.isEmpty) throw const FormatException('Missing slot number');
        if (slots.length > 1) {
          throw const FormatException('Several slot numbers');
        }
        // Strict on purpose: int.parse would also take "+1", "0x1" or " 1".
        if (!_slotPattern.hasMatch(slots.single)) {
          throw const FormatException('Slot number must be 1 to 8');
        }
        return ActivateSlotLinkAction(int.parse(slots.single));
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
