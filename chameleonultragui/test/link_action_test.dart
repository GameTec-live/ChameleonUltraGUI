import 'package:chameleonultragui/helpers/link_action.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final scheme in ['chameleonultra', 'cugui']) {
    group('$scheme://', () {
      LinkAction? parse(String rest) =>
          LinkAction.parse(Uri.parse('$scheme://$rest'));

      test('parses every read link', () {
        const forms = {
          'read/hf': (false, false),
          'read/hf/continuous': (false, true),
          'read/lf': (true, false),
          'read/lf/continuous': (true, true),
          'READ/hf': (false, false), // host in any case
        };
        for (final form in forms.entries) {
          final action = parse(form.key) as ReadLinkAction;
          expect(action.lowFrequency, form.value.$1, reason: form.key);
          expect(action.continuous, form.value.$2, reason: form.key);
        }
      });

      test('parses slots 1 to 8', () {
        for (var slot = 1; slot <= 8; slot++) {
          final action = parse('slots/activate?slot=$slot');
          expect((action as ActivateSlotLinkAction).slot, slot);
        }
        expect(
          (parse('SLOTS/activate?slot=3') as ActivateSlotLinkAction).slot,
          3,
        );
      });

      test('leaves page links and other hosts alone', () {
        for (final link in [
          'read',
          'slots',
          'READ',
          'read/',
          'slots?slot=1',
          'settings',
          'write/hf',
          'slot-manager/activate?slot=1',
          'plugin/run?id=x',
        ]) {
          expect(parse(link), isNull, reason: link);
        }
      });

      test('rejects malformed slot numbers', () {
        for (final query in [
          '', // missing
          '?slot=', // empty
          '?slot=0',
          '?slot=9',
          '?slot=-1',
          '?slot=256',
          '?slot=1.5',
          '?slot=0x1',
          '?slot=%2B1', // +1
          '?slot=+1', // a space, then 1
          '?slot=01',
          '?slot=1%0A',
          '?slot=one',
          '?slot=1&slot=1', // repeated
          '?slot=1&slot=2',
          '?SLOT=1',
        ]) {
          expect(
            () => parse('slots/activate$query'),
            throwsFormatException,
            reason: query,
          );
        }
      });

      test('rejects unknown verbs and extra path segments', () {
        for (final link in [
          'read/uhf',
          'read/HF',
          'read/continuous',
          'read/hf/once',
          'read/hf/continuous/now',
          'read/hf/',
          'read/lf/continuous/',
          'slots/enable?slot=1',
          'slots/Activate?slot=1',
          'slots/activate/now?slot=1',
          'slots/activate/?slot=1',
          'slots/1',
        ]) {
          expect(() => parse(link), throwsFormatException, reason: link);
        }
      });
    });
  }

  test('upper-case scheme and host', () {
    final action = LinkAction.parse(Uri.parse('CUGUI://Slots/activate?slot=8'));
    expect((action as ActivateSlotLinkAction).slot, 8);
  });
}
