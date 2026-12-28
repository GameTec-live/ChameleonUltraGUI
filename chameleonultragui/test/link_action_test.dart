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

      test('parses next and previous', () {
        expect((parse('slots/next') as StepSlotLinkAction).step, 1);
        expect((parse('slots/previous') as StepSlotLinkAction).step, -1);
        expect((parse('slots/prev') as StepSlotLinkAction).step, -1);
        expect((parse('SLOTS/next') as StepSlotLinkAction).step, 1);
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
          'slots/NEXT',
          'slots/next/now',
          'slots/next/',
          'slots/step',
        ]) {
          expect(() => parse(link), throwsFormatException, reason: link);
        }
      });
    });
  }

  group('nextEnabledSlot', () {
    List<bool> enabled(String pattern) => [
          for (final c in pattern.split('')) c == '1',
        ];

    test('steps forward and wraps past slot 8', () {
      final all = enabled('11111111');
      expect(nextEnabledSlot(active: 0, enabled: all, step: 1), 1);
      expect(nextEnabledSlot(active: 6, enabled: all, step: 1), 7);
      expect(nextEnabledSlot(active: 7, enabled: all, step: 1), 0);
    });

    test('steps back and wraps past slot 1', () {
      final all = enabled('11111111');
      expect(nextEnabledSlot(active: 3, enabled: all, step: -1), 2);
      expect(nextEnabledSlot(active: 0, enabled: all, step: -1), 7);
    });

    test('skips disabled slots in both directions', () {
      // Slots 2 and 3 are disabled.
      final slots = enabled('10011111');
      expect(nextEnabledSlot(active: 0, enabled: slots, step: 1), 3);
      expect(nextEnabledSlot(active: 3, enabled: slots, step: -1), 0);
    });

    test('never returns the active slot', () {
      final only = enabled('10000000');
      expect(nextEnabledSlot(active: 0, enabled: only, step: 1), isNull);
      expect(nextEnabledSlot(active: 0, enabled: only, step: -1), isNull);
    });

    test('nothing enabled gives nothing', () {
      expect(
        nextEnabledSlot(active: 2, enabled: enabled('00000000'), step: 1),
        isNull,
      );
    });

    test('rejects a bad direction, slot or list', () {
      final all = enabled('11111111');
      expect(nextEnabledSlot(active: 0, enabled: all, step: 2), isNull);
      expect(nextEnabledSlot(active: 0, enabled: all, step: 0), isNull);
      expect(nextEnabledSlot(active: 8, enabled: all, step: 1), isNull);
      expect(nextEnabledSlot(active: -1, enabled: all, step: 1), isNull);
      expect(nextEnabledSlot(active: 0, enabled: [true, true], step: 1), isNull);
    });
  });

  test('upper-case scheme and host', () {
    final action = LinkAction.parse(Uri.parse('CUGUI://Slots/activate?slot=8'));
    expect((action as ActivateSlotLinkAction).slot, 8);
  });
}
