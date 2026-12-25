import 'dart:typed_data';

import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/slot_dump.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/slot_device.dart';

typedef Cmd = ChameleonCommand;

const _prepare = [
  Cmd.changeDeviceMode,
  Cmd.setSlotEnable,
  Cmd.setActiveSlot,
  Cmd.setSlotTagType,
  Cmd.setSlotDataDefault,
];
const _finish = [Cmd.setSlotTagNick, Cmd.saveSlotNicks];

/// [count] blocks or pages filled with their index, except the empty [gaps].
List<Uint8List> _dump(int count, int size, {Set<int> gaps = const {}}) => [
  for (var i = 0; i < count; i++)
    gaps.contains(i) ? Uint8List(0) : (Uint8List(size)..fillRange(0, size, i)),
];

CardSave _card(
  TagType tag, {
  String uid = '01 02 03 04',
  String name = 'Card',
  List<Uint8List> data = const [],
  CardSaveExtra? extra,
}) => CardSave(
  uid: uid,
  name: name,
  tag: tag,
  sak: 0x08,
  atqa: Uint8List.fromList([0x00, 0x04]),
  data: data,
  extraData: extra,
);

Future<FakeSlotDevice> _load(
  CardSave card, {
  void Function(int)? onProgress,
}) async {
  final device = FakeSlotDevice();
  await loadCardToSlot(
    device,
    2,
    card,
    fallbackName: 'No name',
    onProgress: onProgress,
  );
  return device;
}

void main() {
  group('MIFARE Classic', () {
    test('blocks after a gap keep their position', () async {
      final dump = _dump(64, 16, gaps: {4, 5, 6, 7, 21, 63});
      final device = await _load(_card(TagType.mifare1K, data: dump));

      expect(device.chunks(Cmd.mf1LoadBlockData), [
        (0, 4),
        (8, 13),
        (22, 16),
        (38, 16),
        (54, 9),
      ]);
      expect(device.memory, {
        for (var i = 0; i < 64; i++)
          if (dump[i].isNotEmpty) i: dump[i],
      });
    });

    test(
      'incomplete blocks are skipped, partial and empty dumps work',
      () async {
        final dump = _dump(20, 16)..[3] = Uint8List(6);
        final partial = await _load(_card(TagType.mifare1K, data: dump));
        expect(partial.chunks(Cmd.mf1LoadBlockData), [(0, 3), (4, 16)]);

        for (final data in [
          <Uint8List>[],
          _dump(64, 16, gaps: {...Iterable.generate(64)}),
        ]) {
          final empty = await _load(_card(TagType.mifare1K, data: data));
          expect(empty.names, [
            ..._prepare,
            Cmd.mf1SetAntiCollision,
            ..._finish,
          ]);
        }
      },
    );

    test('4K takes 16 writes and reports progress once per chunk', () async {
      final progress = <int>[];
      final dump = _dump(256, 16);
      final device = await _load(
        _card(TagType.mifare4K, data: dump),
        onProgress: progress.add,
      );

      expect(device.names, [
        ..._prepare,
        Cmd.mf1SetAntiCollision,
        ...List.filled(16, Cmd.mf1LoadBlockData),
        ..._finish,
      ]);
      expect(device.memory.values, dump);
      expect(progress, hasLength(16));
      expect(progress.last, 100);
    });

    test(
      'EV1 cards use a 2K emulator, blocks past the type are ignored',
      () async {
        final card = _card(TagType.mifare1K, data: _dump(72, 16));
        final ev1 = await _load(card);
        expect(ev1.type, TagType.mifare2K);
        expect(ev1.memory.keys.last, 71);
        expect(card.tag, TagType.mifare1K);

        final mini = await _load(
          _card(TagType.mifareMini, data: _dump(64, 16)),
        );
        expect(mini.chunks(Cmd.mf1LoadBlockData), [(0, 16), (16, 4)]);
      },
    );
  });

  group('MIFARE Ultralight', () {
    test(
      'NTAG216 sends pages in bounds, then version, signature, counters',
      () async {
        final dump = _dump(231, 4);
        final device = await _load(
          _card(
            TagType.ntag216,
            uid: '04 01 02 03 04 05 06',
            data: dump,
            extra: CardSaveExtra(
              ultralightVersion: Uint8List(8),
              ultralightSignature: Uint8List(32),
              ultralightCounters: [0x010203],
            ),
          ),
        );

        expect(device.names, [
          ..._prepare,
          Cmd.mf1SetAntiCollision,
          ...List.filled(4, Cmd.mf0NtagWriteEmuPageData),
          Cmd.mf0NtagSetVersionData,
          Cmd.mf0NtagSetSignatureData,
          Cmd.mf0NtagSetCounterData,
          Cmd.mf0NtagResetAuthCount,
          ..._finish,
        ]);
        expect(device.chunks(Cmd.mf0NtagWriteEmuPageData), [
          (0, 64),
          (64, 64),
          (128, 64),
          (192, 39),
        ]);
        expect(device.memory.values, dump);
        expect(device.payloads(Cmd.mf0NtagSetCounterData), [
          [0x80, 3, 2, 1],
        ]);
      },
    );

    test('unreadable pages are skipped', () async {
      final device = await _load(
        _card(TagType.ultralight, data: _dump(20, 4, gaps: {0, 1, 9})),
      );
      expect(device.chunks(Cmd.mf0NtagWriteEmuPageData), [(2, 7), (10, 6)]);
      expect(device.names, isNot(contains(Cmd.mf0NtagResetAuthCount)));
    });

    test('a rejected signature does not fail the upload', () async {
      final device = FakeSlotDevice()
        ..rejected.add(Cmd.mf0NtagSetSignatureData);
      await loadCardToSlot(
        device,
        0,
        _card(
          TagType.ntag213,
          extra: CardSaveExtra(ultralightSignature: Uint8List(1)),
        ),
        fallbackName: '',
      );
      expect(device.names.last, Cmd.saveSlotNicks);
    });
  });

  test('ISO14443-4 cards only get their identity', () async {
    final device = await _load(_card(TagType.hf14a4));
    expect(device.names, [..._prepare, Cmd.mf1SetAntiCollision, ..._finish]);
  });

  group('LF', () {
    const hid = '01 00 00 00 05 00 00 00 00 06 00 00 00';
    for (final (tag, slotType, setter, uid) in [
      (
        TagType.em410X,
        TagType.em410X,
        Cmd.setEM410XemulatorID,
        '01 02 03 04 05',
      ),
      (
        TagType.em410X16,
        TagType.em410X,
        Cmd.setEM410XemulatorID,
        '01 02 03 04 05',
      ),
      (
        TagType.em410X32,
        TagType.em410X,
        Cmd.setEM410XemulatorID,
        '01 02 03 04 05',
      ),
      (
        TagType.em410X64,
        TagType.em410X,
        Cmd.setEM410XemulatorID,
        '01 02 03 04 05',
      ),
      (
        TagType.em410XElectra,
        TagType.em410XElectra,
        Cmd.setEM410XemulatorID,
        hid,
      ),
      (TagType.hidProx, TagType.hidProx, Cmd.setHIDProxEmulatorID, hid),
      (TagType.viking, TagType.viking, Cmd.setVikingEmulatorID, '01 02 03 04'),
      (
        TagType.pac,
        TagType.pac,
        Cmd.setPacEmulatorID,
        '01 02 03 04 05 06 07 08',
      ),
      (TagType.ioProx, TagType.ioProx, Cmd.setIoProxEmulatorID, '01 02 03 04'),
      (
        TagType.jablotron,
        TagType.jablotron,
        Cmd.setJablotronEmulatorID,
        '01 02 03 04 05',
      ),
      (
        TagType.idteck,
        TagType.idteck,
        Cmd.setIdteckEmulatorID,
        '01 02 03 04 05 06 07 08',
      ),
    ]) {
      test('${tag.name} sends its ID', () async {
        final device = await _load(_card(tag, uid: uid));
        expect(device.names, [..._prepare, setter, ..._finish]);
        expect(device.type, slotType);
        expect(device.payloads(setter), [
          [for (final byte in uid.split(' ')) int.parse(byte, radix: 16)],
        ]);
        expect(device.payloads(Cmd.setSlotEnable), [
          [2, TagFrequency.lf.value, 1],
        ]);
      });
    }
  });

  test('a card without a name gets the fallback name', () async {
    final device = await _load(_card(TagType.hf14a4, name: ''));
    expect(device.payloads(Cmd.setSlotTagNick), [
      [2, TagFrequency.hf.value, ...'No name'.codeUnits],
    ]);
  });

  group('errors', () {
    test('a rejected or unanswered write stops before saving', () async {
      final card = _card(TagType.mifare1K, data: _dump(64, 16));
      for (final device in [
        FakeSlotDevice()..rejected.add(Cmd.mf1LoadBlockData),
        FakeSlotDevice()..timesOut = Cmd.mf1LoadBlockData,
      ]) {
        await expectLater(
          loadCardToSlot(device, 0, card, fallbackName: ''),
          throwsStateError,
        );
        expect(device.names.last, Cmd.mf1LoadBlockData);

        device.commands.clear();
        await expectLater(
          writeHfDumpToSlot(device, 0, card.tag, card.data),
          throwsStateError,
        );
        expect(device.names, [Cmd.setActiveSlot, Cmd.mf1LoadBlockData]);
      }
    });

    test('an unsupported type leaves the slot alone', () async {
      final device = FakeSlotDevice();
      await expectLater(
        loadCardToSlot(device, 0, _card(TagType.unknown), fallbackName: ''),
        throwsUnsupportedError,
      );
      expect(device.commands, isEmpty);
    });
  });

  for (final (type, count, size, read, reads) in [
    (TagType.ntag216, 231, 4, Cmd.mf0NtagReadEmuPageData, 4),
    (TagType.mifare4K, 256, 16, Cmd.mf1GetBlockData, 16),
  ]) {
    test('${type.name} dumps survive writing and reading back', () async {
      final device = FakeSlotDevice()..type = type;
      final dump = _dump(count, size);
      await writeHfDumpToSlot(device, 0, type, dump);
      expect(device.names.last, Cmd.saveSlotNicks);

      final card = await readHfDumpFromSlot(device, 'Slot', type);
      expect(card.data, dump);
      expect(device.payloads(read), hasLength(reads));
    });
  }
}
