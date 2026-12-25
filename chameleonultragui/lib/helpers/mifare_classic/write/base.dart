import 'dart:typed_data';

import 'package:chameleonultragui/gui/component/mifare/classic.dart';
import 'package:chameleonultragui/gui/page/read_card.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/dump_analyzer.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/recovery.dart';
import 'package:chameleonultragui/helpers/mifare_classic/write/gen1.dart';
import 'package:chameleonultragui/helpers/mifare_classic/write/gen2.dart';
import 'package:chameleonultragui/helpers/mifare_classic/write/gen3.dart';
import 'package:chameleonultragui/helpers/write.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

/// Thrown before anything is written when the dump has sector trailers with
/// inconsistent access bits, which can permanently lock the sector on the card.
class InvalidSectorTrailerException implements Exception {
  final String message; // localized, shown to the user

  InvalidSectorTrailerException(this.message);

  @override
  String toString() => message;
}

class BaseMifareClassicWriteHelper extends AbstractWriteHelper {
  late MifareClassicRecovery recovery;
  late MifareClassicType type;
  late bool isEV1;
  late bool vanitySak;

  HFCardInfo? hfInfo;
  MifareClassicInfo? mfcInfo;

  @override
  bool get autoDetect => true;

  BaseMifareClassicWriteHelper(super.communicator,
      {required this.recovery,
      this.type = MifareClassicType.m1k,
      this.isEV1 = false});

  @override
  List<AbstractWriteHelper> getAvailableMethods() {
    return [
      MifareClassicGen1WriteHelper(communicator, recovery: recovery),
      MifareClassicGen2WriteHelper(communicator, recovery: recovery),
      MifareClassicGen3WriteHelper(communicator, recovery: recovery)
    ];
  }

  @override
  List<AbstractWriteHelper> getAvailableMethodsByPriority() {
    return [
      MifareClassicGen1WriteHelper(communicator, recovery: recovery),
      MifareClassicGen3WriteHelper(communicator, recovery: recovery),
      MifareClassicGen2WriteHelper(communicator, recovery: recovery)
    ];
  }

  @override
  List<dynamic> getExtraData() {
    return [recovery];
  }

  @override
  Future<void> getCardType() async {
    if (!await communicator.isReaderDeviceMode()) {
      await communicator.setReaderDeviceMode(true);
    }

    var mifare = await communicator.detectMf1Support();
    type = MifareClassicType.none;

    if (mifare) {
      type = await mfClassicGetType(communicator);
    }
  }

  // throw errors if developer is doing something wrong

  Future<Uint8List> readBlock(int block) async {
    throw UnimplementedError();
  }

  Future<bool> writeBlock(int block, Uint8List data) async {
    throw UnimplementedError();
  }

  @override
  Future<bool> isMagic(dynamic data) {
    throw UnimplementedError();
  }

  @override
  bool isReady() {
    throw UnimplementedError();
  }

  /// Call before the first write: throws [InvalidSectorTrailerException] when a
  /// trailer that would be written has access bits (bytes 6-8) that fail the
  /// inverted-bit check. Empty blocks are never written, so they are fine.
  void checkSectorTrailers(List<Uint8List> data) {
    final invalidSectors = <int>[];
    for (var sector = 0;
        sector < mfClassicGetSectorCount(type, isEV1: isEV1);
        sector++) {
      final block = mfClassicGetSectorTrailerBlockBySector(sector);
      if (data.length <= block || data[block].isEmpty) continue;

      final trailer = data[block];
      if (trailer.length != 16 ||
          MifareClassicDumpAnalyzer.accessConditionValues(
                  bytesToHex(trailer.sublist(6, 9))) ==
              null) {
        invalidSectors.add(sector);
      }
    }

    if (invalidSectors.isNotEmpty) {
      throw InvalidSectorTrailerException(recovery.localizations
          .magic_invalid_sector_trailers(invalidSectors.join(', ')));
    }
  }

  @override
  Future<bool> writeData(
      CardSave card, Function(int writeProgress) update) async {
    List<Uint8List> data = card.data;

    if (type == MifareClassicType.none) {
      return false; // no MIFARE Classic card found
    }

    checkSectorTrailers(data);

    if (await communicator.scan14443aTag() == null) {
      return false;
    }

    if (data.isEmpty || data[0].isEmpty) {
      if (data.isEmpty) {
        data = [Uint8List(0)];
      }
      data[0] = createBlock0FromSave(card);
    }

    for (var sector = 0;
        sector < mfClassicGetSectorCount(type, isEV1: isEV1);
        sector++) {
      for (var block = 0;
          block < mfClassicGetBlockCountBySector(sector);
          block++) {
        int blockToWrite = block + mfClassicGetFirstBlockCountBySector(sector);
        if (data.length > blockToWrite && data[blockToWrite].isNotEmpty) {
          if (!(await writeBlock(blockToWrite, data[blockToWrite]))) {
            return false;
          }

          update((blockToWrite / mfClassicGetBlockCount(type) * 100).round());
        }
      }
    }

    return true;
  }

  Uint8List createBlock0FromSave(CardSave card) {
    return mfClassicGenerateFirstBlock(
        hexToBytes(card.uid), card.sak, card.atqa, vanitySak);
  }

  @override
  Future<bool> isCompatible(CardSave card) async {
    CardData? magicCard = await communicator.scan14443aTag();

    if (magicCard == null) {
      return false;
    }

    if (magicCard.uid.length != hexToBytes(card.uid).length) {
      return false;
    }

    int blockCount =
        mfClassicGetBlockCount(chameleonTagTypeGetMfClassicType(card.tag));
    blockCount--;

    Uint8List data = await communicator.send14ARaw(
        Uint8List.fromList([0x60, blockCount]),
        checkResponseCrc: false);

    if (data.length != 4) {
      return false;
    }

    return true;
  }

  @override
  Future<void> reset() async {
    hfInfo = null;
    mfcInfo = null;
  }

  @override
  Widget getWriteWidget(BuildContext context, dynamic setState) {
    var localizations = AppLocalizations.of(context)!;

    Future<void> prepareMifareClassic() async {
      setState(() {
        hfInfo = null;
        mfcInfo = null;
      });

      var info = await readHFInfo(
          context,
          () => {
                if (mfcInfo != null && mfcInfo!.recovery != null)
                  setState(() {
                    recovery = mfcInfo!.recovery!;
                  })
              });

      setState(() {
        hfInfo = info.$1;
        mfcInfo = info.$2;
      });

      if (isMifareClassic(hfInfo!.type)) {
        setState(() {
          recovery = info.$2.recovery!;
        });
      }
    }

    return FutureBuilder(
        future: (hfInfo != null) ? Future.value([]) : prepareMifareClassic(),
        builder: (BuildContext context, AsyncSnapshot snapshot) {
          if (hfInfo != null && mfcInfo != null && mfcInfo!.recovery != null) {
            return MifareClassicHelper(
                hfInfo: hfInfo!, mfcInfo: mfcInfo!, allowSave: false);
          } else if (hfInfo != null &&
              mfcInfo != null &&
              mfcInfo!.type == MifareClassicType.none) {
            if (hfInfo!.cardExist) {
              return Text(localizations.not_mifare_classic_card);
            } else {
              return Text(localizations.no_card_found);
            }
          } else {
            return const Column(children: [CircularProgressIndicator()]);
          }
        });
  }
}
