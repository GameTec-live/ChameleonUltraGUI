import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/t55xx/keys.dart';
import 'package:chameleonultragui/helpers/t55xx/write/base.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';

/// Answers each command from a table of (status, data). A command that is not
/// in the table gets no reply.
class _FakeCommunicator extends ChameleonCommunicator {
  final Map<ChameleonCommand, (int, Uint8List)> replies;
  final List<(ChameleonCommand, Uint8List?)> sent = [];

  _FakeCommunicator(this.replies) : super(Logger(level: Level.off));

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    sent.add((cmd, data));
    final reply = replies[cmd];
    if (reply == null) {
      return null;
    }

    return ChameleonMessage(
      command: cmd.value,
      status: reply.$1,
      data: reply.$2,
    );
  }
}

// Synthetic frames. The first three are the fixtures of the upstream CLI's
// decoder: 26-bit, 42-bit, and a length the CLI does not know.
const standard26 = '00010101010101010101014fba92b901';
const standard35 = '00010101010101010102017c8029e632';
const standard42 = '00010101010101011c1389d5f2bcf101';
const standardOther = '0001010101010101010108010280e501';
// Not a real card: 16 bytes that lack the standard preamble.
const otherLayout = '0002030405060708090A0B0C0D0E0F10';

const ok = 0x68; // STATUS_SUCCESS
const tagOk = 0x40; // STATUS_LF_TAG_OK
const invalidCommand = 0x67; // STATUS_INVALID_CMD, firmware without the command

void main() {
  group('PyramidCard', () {
    test('decodes a standard frame like the CLI', () {
      const cases = [
        (standard26, 26, 123, 45678),
        (standard35, 35, 1000, 1337),
        (standard42, 42, 777, 2309737967),
        (standardOther, 30, null, 12345),
      ];

      for (final (raw, format, facility, number) in cases) {
        final card = PyramidCard.fromUID(raw);

        expect(card.isStandard, isTrue);
        expect(card.decoded, (
          formatLength: format,
          facilityCode: facility,
          cardNumber: number,
        ));
      }
    });

    test('shows the numbers of a standard frame', () {
      final card = PyramidCard.fromUID(standard26);

      expect(
        card.toViewableString(),
        '45678 (26-bit, FC: 123, ${card.toString()})',
      );
    });

    test('decodes nothing from a frame without the standard preamble', () {
      final card = PyramidCard.fromUID(otherLayout);

      expect(card.isStandard, isFalse);
      expect(card.toViewableString(), card.toString());
    });

    test('takes exactly 16 bytes', () {
      expect(PyramidCard.fromUID(standard26).uid, hasLength(16));
      expect(() => PyramidCard.fromBytes(Uint8List(15)), throwsFormatException);
      expect(() => PyramidCard.fromBytes(Uint8List(17)), throwsFormatException);
    });

    test('keeps its 16 bytes through a saved card', () {
      final card = PyramidCard.fromUID(otherLayout);
      final saved = CardSave(
        uid: card.toString(),
        name: 'Pyramid',
        tag: card.type,
      );

      final restored = CardSave.fromJson(saved.toJson());
      final decoded = getLFCardFromUID(restored.tag, restored.uid);

      expect(decoded, isA<PyramidCard>());
      expect(decoded.uid, card.uid);
    });
  });

  group('Pyramid tag type', () {
    test('is firmware type 202, low frequency, with a 16-byte frame', () {
      expect(TagType.pyramid.value, 202);
      expect(numberToChameleonTag(202), TagType.pyramid);
      expect(chameleonTagToFrequency(TagType.pyramid), TagFrequency.lf);
      expect(uidSizeForLfTag(TagType.pyramid), 16);
      expect(
        getTagTypesByFrequency(TagFrequency.lf),
        contains(TagType.pyramid),
      );
    });

    test('uses the command numbers of the firmware', () {
      expect(ChameleonCommand.scanPyramidTag.value, 3021);
      expect(ChameleonCommand.writePyramidToT5577.value, 3066);
      expect(ChameleonCommand.setPyramidEmulatorID.value, 5044);
      expect(ChameleonCommand.getPyramidEmulatorID.value, 5045);
    });
  });

  group('communicator', () {
    test('scans with command 3021 and keeps the frame', () async {
      final raw = hexToBytes(otherLayout);
      final communicator = _FakeCommunicator({
        ChameleonCommand.scanPyramidTag: (tagOk, raw),
      });

      final card = await communicator.readPyramid();

      expect(communicator.sent.single.$1.value, 3021);
      expect(card?.uid, raw);
      expect(card?.type, TagType.pyramid);
    });

    test('scan: no tag, older firmware or no reply is no match', () async {
      for (final status in [0x41, invalidCommand, 0x69]) {
        final communicator = _FakeCommunicator({
          ChameleonCommand.scanPyramidTag: (status, Uint8List(0)),
        });

        expect(await communicator.readPyramid(), isNull, reason: '$status');
      }

      expect(await _FakeCommunicator({}).readPyramid(), isNull);
    });

    test('stores the frame of the slot with command 5044', () async {
      final raw = hexToBytes(otherLayout);
      final communicator = _FakeCommunicator({
        ChameleonCommand.setPyramidEmulatorID: (ok, Uint8List(0)),
      });

      await communicator.setPyramidEmulatorID(raw);

      expect(communicator.sent.single.$1.value, 5044);
      expect(communicator.sent.single.$2, raw);
    });

    test('set: a frame of the wrong length is not sent', () async {
      final communicator = _FakeCommunicator({
        ChameleonCommand.setPyramidEmulatorID: (ok, Uint8List(0)),
      });

      await expectLater(
        communicator.setPyramidEmulatorID(Uint8List(15)),
        throwsArgumentError,
      );

      expect(communicator.sent, isEmpty);
    });

    test('set: a refused frame or no reply is an error', () async {
      for (final replies in [
        {ChameleonCommand.setPyramidEmulatorID: (invalidCommand, Uint8List(0))},
        <ChameleonCommand, (int, Uint8List)>{},
      ]) {
        await expectLater(
          _FakeCommunicator(replies)
              .setPyramidEmulatorID(hexToBytes(standard26)),
          throwsStateError,
        );
      }
    });

    test('reads the frame of the slot with command 5045', () async {
      final raw = hexToBytes(standard26);
      final communicator = _FakeCommunicator({
        ChameleonCommand.getPyramidEmulatorID: (ok, raw),
      });

      final card = await communicator.getPyramidEmulatorID();

      expect(communicator.sent.single.$1.value, 5045);
      expect(card.uid, raw);
    });

    test(
      'get: a refused read, no reply or a short frame is an error',
      () async {
        for (final replies in [
          {
            ChameleonCommand.getPyramidEmulatorID: (
              invalidCommand,
              Uint8List(0),
            ),
          },
          <ChameleonCommand, (int, Uint8List)>{},
          {ChameleonCommand.getPyramidEmulatorID: (ok, Uint8List(15))},
        ]) {
          await expectLater(
            _FakeCommunicator(replies).getPyramidEmulatorID(),
            throwsA(anyOf(isStateError, isFormatException)),
          );
        }
      },
    );

    test('writes to T55xx with command 3066 and the key fields', () async {
      final raw = hexToBytes(standard26);
      final newKey = hexToBytes('11223344');
      final currentKey = hexToBytes('55667788');

      // The flags byte only follows on firmware that understands it.
      for (final (setPassword, flags) in [
        (null, <int>[]),
        (false, [t55xxWriteFlagNoPassword]),
        (true, [t55xxWriteFlagSetPassword]),
      ]) {
        final communicator = _FakeCommunicator({
          ChameleonCommand.writePyramidToT5577: (tagOk, Uint8List(0)),
        });

        await communicator.writePyramidToT55XX(raw, newKey, [
          currentKey,
          Uint8List(4),
        ], setPassword: setPassword);

        final (command, data) = communicator.sent.single;

        expect(command.value, 3066);
        expect(
          data,
          Uint8List.fromList([
            ...raw,
            ...newKey,
            ...currentKey,
            0,
            0,
            0,
            0,
            ...flags,
          ]),
        );
      }
    });

    test('write: a refused write or no reply is an error', () async {
      for (final replies in [
        {ChameleonCommand.writePyramidToT5577: (invalidCommand, Uint8List(0))},
        <ChameleonCommand, (int, Uint8List)>{},
      ]) {
        await expectLater(
          _FakeCommunicator(replies).writePyramidToT55XX(
            hexToBytes(standard26),
            Uint8List(4),
            [Uint8List(4)],
          ),
          throwsStateError,
        );
      }
    });
  });

  group('T55xx write', () {
    CardSave savedCard() => CardSave(
      uid: PyramidCard.fromUID(standard26).toString(),
      name: 'Pyramid',
      tag: TagType.pyramid,
    );

    BaseT55XXCardHelper helper(
      Map<ChameleonCommand, (int, Uint8List)> replies,
    ) {
      return BaseT55XXCardHelper(_FakeCommunicator(replies))
        ..newKey = '11223344'
        ..currentKey = '00000000';
    }

    test('succeeds when the read-back answers the same frame', () async {
      final write = helper({
        ChameleonCommand.writePyramidToT5577: (tagOk, Uint8List(0)),
        ChameleonCommand.scanPyramidTag: (tagOk, hexToBytes(standard26)),
      });

      expect(await write.writeData(savedCard(), (_) {}), isTrue);
    });

    test('compares the read-back whatever the case and spacing', () async {
      // Imported cards and plugins may give the hex without spaces.
      for (final uid in [standard26, standard26.toUpperCase()]) {
        final write = helper({
          ChameleonCommand.writePyramidToT5577: (tagOk, Uint8List(0)),
          ChameleonCommand.scanPyramidTag: (tagOk, hexToBytes(standard26)),
        });
        final card = CardSave(uid: uid, name: 'Pyramid', tag: TagType.pyramid);

        expect(await write.writeData(card, (_) {}), isTrue, reason: uid);
      }
    });

    test('fails when the read-back answers another frame', () async {
      final write = helper({
        ChameleonCommand.writePyramidToT5577: (tagOk, Uint8List(0)),
        ChameleonCommand.scanPyramidTag: (tagOk, hexToBytes(otherLayout)),
      });

      expect(await write.writeData(savedCard(), (_) {}), isFalse);
    });

    test('is not failed by a read-back that decodes nothing', () async {
      final write = helper({
        ChameleonCommand.writePyramidToT5577: (tagOk, Uint8List(0)),
        ChameleonCommand.scanPyramidTag: (0x41, Uint8List(0)),
      });

      expect(await write.writeData(savedCard(), (_) {}), isTrue);
    });

    test('fails when the firmware refuses the write', () async {
      final write = helper({
        ChameleonCommand.writePyramidToT5577: (invalidCommand, Uint8List(0)),
      });

      await expectLater(write.writeData(savedCard(), (_) {}), throwsStateError);
    });
  });
}
