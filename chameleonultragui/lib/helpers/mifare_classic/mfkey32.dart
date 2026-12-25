import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/recovery/recovery.dart';

/// Returned by the native mfkey32 solver when no key explains both nonces.
const _noKey = 0xFFFFFFFFFFFFFFFF;

/// Recovers every key used in [detections], which must share one UID, block and
/// key type. Emits after each [solve] call with the part of the group covered.
///
/// A pair alone has a 2^-16 chance of matching a wrong key: ~2^16 candidate
/// states are checked against 32 bits. A pair's key is therefore reported, but
/// its nonces are only skipped once a third one confirms the key (2^-32 each).
/// The other nonces are still solved, as a reader can try several keys.
Stream<({int? key, double progress})> recoverMfkey32Keys(
  List<DetectionResult> detections,
  Future<List<int>> Function(Mfkey32Dart mfkey) solve,
) async* {
  // Any candidate explains two identical nonces, so they yield a bogus key.
  final nonces = {
    for (final item in detections) (item.nt, item.nr, item.ar): item,
  }.values.toList();
  final pairs = nonces.length * (nonces.length - 1) / 2;
  final solved = <DetectionResult>{};
  var covered = 0;

  for (final (i, first) in nonces.indexed) {
    for (final second in nonces.skip(i + 1)) {
      covered++;
      if (solved.contains(first) || solved.contains(second)) continue;

      final [result] = await solve(
        Mfkey32Dart(
          uid: first.uid,
          nt0: first.nt,
          nt1: second.nt,
          nr0Enc: first.nr,
          ar0Enc: first.ar,
          nr1Enc: second.nr,
          ar1Enc: second.ar,
        ),
      );
      final key = result == _noKey ? null : result;
      if (key != null) {
        final explained = nonces
            .where(
              (item) =>
                  mfkey32Response(key, item.uid, item.nt, item.nr) == item.ar,
            )
            .toList();
        if (explained.length > 2) solved.addAll(explained);
      }
      yield (key: key, progress: covered / pairs);
    }
  }
}

/// The encrypted answer (ar) a reader using [key] gives to the tag nonce [nt]
/// after sending its own encrypted nonce [nrEnc].
int mfkey32Response(int key, int uid, int nt, int nrEnc) {
  final cipher = _Crypto1(key)
    ..word(uid ^ nt)
    ..word(nrEnc, encrypted: true);
  return cipher.word(0) ^ prngSuccessor(nt, 64);
}

/// Crypto1 as a plain 48-bit LFSR, with the next bit to shift out in bit 0.
class _Crypto1 {
  static const _feedback = 0xE882B0AD621;
  int _state = 0;

  _Crypto1(int key) {
    // Key bytes are loaded in order, least significant bit first.
    for (var i = 0; i < 48; i++) {
      _state |= (key >> (i ^ 7) & 1) << (47 - i);
    }
  }

  /// Shifts in 32 bits and returns the keystream produced meanwhile. Set
  /// [encrypted] if [input] has to be decrypted with that keystream first.
  int word(int input, {bool encrypted = false}) {
    var keystream = 0;
    for (var i = 0; i < 32; i++) {
      final position = i ^ 24;
      final bit = _filter();
      keystream |= bit << position;
      final next = _parity(_state & _feedback) ^
          (input >> position & 1) ^
          (encrypted ? bit : 0);
      _state = _state >> 1 | next << 47;
    }
    return keystream;
  }

  int _filter() {
    int nibble(int start) =>
        _state >> start & 1 |
        (_state >> start + 2 & 1) << 1 |
        (_state >> start + 4 & 1) << 2 |
        (_state >> start + 6 & 1) << 3;
    const a = 0xB48E, b = 0x9E98;
    final index = a >> nibble(9) & 1 |
        (b >> nibble(17) & 1) << 1 |
        (b >> nibble(25) & 1) << 2 |
        (a >> nibble(33) & 1) << 3 |
        (b >> nibble(41) & 1) << 4;
    return 0xEC57E80A >> index & 1;
  }

  static int _parity(int x) {
    for (var shift = 32; shift > 0; shift >>= 1) {
      x ^= x >> shift;
    }
    return x & 1;
  }
}
