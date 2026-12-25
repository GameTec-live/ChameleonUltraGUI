import 'dart:typed_data';

import 'package:chameleonultragui/helpers/hf_sniff.dart';
import 'package:flutter_test/flutter_test.dart';

HfSniffFrame _frame(
  List<int> bytes, {
  required HfSniffDirection direction,
  int? bitLength,
  int? rawBitLength,
}) {
  final effectiveBitLength = bitLength ?? bytes.length * 8;
  final effectiveRawBitLength =
      rawBitLength ??
      (effectiveBitLength < 8 ? effectiveBitLength : bytes.length * 9);
  return HfSniffFrame(
    rawBitLength: effectiveRawBitLength,
    bitLength: effectiveBitLength,
    data: Uint8List.fromList(bytes),
    parityBits: Uint8List(0),
    direction: direction,
  );
}

HfSniffFrame _r2c(List<int> bytes, {int? bitLength, int? rawBitLength}) =>
    _frame(
      bytes,
      direction: HfSniffDirection.readerToCard,
      bitLength: bitLength,
      rawBitLength: rawBitLength,
    );

HfSniffFrame _c2r(List<int> bytes, {int? bitLength, int? rawBitLength}) =>
    _frame(
      bytes,
      direction: HfSniffDirection.cardToReader,
      bitLength: bitLength,
      rawBitLength: rawBitLength,
    );

void main() {
  test('MIFARE Classic AUTH through AT marks subsequent frames encrypted', () {
    final frames = <HfSniffFrame>[
      _r2c([0x52], bitLength: 7, rawBitLength: 7), // WUPA
      _c2r([0x04, 0x00]), // ATQA
      _r2c([0x93, 0x20]), // ANTICOLL CL1
      _c2r([0x11, 0x22, 0x33, 0x44, 0x44]), // UID + BCC
      _r2c([0x93, 0x70, 0x11, 0x22, 0x33, 0x44, 0x44, 0xAA, 0xBB]), // SELECT
      _c2r([0x08, 0xB6, 0xDD]), // 3-byte SAK with CRC (Proxmark style)
      _r2c([0x60, 0x04, 0xD1, 0x3D]), // AUTH(1) KeyA block 4
      _c2r([0x17, 0xB1, 0xF8, 0x4E]), // NT
      _r2c([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04]), // NR || AR
      _c2r([0xAA, 0xBB, 0xCC, 0xDD]), // AT
      _r2c([0x7A, 0x91, 0x22, 0x33]), // Encrypted READ command
      _r2c([0x50, 0x00, 0x57, 0xCD]), // HALT + CRC
      _r2c([0x26], bitLength: 7, rawBitLength: 7), // Next REQA
    ];

    final annotated = annotateHf14aSniffFrames(frames);

    expect(annotated[0].label, 'WUPA');
    expect(annotated[1].label, contains('ATQA'));
    expect(annotated[5].label, contains('[MIFARE Classic 1K]'));
    expect(annotated[5].label, contains('(+CRC)'));
    expect(annotated[6].label, contains('[MIFARE Classic 1K]'));
    expect(annotated[6].label, contains('AUTH(1) KeyA block=0x04 (4)'));
    expect(annotated[7].label, contains('Card Response (NT): NT=17B1F84E'));
    expect(
      annotated[8].label,
      contains('Reader Response (NR||AR): NR=DEADBEEF  AR=01020304'),
    );
    expect(annotated[9].label, contains('Card Response (AT): AT=AABBCCDD'));
    expect(
      annotated[10].label,
      '[MIFARE Classic 1K] MIFARE Classic Encrypted (0x7a)',
    );
    expect(annotated[11].label, contains('HALT (50 00 + CRC=57CD)'));
    expect(annotated[12].label, 'REQA');
  });

  test('MIFARE Classic unauthenticated READ and 4-bit NAK avoid UL labels', () {
    final frames = <HfSniffFrame>[
      _r2c([0x52], bitLength: 7, rawBitLength: 7),
      _c2r([0x04, 0x00]),
      _r2c([0x93, 0x70, 0x11, 0x22, 0x33, 0x44, 0x44, 0xAA, 0xBB]),
      _c2r([0x08, 0xB6, 0xDD]),
      _r2c([0x30, 0x00, 0x02, 0xA8]),
      _c2r([0x00], bitLength: 4, rawBitLength: 4),
    ];

    final annotated = annotateHf14aSniffFrames(frames);

    expect(annotated[4].label, '[MIFARE Classic 1K] READ  block=0');
    expect(
      annotated[5].label,
      '[MIFARE Classic 1K] NAK/4bit response code=0x0',
    );
  });

  test(
    'Ultralight READ response strips trailing CRC before decoding pages',
    () {
      final frames = <HfSniffFrame>[
        _r2c([0x26], bitLength: 7, rawBitLength: 7),
        _c2r([0x44, 0x00]),
        _r2c([0x93, 0x70, 0x88, 0x04, 0x11, 0x22, 0x00, 0xAA, 0xBB]),
        _c2r([0x04, 0xDA, 0x17]),
        _r2c([0x95, 0x70, 0x33, 0x44, 0x55, 0x66, 0x00, 0xCC, 0xDD]),
        _c2r([0x00, 0xFE, 0x51]),
        _r2c([0x30, 0x04, 0x26, 0xEE]), // READ page 4 + CRC
        _c2r([
          // 16 bytes of ASCII user data ("Hello World!1234") + 2-byte CRC
          0x48, 0x65, 0x6C, 0x6C,
          0x6F, 0x20, 0x57, 0x6F,
          0x72, 0x6C, 0x64, 0x21,
          0x31, 0x32, 0x33, 0x34,
          0xAA, 0xBB,
        ]),
      ];

      final annotated = annotateHf14aSniffFrames(frames);
      final responseLabel = annotated.last.label;

      expect(responseLabel, contains('[MIFARE Ultralight (family)]'));
      expect(responseLabel, contains('UL READ RESP pages=4-7'));
      expect(responseLabel, contains('crc=AABB'));
      expect(responseLabel, contains('user="Hello World!1234"'));
      expect(
        responseLabel,
        contains('data=48 65 6C 6C 6F 20 57 6F 72 6C 64 21 31 32 33 34'),
      );
    },
  );

  test('WUPA clears unanswered GET_VERSION and READ before next ATQA', () {
    final frames = <HfSniffFrame>[
      // Polling round 1: Classic card selected, reader sends GET_VERSION, no reply
      _r2c([0x52], bitLength: 7, rawBitLength: 7),
      _c2r([0x04, 0x00]),
      _r2c([0x93, 0x70, 0x11, 0x22, 0x33, 0x44, 0x44, 0xAA, 0xBB]),
      _c2r([0x08, 0xB6, 0xDD]),
      _r2c([0x60, 0xF5, 0x7B]), // GET_VERSION (+CRC), card stays silent
      // Polling round 2: WUPA -> ATQA must NOT be labeled UL EV1 VERSION RESP?
      _r2c([0x52], bitLength: 7, rawBitLength: 7),
      _c2r([0x04, 0x00]),
      // Unanswered READ (no family known yet) -> WUPA -> ATQA
      _r2c([0x30, 0x00, 0x02, 0xA8]),
      _r2c([0x52], bitLength: 7, rawBitLength: 7),
      _c2r([0x04, 0x00]),
    ];

    final annotated = annotateHf14aSniffFrames(frames);

    expect(annotated[4].label, contains('UL EV1 GET_VERSION'));
    expect(annotated[6].label, 'ATQA (Answer To Request, Type A) = 0x0004');
    expect(annotated[9].label, 'ATQA (Answer To Request, Type A) = 0x0004');
  });

  test('3-byte SAK with CRC sets family only in ready state, not ISO-DEP', () {
    final parser = StatefulHfParser();
    final frames = <HfSniffFrame>[
      _r2c([0x26], bitLength: 7, rawBitLength: 7),
      _c2r([0x04, 0x00]),
      _r2c([0x93, 0x70, 0x11, 0x22, 0x33, 0x44, 0x44, 0xAA, 0xBB]),
      _c2r([0x20, 0xFC, 0x70]), // SAK 0x20 (ISO-DEP) + CRC
      _r2c([0xE0, 0x80, 0x31, 0x73]), // RATS
      _c2r([
        0x08,
        0xB6,
        0xDD,
      ]), // 3-byte frame in active state (must not overwrite SAK)
    ];

    for (final f in frames) {
      parser.feedFrame(f);
    }

    expect(parser.ctx.sak, 0x20);
    expect(parser.ctx.family, isEmpty);
    expect(parser.ctx.state, HfParserState.active);
  });

  test('accumulates 7-byte UID across cascade levels with 3-byte SAK+CRC', () {
    final parser = StatefulHfParser();
    final frames = <HfSniffFrame>[
      _r2c([0x26], bitLength: 7, rawBitLength: 7),
      _c2r([0x44, 0x00]),
      _r2c([0x93, 0x70, 0x88, 0x11, 0x22, 0x33, 0x88, 0xAA, 0xBB]),
      _c2r([0x04, 0xDA, 0x17]), // Cascade bit set -> still ready
      _r2c([0x95, 0x70, 0x55, 0x66, 0x77, 0x88, 0x00, 0xCC, 0xDD]),
      _c2r([0x00, 0xFE, 0x51]), // Cascade bit clear -> active
    ];

    for (final f in frames) {
      parser.feedFrame(f);
    }

    expect(parser.ctx.uid.replaceAll(' ', ''), '11223355667788');
    expect(parser.ctx.family, 'MIFARE Ultralight (family)');
    expect(parser.ctx.state, HfParserState.active);
  });

  test('inferHfCardFamily detects NTAG21x and Classic with 3-byte SAK+CRC', () {
    final ntagFrames = <HfSniffFrame>[
      _c2r([0x44, 0x00]),
      _c2r([0x00, 0xFE, 0x51]),
      _r2c([0x60, 0xAA, 0xBB]),
      _c2r([0x00, 0x04, 0x04, 0x02, 0x01, 0x00, 0x11, 0x03]),
    ];
    expect(inferHfCardFamily(ntagFrames), 'NTAG21x');

    final classicFrames = <HfSniffFrame>[
      _c2r([0x04, 0x00]),
      _c2r([0x08, 0xB6, 0xDD]),
    ];
    expect(inferHfCardFamily(classicFrames), 'MIFARE Classic 1K');
  });

  test(
    'READ_CNT decodes 24-bit little-endian counter with and without CRC',
    () {
      final withCrc = annotateHf14aSniffFrames([
        _r2c([0x39, 0x01, 0xAA, 0xBB]),
        _c2r([0x01, 0x02, 0x03, 0xDE, 0xAD]),
      ]);
      // 0x01 + (0x02 << 8) + (0x03 << 16) = 0x030201 = 197121
      expect(withCrc.last.label, contains('value=197121'));
      expect(withCrc.last.label, contains('crc=DEAD'));

      final withoutCrc = annotateHf14aSniffFrames([
        _r2c([0x39, 0x01]),
        _c2r([0x01, 0x02, 0x03]),
      ]);
      expect(withoutCrc.last.label, contains('value=197121'));
      expect(withoutCrc.last.label, isNot(contains('crc=')));
    },
  );

  test('COMPAT_WRITE preserves pending state across ACK and strips CRC', () {
    final frames = <HfSniffFrame>[
      _r2c([0xA0, 0x05, 0xAA, 0xBB]),
      _c2r([0x0A], bitLength: 4, rawBitLength: 4),
      _r2c([
        0x01,
        0x02,
        0x03,
        0x04,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x00,
        0x12,
        0x34,
      ]),
      _c2r([0x0A], bitLength: 4, rawBitLength: 4),
    ];

    final annotated = annotateHf14aSniffFrames(frames);

    expect(annotated[0].label, 'UL COMPAT_WRITE page=5');
    expect(annotated[1].label, 'UL ACK (for compatWrite)');
    expect(annotated[2].label, contains('UL COMPAT_WRITE DATA page=5'));
    expect(annotated[2].label, contains('crc=1234'));
    expect(annotated[3].label, 'UL ACK (for compatWriteData)');
  });

  test('AUTH(2) reader response requires a 64-bit frame', () {
    final annotated = annotateHf14aSniffFrames([
      _r2c([0x60, 0x10, 0x74, 0x6B]),
      _c2r([0x17, 0xB1, 0xF8, 0x4E]),
      _r2c(
        [0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04],
        bitLength: 72,
        rawBitLength: 72,
      ),
    ]);

    expect(annotated.last.label, isNot(contains('AUTH(2) Reader Response')));
  });

  test('reset clears all parser context including pending UL state', () {
    final parser = StatefulHfParser();
    final readCmd = _r2c([0x30, 0x04, 0x26, 0xEE]);
    parser.feedFrame(readCmd);
    parser.annotateFrame(readCmd);

    expect(parser.ctx.pendingUlCommand, PendingUltralightCommand.read);
    expect(parser.ctx.pendingPage, 4);
    expect(parser.ctx.probableUltralight, isTrue);

    parser.reset();

    expect(parser.ctx.state, HfParserState.powerOff);
    expect(parser.ctx.pendingUlCommand, isNull);
    expect(parser.ctx.pendingPage, isNull);
    expect(parser.ctx.pendingEndPage, isNull);
    expect(parser.ctx.pendingCounter, isNull);
    expect(parser.ctx.pendingAnticollLevel, isNull);
    expect(parser.ctx.probableUltralight, isFalse);
    expect(parser.ctx.probableUltralightEv1, isFalse);
    expect(parser.ctx.family, isEmpty);
  });

  test('truncated page 0 READ response does not throw RangeError', () {
    final annotated = annotateHf14aSniffFrames([
      _r2c([0x30, 0x00, 0x02, 0xA8]),
      _c2r([0x04, 0x11]), // Truncated 2-byte response
    ]);

    expect(annotated.last.label, contains('UL READ RESP? len=2'));
    expect(annotated.last.label, contains('page 0: 04:11 (data=04 11)'));
  });

  test('GET_VERSION decodes NXP field offsets and sets wrapped READ page count',
      () {
    final frames = <HfSniffFrame>[
      _r2c([0x26], bitLength: 7, rawBitLength: 7),
      _c2r([0x44, 0x00]),
      _r2c([0x93, 0x70, 0x88, 0x04, 0x11, 0x22, 0x00, 0xAA, 0xBB]),
      _c2r([0x04, 0xDA, 0x17]),
      _r2c([0x95, 0x70, 0x33, 0x44, 0x55, 0x66, 0x00, 0xCC, 0xDD]),
      _c2r([0x00, 0xFE, 0x51]),
      _r2c([0x60, 0xF5, 0x7B]), // GET_VERSION + CRC
      // MF0UL11 (20 pages): header=00 vendor=04 type=03 sub=01 ver=1.0 size=0B proto=03 + CRC
      _c2r([0x00, 0x04, 0x03, 0x01, 0x01, 0x00, 0x0B, 0x03, 0xAA, 0xBB]),
      _r2c([0x30, 0x12, 0x00, 0x00]), // READ page 18 on 20-page card -> wraps to 18,19,0,1
      _c2r([
        0x10, 0x11, 0x12, 0x13, // page 18
        0x20, 0x21, 0x22, 0x23, // page 19
        0x04, 0x11, 0x22, 0xBF, // page 0 (UID0-2 + BCC0)
        0x33, 0x44, 0x55, 0x66, // page 1 (UID3-6)
        0x12, 0x34, // CRC
      ]),
    ];

    final annotated = annotateHf14aSniffFrames(frames);

    expect(
      annotated[7].label,
      '[MIFARE Ultralight EV1/Ultralight] UL EV1 VERSION vendor=0x04 type=0x03 sub=0x01 ver=1.0 size=0x0B proto=0x03',
    );
    expect(annotated[9].label, contains('UL READ RESP pages=18,19,0,1'));
    expect(annotated[9].label, contains('page 0: 04:11:22:BF (UID0-2=041122 BCC0=0xBF)'));
    expect(annotated[9].label, contains('page 1: 33:44:55:66 (UID3-6=33445566)'));
  });

  test('INCR_CNT decodes standard 6-byte and 8-byte (+CRC) MF0ULx1 frames', () {
    final withoutCrc = annotateHf14aSniffFrames([
      _r2c([0xA5, 0x00, 0x01, 0x00, 0x00, 0x00]),
      _c2r([0x0A], bitLength: 4, rawBitLength: 4),
    ]);
    expect(withoutCrc[0].label, 'UL EV1 INCR_CNT counter=0 inc=1');
    expect(withoutCrc[1].label, 'UL ACK (for incrCnt)');

    final withCrc = annotateHf14aSniffFrames([
      _r2c([0xA5, 0x02, 0x05, 0x01, 0x00, 0x00, 0xAA, 0xBB]),
      _c2r([0x0A], bitLength: 4, rawBitLength: 4),
    ]);
    expect(withCrc[0].label, 'UL EV1 INCR_CNT counter=2 inc=261');
    expect(withCrc[1].label, 'UL ACK (for incrCnt)');
  });

  test('Proxmark 8-bit REQA/WUPA, 0x24 cascade SAK, and 5-byte PPS decode cleanly',
      () {
    final ulFrames = <HfSniffFrame>[
      _r2c([0x26]), // 8-bit REQA as stored in Proxmark traces
      _c2r([0x44, 0x00]),
      _r2c([0x93, 0x70, 0x88, 0x04, 0x11, 0x22, 0x00, 0xAA, 0xBB]),
      _c2r([0x04, 0xDA, 0x17]),
      _r2c([0x95, 0x70, 0x33, 0x44, 0x55, 0x66, 0x00, 0xCC, 0xDD]),
      _c2r([0x00, 0xFE, 0x51]),
      _r2c([0x30, 0x04, 0x26, 0xEE]),
    ];
    final ulAnnotated = annotateHf14aSniffFrames(ulFrames);
    expect(ulAnnotated[0].label, 'REQA');
    expect(ulAnnotated[5].label, contains('[MIFARE Ultralight (family)]'));
    expect(ulAnnotated[6].label, '[MIFARE Ultralight (family)] UL READ  page=4');

    final desfireFrames = <HfSniffFrame>[
      _r2c([0x52]), // 8-bit WUPA
      _c2r([0x44, 0x03]),
      _r2c([0x93, 0x70, 0x88, 0x04, 0x6F, 0x16, 0xF5, 0xEC, 0x55]),
      _c2r([0x24, 0xD8, 0x36]), // Cascade SAK 0x24 + CRC
      _r2c([0xD0, 0x11, 0x00, 0x52, 0xA6]), // 5-byte R->C PPS
    ];
    final dfAnnotated = annotateHf14aSniffFrames(desfireFrames);
    expect(dfAnnotated[0].label, 'WUPA');
    expect(dfAnnotated[3].label, contains('SAK (Select Acknowledge) = 0x24'));
    expect(dfAnnotated[3].label, contains('cascade to next level'));
    expect(dfAnnotated[4].label, 'PPS  PPS1=11');
  });

  test('ISO-DEP blocks after RATS are not Ultralight commands until reselect', () {
    final chained = [0x1B, 0x01, 0x90, 0x5A, 0x00, 0x00, 0x03, 0xAA, 0xBB];
    final annotated = annotateHf14aSniffFrames([
      _r2c([0xE0, 0x81, 0xAA, 0xBB]), // RATS, CID 1
      _c2r([0x06, 0x75, 0x77, 0x81, 0x02, 0x80, 0xAA, 0xBB]), // ATS
      _r2c(chained), // chained I-block with CID
      _c2r([0xAB, 0x01, 0xAA, 0xBB]), // R(ACK) with CID
      _r2c([0x52], bitLength: 7, rawBitLength: 7),
      _r2c([0x1B, 0x11, 0x22, 0x33, 0x44, 0xAA, 0xBB]),
    ]);

    expect(annotated[2].label, isNot(contains('PWD_AUTH')));
    expect(annotated[3].label, isNot(contains('PACK')));
    expect(annotated[5].label, 'UL EV1 PWD_AUTH pwd=11 22 33 44');
  });

  test('summary does not count GET_VERSION as Classic authentication', () {
    final summary = summarizeHf14aSniff([
      _r2c([0x60, 0xF8, 0x32]),
      _c2r([0x00, 0x04, 0x04, 0x02, 0x01, 0x00, 0x0F, 0x03, 0xAA, 0xBB]),
    ]);

    expect(summary.authRequests, isEmpty);
  });

  test('replies to other commands are not read as SAK', () {
    expect(
      inferHfCardFamily([
        _r2c([0x52], bitLength: 7, rawBitLength: 7),
        _c2r([0x44, 0x00]),
        _r2c([0x95, 0x70, 0x55, 0x66, 0x77, 0x88, 0xCC, 0xAA, 0xBB]),
        _c2r([0x00, 0xFE, 0x51]),
        _r2c([0x39, 0x00, 0xAA, 0xBB]), // READ_CNT
        _c2r([0x08, 0x00, 0x00]), // counter = 8, without CRC
      ]),
      'MIFARE Ultralight (family)',
    );
  });

  test('write data that starts like SELECT keeps the selected card', () {
    final parser = StatefulHfParser();
    for (final frame in [
      _r2c([0x52], bitLength: 7, rawBitLength: 7),
      _c2r([0x04, 0x00]),
      _r2c([0x93, 0x70, 0x11, 0x22, 0x33, 0x44, 0x44, 0xAA, 0xBB]),
      _c2r([0x08, 0xB6, 0xDD]),
      _r2c([0x93, 0x70, ...List.filled(16, 0)]), // 16 bytes + CRC
    ]) {
      parser.feedFrame(frame);
    }

    expect(parser.ctx.state, HfParserState.active);
    expect(parser.ctx.uid.replaceAll(' ', ''), '11223344');
  });
}
