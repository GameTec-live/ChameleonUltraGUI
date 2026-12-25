import 'dart:convert';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_ultralight/general.dart';
import 'package:logger/logger.dart';

/// Records the commands sent to a slot and keeps its HF emulator memory.
/// Enforces the limits of the firmware's emulator memory commands (app_cmd.c).
class FakeSlotDevice extends ChameleonCommunicator {
  FakeSlotDevice() : super(Logger(level: Level.off));

  final commands = <(ChameleonCommand, List<int>)>[];
  TagType type = TagType.unknown;
  final memory = <int, List<int>>{};

  int activeSlot = 0;
  final slotTypes = List.generate(8, (_) => SlotTypes());
  final slotNames = List.generate(8, (_) => SlotNames());
  final enabledSlots = List.generate(8, (_) => EnabledSlotInfo());

  /// Commands to answer with STATUS_PAR_ERR.
  final rejected = <ChameleonCommand>{};

  /// Command that never gets a reply.
  ChameleonCommand? timesOut;

  List<ChameleonCommand> get names => [for (final (cmd, _) in commands) cmd];

  List<List<int>> payloads(ChameleonCommand cmd) => [
    for (final (sent, data) in commands)
      if (sent == cmd) data,
  ];

  /// (first block or page, count) of every command [cmd].
  List<(int, int)> chunks(ChameleonCommand cmd) => [
    for (final data in payloads(cmd))
      (
        data[0],
        cmd == ChameleonCommand.mf1LoadBlockData
            ? (data.length - 1) ~/ 16
            : data[1],
      ),
  ];

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    final payload = data ?? Uint8List(0);
    commands.add((cmd, payload));
    if (cmd == timesOut) throw StateError('No reply');

    final reply = rejected.contains(cmd) ? null : _handle(cmd, payload);
    return ChameleonMessage(
      command: cmd.value,
      status: reply == null ? 0x60 : 0x68,
      data: Uint8List.fromList(reply ?? []),
    );
  }

  /// Reply data, or null to reject the command.
  List<int>? _handle(ChameleonCommand cmd, Uint8List data) {
    final pages = mfUltralightGetPagesCount(type);
    switch (cmd) {
      case ChameleonCommand.setSlotTagType:
        type = TagType.values.firstWhere(
          (t) => t.value == (data[1] << 8 | data[2]),
        );
        if (chameleonTagToFrequency(type) == TagFrequency.hf) {
          slotTypes[data[0]].hf = type;
        } else {
          slotTypes[data[0]].lf = type;
        }
      case ChameleonCommand.setActiveSlot:
        activeSlot = data[0];
      case ChameleonCommand.setSlotEnable:
        final [slot, frequency, enabled] = data;
        if (frequency == TagFrequency.hf.value) {
          enabledSlots[slot].hf = enabled == 1;
        } else {
          enabledSlots[slot].lf = enabled == 1;
        }
        // The firmware does this no matter if the slot was active
        if (!enabledSlots[slot].any()) {
          activeSlot = [
            for (var i = 1; i <= 8; i++) (slot + i) % 8,
          ].firstWhere((i) => enabledSlots[i].any(), orElse: () => activeSlot);
        }
      case ChameleonCommand.getSlotTagNick:
        final names = slotNames[data[0]];
        return utf8.encode(
          data[1] == TagFrequency.hf.value ? names.hf : names.lf,
        );
      case ChameleonCommand.getActiveSlot:
        return [activeSlot];
      case ChameleonCommand.getSlotInfo:
        return [
          for (final slot in slotTypes)
            for (final type in [slot.hf, slot.lf]) ...u16ToBytes(type.value),
        ];
      case ChameleonCommand.getEnabledSlots:
        return [
          for (final slot in enabledSlots) ...[
            slot.hf ? 1 : 0,
            slot.lf ? 1 : 0,
          ],
        ];
      case ChameleonCommand.getAllSlotNicks:
        return [
          for (final slot in slotNames)
            for (final name in [slot.hf, slot.lf].map(utf8.encode)) ...[
              name.length,
              ...name,
            ],
        ];
      case ChameleonCommand.mf1LoadBlockData:
        if (data.length % 16 != 1 || data[0] + data.length ~/ 16 > 256) {
          return null;
        }
        _store(data[0], data.sublist(1), 16);
      case ChameleonCommand.mf0NtagWriteEmuPageData:
        if (data[0] + data[1] > pages || data.length != 2 + data[1] * 4) {
          return null;
        }
        _store(data[0], data.sublist(2), 4);
      case ChameleonCommand.mf1GetBlockData:
        if (data[1] > 32 || data[0] + data[1] > 256) return null;
        return _load(data[0], data[1], 16);
      case ChameleonCommand.mf0NtagReadEmuPageData:
        // The firmware doesn't check this and would return other memory
        if (data[0] + data[1] > pages) throw RangeError('Read past the end');
        return _load(data[0], data[1], 4);
      case ChameleonCommand.mf1GetAntiCollData:
        return [4, 1, 2, 3, 4, 0x04, 0x00, 0x08, 0];
      case ChameleonCommand.mf0NtagResetAuthCount:
        return [0];
      case ChameleonCommand.mf0NtagGetCounterData:
        return [7, 0, 0, 0xBD];
      default:
    }
    return [];
  }

  void _store(int first, Uint8List data, int size) {
    for (var i = 0; i < data.length ~/ size; i++) {
      memory[first + i] = data.sublist(i * size, (i + 1) * size);
    }
  }

  List<int> _load(int first, int count, int size) => [
    for (var i = first; i < first + count; i++)
      ...memory[i] ?? List.filled(size, 0),
  ];
}
