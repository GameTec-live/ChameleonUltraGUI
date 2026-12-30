import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/validators.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Decimal identity fields shared by FDX-B creation and editing.
class FdxbFields extends StatelessWidget {
  final TextEditingController countryCodeController;
  final TextEditingController nationalCodeController;

  const FdxbFields({
    super.key,
    required this.countryCodeController,
    required this.nationalCodeController,
  });

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    return Column(
      children: [
        for (final field in [
          (
            countryCodeController,
            localizations.country_code,
            FdxbCard.maxCountryCode,
          ),
          (
            nationalCodeController,
            localizations.national_code,
            FdxbCard.maxNationalCode,
          ),
        ]) ...[
          const SizedBox(height: 20),
          TextFormField(
            controller: field.$1,
            decoration: InputDecoration(labelText: field.$2),
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            validator: (value) =>
                validateIntRange(value, localizations, min: 0, max: field.$3),
          ),
        ],
      ],
    );
  }
}
