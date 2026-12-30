import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/validators.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Decimal fields for 26-bit Indala cards, kept in step with the raw frame in
/// [uidController]. They stay empty for frames in other formats.
class IndalaFields extends StatefulWidget {
  final TextEditingController uidController;

  const IndalaFields({super.key, required this.uidController});

  @override
  State<IndalaFields> createState() => _IndalaFieldsState();
}

class _IndalaFieldsState extends State<IndalaFields> {
  final facilityCodeController = TextEditingController();
  final cardNumberController = TextEditingController();

  /// The last 26-bit frame that didn't come from these fields. A real card's
  /// parity and checksum can differ from the encoder's, so this frame is put
  /// back when the fields return to its values.
  IndalaCard? originalCard;

  /// The UID these fields already match. The controller also notifies when only
  /// the cursor moves, which must not replace [originalCard].
  String? syncedUid;

  IndalaCard? get currentCard {
    final hex = widget.uidController.text.replaceAll(' ', '');
    if (!RegExp(r'^[0-9A-Fa-f]{16}$').hasMatch(hex)) {
      return null;
    }
    final card = IndalaCard.fromUID(hex);
    return card.is26Bit ? card : null;
  }

  @override
  void initState() {
    super.initState();
    readUid();
    widget.uidController.addListener(readUid);
  }

  @override
  void dispose() {
    widget.uidController.removeListener(readUid);
    facilityCodeController.dispose();
    cardNumberController.dispose();
    super.dispose();
  }

  void readUid() {
    if (widget.uidController.text == syncedUid) {
      return;
    }
    syncedUid = widget.uidController.text;
    originalCard = currentCard;
    facilityCodeController.text = originalCard?.facilityCode.toString() ?? '';
    cardNumberController.text = originalCard?.cardNumber.toString() ?? '';
  }

  void writeUid() {
    final facilityCode = int.tryParse(facilityCodeController.text);
    final cardNumber = int.tryParse(cardNumberController.text);
    if (facilityCode == null ||
        cardNumber == null ||
        facilityCode > 255 ||
        cardNumber > 65535) {
      return;
    }
    final original = originalCard;
    final card = original != null &&
            original.facilityCode == facilityCode &&
            original.cardNumber == cardNumber
        ? original
        : IndalaCard.fromFields(
            facilityCode: facilityCode, cardNumber: cardNumber);
    syncedUid = card.toString();
    widget.uidController.text = card.toString();
  }

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    return Column(children: [
      for (final field in [
        (facilityCodeController, localizations.facility_code, 255),
        (cardNumberController, localizations.card_number, 65535),
      ]) ...[
        const SizedBox(height: 20),
        TextFormField(
          controller: field.$1,
          decoration: InputDecoration(labelText: field.$2),
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (_) => writeUid(),
          // Both may be empty only when the frame isn't a 26-bit one
          validator: (value) => validateIntRange(value, localizations,
              min: 0,
              max: field.$3,
              required: currentCard != null ||
                  facilityCodeController.text.isNotEmpty ||
                  cardNumberController.text.isNotEmpty),
        ),
      ],
    ]);
  }
}
