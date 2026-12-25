import 'dart:math';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/hf14a4_slot.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/helpers/mifare_ultralight/general.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';

/// Dump bytes per command: 16 blocks or 64 pages. The firmware accepts more,
/// but a chunk must also get through BLE's 20-byte packets well within the
/// command timeout.
const _chunkBytes = 256;

/// Throws when the firmware rejects a command. The setters of
/// [ChameleonCommunicator] ignore the reply status, so without this a rejected
/// write looks successful.
class _CheckedCommunicator extends ChameleonCommunicator {
  final ChameleonCommunicator _device;

  _CheckedCommunicator(this._device) : super(_device.log);

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    final reply = await _device.sendCmd(
      cmd,
      data: data,
      timeout: timeout,
      skipReceive: skipReceive,
      firstRun: firstRun,
    );
    // STATUS_SUCCESS, or STATUS_HF_TAG_OK which some commands use instead
    if (reply?.status != 0x68 && reply?.status != 0x00) {
      throw StateError(
        '${cmd.name} failed with status 0x${reply?.status.toRadixString(16)}',
      );
    }
    return reply;
  }
}

/// Runs [action] with [slot] active, as the commands for the emulator memory
/// only reach the active slot. The previously active slot is active again
/// afterwards, also if [action] fails.
///
/// Nothing else may use the active slot meanwhile, so call this from the UI
/// through `runOnSlot`.
Future<T> withActiveSlot<T>(
  ChameleonCommunicator communicator,
  int slot,
  Future<T> Function() action,
) async {
  final device = _CheckedCommunicator(communicator);
  final previous = await device.getActiveSlot();
  if (previous == slot) return action();

  try {
    await device.activateSlot(slot);
    return await action();
  } finally {
    await device.activateSlot(previous);
  }
}

/// Size in bytes and number of the blocks (Classic) or pages (Ultralight) in
/// the emulator memory of [type].
({int size, int count}) _dumpUnits(TagType type) => isMifareUltralight(type)
    ? (size: 4, count: mfUltralightGetPagesCount(type))
    : (
        size: 16,
        count: mfClassicGetBlockCount(chameleonTagTypeGetMfClassicType(type)),
      );

Future<List<Uint8List>> _readDump(
  ChameleonCommunicator communicator,
  TagType type,
) async {
  final device = _CheckedCommunicator(communicator);
  final read = isMifareUltralight(type)
      ? device.mf0EmulatorReadPages
      : device.mf1GetEmulatorBlock;
  final (:size, :count) = _dumpUnits(type);
  final dump = <Uint8List>[];

  while (dump.length < count) {
    // The firmware doesn't bounds-check page reads, never ask past the end
    final length = min(_chunkBytes ~/ size, count - dump.length);
    final data = await read(dump.length, length);
    for (var i = 0; i < length; i++) {
      dump.add(data.sublist(i * size, (i + 1) * size));
    }
  }

  return dump;
}

/// Writes [dump] to the active slot in runs of consecutive blocks or pages.
/// Missing (empty) or incomplete ones are skipped and keep their slot content.
Future<void> _writeDump(
  _CheckedCommunicator device,
  TagType type,
  List<Uint8List> dump,
  void Function(int progress)? onProgress,
) async {
  final write = isMifareUltralight(type)
      ? device.mf0EmulatorWritePages
      : device.setMf1BlockData;
  final units = _dumpUnits(type);
  final count = min(units.count, dump.length);

  for (var start = 0; start < count;) {
    final chunk = dump
        .getRange(start, min(start + _chunkBytes ~/ units.size, count))
        .takeWhile((unit) => unit.length == units.size)
        .toList();
    if (chunk.isEmpty) {
      start++;
      continue;
    }

    await write(start, Uint8List.fromList(chunk.expand((e) => e).toList()));
    start += chunk.length;
    onProgress?.call(start * 100 ~/ count);
  }
}

/// Reads the HF (MIFARE Classic / MIFARE Ultralight) dump from the currently
/// active slot's emulator memory and returns it as a [CardSave].
Future<CardSave> readHfDumpFromSlot(
  ChameleonCommunicator communicator,
  String name,
  TagType tagType,
) async {
  CardData data = await communicator.mf1GetAntiCollData();

  List<Uint8List> dump = await _readDump(communicator, tagType);

  if (isMifareUltralight(tagType)) {
    CardSaveExtra extraData = CardSaveExtra();

    Uint8List version = await communicator.mf0EmulatorGetVersionData();
    if (version.isNotEmpty) {
      extraData.ultralightVersion = version;
    }

    Uint8List signature = await communicator.mf0EmulatorGetSignatureData();
    if (signature.isNotEmpty) {
      extraData.ultralightSignature = signature;
    }

    if (mfUltralightHasCounters(tagType)) {
      List<int> counters = [];
      int counterCount = mfUltralightGetCounterCount(tagType);

      for (int i = 0; i < counterCount; i++) {
        var counterData = await communicator.mf0EmulatorGetCounterData(i);
        counters.add(counterData.$1);
      }

      if (counters.isNotEmpty) {
        extraData.ultralightCounters = counters;
      }
    }

    return CardSave(
      uid: bytesToHexSpace(data.uid),
      name: name,
      sak: data.sak,
      atqa: data.atqa,
      ats: data.ats,
      tag: tagType,
      data: dump,
      extraData: extraData,
    );
  } else {
    return CardSave(
      uid: bytesToHexSpace(data.uid),
      name: name,
      sak: data.sak,
      atqa: data.atqa,
      ats: data.ats,
      tag: tagType,
      data: dump,
    );
  }
}

/// Writes an edited HF (MIFARE Classic / MIFARE Ultralight) dump back into the
/// emulator memory of [slot] and persists it. [onProgress] is called with a
/// value from 0 to 100 after every uploaded chunk.
Future<void> writeHfDumpToSlot(
  ChameleonCommunicator communicator,
  int slot,
  TagType tagType,
  List<Uint8List> dumpData, {
  void Function(int progress)? onProgress,
}) async {
  final device = _CheckedCommunicator(communicator);
  await device.activateSlot(slot);
  await _writeDump(device, tagType, dumpData, onProgress);
  await device.saveSlotData();
}

/// Turns [slot] into an emulator of the saved [card] and persists it. The slot
/// is enabled and active afterwards.
///
/// [fallbackName] names the slot if the card has no name, as the firmware
/// rejects empty names. [onProgress] is called with a value from 0 to 100 after
/// every uploaded dump chunk, so never for cards without a dump.
///
/// Throws if the card type can't be emulated (before touching the slot), or if
/// a command fails, in which case the changes aren't persisted.
Future<void> loadCardToSlot(
  ChameleonCommunicator communicator,
  int slot,
  CardSave card, {
  required String fallbackName,
  void Function(int progress)? onProgress,
}) async {
  final device = _CheckedCommunicator(communicator);

  // An LF type needs only its emulator ID setter here
  final setLfId = switch (card.tag) {
    TagType.em410X ||
    TagType.em410X16 ||
    TagType.em410X32 ||
    TagType.em410X64 ||
    TagType.em410XElectra => device.setEM410XEmulatorID,
    TagType.hidProx => device.setHIDProxEmulatorID,
    TagType.viking => device.setVikingEmulatorID,
    TagType.pac => device.setPacEmulatorID,
    TagType.ioProx => device.setIoProxEmulatorID,
    TagType.jablotron => device.setJablotronEmulatorID,
    TagType.idteck => device.setIdteckEmulatorID,
    _ => null,
  };
  final hasDump = isMifareClassic(card.tag) || isMifareUltralight(card.tag);
  if (setLfId == null && !hasDump && card.tag != TagType.hf14a4) {
    throw UnsupportedError("${card.tag.name} can't be emulated");
  }

  final frequency = setLfId == null ? TagFrequency.hf : TagFrequency.lf;
  final type = switch (card.tag) {
    // The EV1's extra blocks don't fit into a 1K emulator
    TagType.mifare1K when chameleonTagSaveCheckForMifareClassicEV1(card) =>
      TagType.mifare2K,
    // The bit rate variants only matter for reading
    TagType.em410X16 || TagType.em410X32 || TagType.em410X64 => TagType.em410X,
    _ => card.tag,
  };

  await device.setReaderDeviceMode(false);
  await device.enableSlot(slot, frequency, true);
  await device.activateSlot(slot);
  await device.setSlotType(slot, type);
  await device.setDefaultDataToSlot(slot, type);

  if (setLfId != null) {
    await setLfId(
      hexToBytes(
        card.tag == TagType.hidProx
            ? HIDCard.fromUID(card.uid).toString()
            : card.uid,
      ),
    );
  } else {
    await writeHf14a4SlotIdentity(device, card);
    if (hasDump) {
      await _writeDump(device, type, card.data, onProgress);
    }
    if (isMifareUltralight(type)) {
      final extra = card.extraData;
      // Sent unchecked: the firmware rejects these for types without them and
      // for malformed values (clones answer READ_SIG with a NAK byte that gets
      // saved), but the slot still works without.
      if (extra.ultralightVersion.isNotEmpty) {
        await communicator.mf0EmulatorSetVersionData(extra.ultralightVersion);
      }
      if (extra.ultralightSignature.isNotEmpty) {
        await communicator.mf0EmulatorSetSignatureData(
          extra.ultralightSignature,
        );
      }
      for (final (i, counter) in extra.ultralightCounters.indexed) {
        await communicator.mf0EmulatorSetCounterData(i, counter, true);
      }
      if (mfUltralightHasCounters(type)) {
        await device.mf0ResetAuthCount();
      }
    }
  }

  await device.setSlotTagName(
    slot,
    card.name.isEmpty ? fallbackName : card.name,
    frequency,
  );
  await device.saveSlotData();
}
