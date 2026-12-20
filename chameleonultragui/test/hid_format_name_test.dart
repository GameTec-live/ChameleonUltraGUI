import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a HID Prox format number missing from the list shows as a number', () {
    expect(getNameForHIDProxType(1), 'HID H10301 26-bit');
    expect(getNameForHIDProxType(99), 'Format 99');
  });

  test('format 0 shows as Generic HID Prox', () {
    expect(getNameForHIDProxType(0), 'Generic HID Prox');
    final card = HIDCard.fromUID('00 00 00 00 00 00 00 00 00 00 00 00 00');
    expect(card.toViewableString(), contains('Generic HID Prox'));
    expect(hidProxFormats.containsKey(0), isFalse);
  });

  test('a saved HID Prox card with an unlisted format can be shown', () {
    final card = HIDCard.fromUID('63 00 00 00 00 00 00 00 00 00 00 00 00');
    expect(card.toViewableString(), contains('Format 99'));
  });
}
