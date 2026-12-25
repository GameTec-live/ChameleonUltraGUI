import 'package:chameleonultragui/helpers/recovery_operation.dart';
import 'dart:typed_data';

import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/recovery/recovery.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';

// Recovery
import 'package:chameleonultragui/recovery/recovery.dart' as recovery;

extension PartitionList<E> on List<E> {
  List<List<E>> partition(int size) {
    assert(size > 0);
    final out = <List<E>>[];
    for (var i = 0; i < length; i += size) {
      final end = i + size < length ? i + size : length;
      out.add(sublist(i, end));
    }
    return out;
  }
}

enum ChameleonKeyCheckmark { none, found, checking, disabled }

class MifareClassicRecovery {
  final operation = RecoveryOperation();

  late ChameleonGUIState appState;
  late AppLocalizations localizations;
  String error;
  String state;
  bool allKeysExists;
  List<Dictionary> dictionaries;
  Dictionary? selectedDictionary;
  List<ChameleonKeyCheckmark> checkMarks;
  List<Uint8List> validKeys;
  List<Uint8List> cardData;
  double dumpProgress;
  double? hardnestedProgress;
  double? keyCheckProgress;
  void Function() update;
  MifareClassicType mifareClassicType;
  bool isMifareClassicEV1;

  MifareClassicRecovery(
      {required this.appState,
      required this.update,
      required this.localizations,
      this.error = '',
      this.state = '',
      this.allKeysExists = false,
      this.dictionaries = const [],
      this.dumpProgress = 0,
      this.selectedDictionary,
      this.mifareClassicType = MifareClassicType.none,
      this.isMifareClassicEV1 = false,
      List<ChameleonKeyCheckmark>? checkMarks,
      List<Uint8List>? validKeys,
      List<Uint8List>? cardData})
      : checkMarks =
            checkMarks ?? List.generate(80, (_) => ChameleonKeyCheckmark.none),
        validKeys = validKeys ?? List.generate(80, (_) => Uint8List(0)),
        cardData = cardData ?? List.generate(256, (_) => Uint8List(0)) {
    initializeEV1();
  }

  Future<bool> checkKeysOnSector(
      List<Uint8List> keys, int keyType, int sector) async {
    state = localizations.checking_keys(keys.length);
    Uint8List? key;
    keyCheckProgress = null;
    int chunkSize =
        appState.connector!.connectionType == ConnectionType.ble ? 32 : 64;

    if (getSectorState(sector, keyType) != ChameleonKeyCheckmark.found &&
        getSectorState(sector, keyType) != ChameleonKeyCheckmark.disabled) {
      setCheckingSector(sector, keyType);
      int totalChunks = keys.partition(chunkSize).length;

      for (var chunk in keys.partition(chunkSize)) {
        key = await operation.wait(appState.communicator!.mf1AuthMultipleKeys(
            mfClassicGetSectorTrailerBlockBySector(sector),
            0x60 + keyType,
            chunk));
        if (key != null) {
          setKeyAsFound(sector, keyType, key);
          keyCheckProgress = null;
          await operation.wait(recheckKey(key, sector));
          return true;
        } else if (totalChunks > 10) {
          keyCheckProgress = (keyCheckProgress ?? 0) + 1 / totalChunks;
          update();
        }
      }

      if (key == null) {
        setMissingSector(sector, keyType);
      }
    }

    if (keyType == 0 &&
        getSectorState(sector, 0) == ChameleonKeyCheckmark.found &&
        getSectorState(sector, 1) != ChameleonKeyCheckmark.found &&
        getSectorState(sector, 1) != ChameleonKeyCheckmark.disabled &&
        key != null) {
      Uint8List block = await operation.wait(appState.communicator!
          .mf1ReadBlock(mfClassicGetSectorTrailerBlockBySector(sector),
              0x60 + keyType, key));
      if (block.length == 16) {
        Uint8List bKey = block.sublist(10);
        if (bytesToHex(bKey) != bytesToHex(Uint8List(6))) {
          keyCheckProgress = null;
          await operation.wait(recheckKey(key, sector));
          return true;
        }
      }
    }

    setMissingSector(sector, keyType);
    keyCheckProgress = null;
    return false;
  }

  Future<void> initialize() async {
    if (!await operation.wait(appState.communicator!.isReaderDeviceMode())) {
      await operation.wait(appState.communicator!.setReaderDeviceMode(true));
    }

    var mifare =
        await operation.wait(appState.communicator!.detectMf1Support());

    if (mifare) {
      mifareClassicType =
          await operation.wait(mfClassicGetType(appState.communicator!));
    } else {
      appState.log!.e("Not Mifare Classic tag!");
    }

    isMifareClassicEV1 = await operation.wait(
        appState.communicator!.mf1Auth(0x45, 0x61, gMifareClassicKeys[3]));
    initializeEV1();
  }

  bool? _batchKeyCheckSupported;

  Future<bool> _supportsBatchKeyCheck() async => _batchKeyCheckSupported ??=
      (await operation.wait(appState.communicator!.getDeviceCapabilities()))
          .contains(ChameleonCommand.mf1CheckKeysOfSectors.value);

  Future<void> _checkKeysInBatch(
    List<Uint8List> keys, {
    int startingSector = 0,
  }) async {
    final sectorCount = mfClassicGetSectorCount(
      mifareClassicType,
      isEV1: isMifareClassicEV1,
    );
    final chunkSize =
        appState.connector!.connectionType == ConnectionType.ble ? 32 : 64;
    state = localizations.checking_keys(keys.length);
    keyCheckProgress = 0;
    update();
    try {
      var checked = 0;
      for (final chunk in keys.partition(chunkSize)) {
        final mask = Uint8List(10)..fillRange(0, 10, 0xff);
        var pending = false;
        for (var sector = startingSector; sector < sectorCount; sector++) {
          for (var keyType = 0; keyType < 2; keyType++) {
            final mark = getSectorState(sector, keyType);
            if (mark == ChameleonKeyCheckmark.found ||
                mark == ChameleonKeyCheckmark.disabled) {
              continue;
            }
            final index = sector * 2 + keyType;
            mask[index ~/ 8] &= ~(0x80 >> (index % 8));
            setCheckingSector(sector, keyType);
            pending = true;
          }
        }
        if (!pending) break;
        final found =
            await operation.wait(appState.communicator!.mf1CheckKeysOfSectors(
          mask,
          chunk,
        ));
        for (final entry in found.entries) {
          final index = entry.key;
          if (mask[index ~/ 8] & (0x80 >> (index % 8)) == 0) {
            setKeyAsFound(index ~/ 2, index % 2, entry.value);
          }
        }
        checked += chunk.length;
        keyCheckProgress = checked / keys.length;
        update();
      }
    } finally {
      for (var sector = startingSector; sector < sectorCount; sector++) {
        for (var keyType = 0; keyType < 2; keyType++) {
          setMissingSector(sector, keyType);
        }
      }
      keyCheckProgress = null;
      update();
    }
  }

  Future<void> recheckKey(Uint8List key, int startingSector) async {
    if (await operation.wait(_supportsBatchKeyCheck())) {
      await operation
          .wait(_checkKeysInBatch([key], startingSector: startingSector));
      return;
    }
    for (var sector = startingSector;
        sector <
            mfClassicGetSectorCount(mifareClassicType,
                isEV1: isMifareClassicEV1);
        sector++) {
      for (var keyType = 0; keyType < 2; keyType++) {
        if (getSectorState(sector, keyType) == ChameleonKeyCheckmark.none) {
          state = localizations.checking_keys(1);
          appState.log!.d(
              "Checking found key ${bytesToHex(key)} on sector $sector, key type $keyType");
          setCheckingSector(sector, keyType);

          if (await operation.wait(appState.communicator!.mf1Auth(
              mfClassicGetSectorTrailerBlockBySector(sector),
              0x60 + keyType,
              key))) {
            // Found valid key
            setKeyAsFound(sector, keyType, key);
          } else {
            setMissingSector(sector, keyType);
          }

          update();
        }
      }
    }
  }

  void initializeEV1() {
    if (isMifareClassicEV1) {
      setKeyAsFound(16, 0, gMifareClassicKeys[4]); // MFC EV1 SIGNATURE 16 A
      setKeyAsFound(16, 1, gMifareClassicKeys[5]); // MFC EV1 SIGNATURE 16 B
      setKeyAsFound(17, 0, gMifareClassicKeys[6]); // MFC EV1 SIGNATURE 17 A
      setKeyAsFound(17, 1, gMifareClassicKeys[3]); // MFC EV1 SIGNATURE 17 B
    }
  }

  void _clearCancelledProgress() {
    state = '';
    error = '';
    dumpProgress = 0;
    hardnestedProgress = null;
    keyCheckProgress = null;
    for (var i = 0; i < checkMarks.length; i++) {
      if (checkMarks[i] == ChameleonKeyCheckmark.checking) {
        checkMarks[i] = ChameleonKeyCheckmark.none;
      }
    }
    update();
  }

  Future<void> checkKeys({bool skipDefaultDictionary = false}) => operation.run(
      () => _checkKeys(skipDefaultDictionary: skipDefaultDictionary),
      onCancelled: _clearCancelledProgress);

  Future<void> _checkKeys({bool skipDefaultDictionary = false}) async {
    initializeEV1();

    final keyList = [
      ...selectedDictionary!.keys,
      if (!skipDefaultDictionary) ...gMifareClassicKeys,
    ];
    if (await operation.wait(_supportsBatchKeyCheck())) {
      await operation.wait(_checkKeysInBatch(keyList));
    } else {
      for (var sector = 0;
          sector <
              mfClassicGetSectorCount(
                mifareClassicType,
                isEV1: isMifareClassicEV1,
              );
          sector++) {
        for (var keyType = 0; keyType < 2; keyType++) {
          await operation.wait(checkKeysOnSector(keyList, keyType, sector));
        }
      }
    }

    // Key check part competed, checking found keys
    allKeysExists = true;
    for (var sector = 0;
        sector <
            mfClassicGetSectorCount(mifareClassicType,
                isEV1: isMifareClassicEV1);
        sector++) {
      for (var keyType = 0; keyType < 2; keyType++) {
        if (getSectorState(sector, keyType) != ChameleonKeyCheckmark.found &&
            getSectorState(sector, keyType) != ChameleonKeyCheckmark.disabled) {
          allKeysExists = false;
        }
      }
    }

    state = "";
    update();
  }

  Future<void> recoverKeys() =>
      operation.run(() => _recoverKeys(), onCancelled: _clearCancelledProgress);

  Future<void> _recoverKeys() async {
    state = localizations.checking_card_info;
    update();

    error = "";
    bool hasKey = false;
    bool hasBackdoor =
        await operation.wait(mfClassicHasBackdoor(appState.communicator!));
    (int, NestedNonces, NestedNonces, Uint8List)? backdoorInfo;
    if (hasBackdoor) {
      backdoorInfo = await operation.wait(appState.communicator!
          .getMf1StaticEncryptedNestedAcquire(
              sectorCount: mfClassicGetSectorCount(mifareClassicType,
                  isEV1: isMifareClassicEV1)));
    }

    DarksideResult darkside = DarksideResult.fixed;
    for (var sector = 0;
        sector <
                mfClassicGetSectorCount(mifareClassicType,
                    isEV1: isMifareClassicEV1) &&
            !hasKey;
        sector++) {
      for (var keyType = 0; keyType < 2; keyType++) {
        if (getSectorState(sector, keyType) == ChameleonKeyCheckmark.found) {
          hasKey = true;
          break;
        }
      }
    }

    update();

    bool isStaticEncrypted = false;

    if (hasBackdoor) {
      isStaticEncrypted = await operation.wait(mfClassicIsStaticEncrypted(
          appState.communicator!, 0, 4, backdoorInfo!.$4));
    }

    NTLevel prng = await operation.wait(appState.communicator!.getMf1NTLevel());
    update();

    if (!hasKey && !isStaticEncrypted && prng != NTLevel.static) {
      state = localizations.checking_or_running_darkside;
      update();

      try {
        setCheckingSector(0, 1);
        darkside =
            await operation.wait(appState.communicator!.checkMf1Darkside());
      } on RecoveryCancelled {
        rethrow;
      } catch (_) {
        setMissingSector(0, 1);
      }

      if (darkside == DarksideResult.vulnerable) {
        // recover with darkside
        var data = await operation
            .wait(appState.communicator!.getMf1Darkside(0x03, 0x61, true, 15));
        var darkside = DarksideDart(uid: data.uid, items: []);
        bool found = false;
        update();

        for (var tries = 0; tries < 5 && !found; tries++) {
          darkside.items.add(DarksideItemDart(
              nt1: data.nt1,
              ks1: data.ks1,
              par: data.par,
              nr: data.nr,
              ar: data.ar));

          var keys = await operation
              .wait(recovery.darkside(darkside, operation: operation));
          if (keys.isNotEmpty) {
            appState.log!.d("Darkside: Found keys: $keys. Checking them...");

            if (await operation
                .wait(checkKeysOnSector(mfClassicConvertKeys(keys), 1, 0))) {
              found = true;
              hasKey = true;

              break;
            }
          } else {
            appState.log!.d("Can't find keys, retrying...");
            data = await operation.wait(
                appState.communicator!.getMf1Darkside(0x03, 0x61, false, 15));
          }
        }

        if (!found) {
          setMissingSector(0, 1);
        }
      }
    }

    update();

    if (!hasKey && hasBackdoor && prng == NTLevel.weak && !isStaticEncrypted) {
      state = localizations.backdoor_recovery_of_non_static_encrypted;
      setCheckingSector(0, 0);

      for (var i = 0; i < 3; i++) {
        NTDistance distance = await operation.wait(
            appState.communicator!.getMf1NTDistance(0, 0x64, backdoorInfo!.$4));

        NestedNonces nonces = await operation.wait(appState.communicator!
            .getMf1NestedNonces(0, 0x64, backdoorInfo.$4, 0, 0x60,
                level: prng));

        var nested = NestedDart(
            uid: distance.uid,
            distance: distance.distance,
            nt0: nonces.nonces[0].nt,
            nt0Enc: nonces.nonces[0].ntEnc,
            par0: nonces.nonces[0].parity,
            nt1: nonces.nonces[1].nt,
            nt1Enc: nonces.nonces[1].ntEnc,
            par1: nonces.nonces[1].parity);

        List<int> keys =
            await operation.wait(recovery.nested(nested, operation: operation));

        if (keys.isNotEmpty) {
          appState.log!.d("Found keys: $keys. Checking them...");
          if (await operation
              .wait(checkKeysOnSector(mfClassicConvertKeys(keys), 0, 0))) {
            break;
          }
        }
      }
    }

    Uint8List validKey = Uint8List(0);
    int validKeyBlock = 0;
    int validKeyType = -1;

    for (var sector = 0;
        sector <
            mfClassicGetSectorCount(mifareClassicType,
                isEV1: isMifareClassicEV1);
        sector++) {
      for (var keyType = 0; keyType < 2; keyType++) {
        if (getSectorState(sector, keyType) == ChameleonKeyCheckmark.found) {
          validKey = getSectorKey(sector, keyType);
          validKeyBlock = mfClassicGetSectorTrailerBlockBySector(sector);
          validKeyType = keyType;
          // This detection is only used when backdoor data can select that attack.
          if (hasBackdoor && !isStaticEncrypted) {
            isStaticEncrypted = await operation.wait(mfClassicIsStaticEncrypted(
                appState.communicator!, validKeyBlock, validKeyType, validKey));
          }
          break;
        }
      }
    }

    if ((isStaticEncrypted || (validKeyType == -1 && hasBackdoor)) &&
        backdoorInfo != null) {
      prng = NTLevel.backdoor;
    }

    if (validKeyType == -1 && prng != NTLevel.backdoor) {
      error = localizations.recovery_error_no_keys_darkside;
      state = "";
      return;
    }

    int tries = [NTLevel.backdoor, NTLevel.static].contains(prng) ? 1 : 5;

    for (var sector = 0;
        sector <
            mfClassicGetSectorCount(mifareClassicType,
                isEV1: isMifareClassicEV1);
        sector++) {
      for (var keyType = 0; keyType < 2; keyType++) {
        if (getSectorState(sector, keyType) == ChameleonKeyCheckmark.none) {
          String attackType;

          switch (prng) {
            case NTLevel.static:
              attackType = "Static Nested";
            case NTLevel.weak:
              attackType = "Nested";
            case NTLevel.hard:
              attackType = "Hard Nested";
            case NTLevel.backdoor:
              attackType = localizations.has_backdoor_support;
            case NTLevel.unknown:
              attackType = "";
          }

          state = localizations.collecting_nonces(attackType);
          setCheckingSector(sector, keyType);

          NTDistance? distance;
          NestedNonces? nonces;

          bool found = false;
          // Weak PRNG detection does not guarantee a stable nonce distance.
          // Hardnested can recover those cards without a timing prediction.
          final attacks = [
            ...List.filled(tries, prng),
            if (prng == NTLevel.weak) NTLevel.hard,
          ];
          for (final attack in attacks) {
            if (found) break;
            List<int> keys = [];

            if (attack == NTLevel.hard) attackType = 'Hard Nested';
            state = localizations.collecting_nonces(attackType);
            update();

            // Retry with a fresh measurement rather than reusing a bad distance.
            if (attack != NTLevel.backdoor &&
                (distance == null || attack == NTLevel.weak)) {
              distance = await operation.wait(appState.communicator!
                  .getMf1NTDistance(
                      validKeyBlock, 0x60 + validKeyType, validKey));
            }

            if (attack == NTLevel.hard) {
              hardnestedProgress = 0;
              update();

              var result = await operation.wait(collectHardnestedNonces(
                  validKeyBlock,
                  0x60 + validKeyType,
                  validKey,
                  mfClassicGetSectorTrailerBlockBySector(sector),
                  0x60 + keyType));

              if (result is String) {
                setMissingSector(sector, keyType);
                error = result;
                return;
              } else {
                nonces = result as NestedNonces;
              }
            } else if (attack != NTLevel.backdoor) {
              nonces = await operation.wait(appState.communicator!
                  .getMf1NestedNonces(
                      validKeyBlock,
                      0x60 + validKeyType,
                      validKey,
                      mfClassicGetSectorTrailerBlockBySector(sector),
                      0x60 + keyType,
                      level: attack));
            }

            state = localizations.recovering_key(attackType);
            update();

            if (attack == NTLevel.weak) {
              var nested = NestedDart(
                  uid: distance!.uid,
                  distance: distance.distance,
                  nt0: nonces!.nonces[0].nt,
                  nt0Enc: nonces.nonces[0].ntEnc,
                  par0: nonces.nonces[0].parity,
                  nt1: nonces.nonces[1].nt,
                  nt1Enc: nonces.nonces[1].ntEnc,
                  par1: nonces.nonces[1].parity);

              keys = await operation
                  .wait(recovery.nested(nested, operation: operation));
            } else if (attack == NTLevel.static) {
              var nested = StaticNestedDart(
                uid: distance!.uid,
                // Native recovery checks both captures against supported timings.
                keyType: 0x60 + keyType,
                nt0: nonces!.nonces[0].nt,
                nt0Enc: nonces.nonces[0].ntEnc,
                nt1: nonces.nonces[1].nt,
                nt1Enc: nonces.nonces[1].ntEnc,
              );

              keys = await operation
                  .wait(recovery.staticNested(nested, operation: operation));
            } else if (attack == NTLevel.hard) {
              var nested =
                  HardNestedDart(nonces: nonces!.getHardNested(distance!.uid));
              keys = await operation
                  .wait(recovery.hardNested(nested, operation: operation));
            } else if (attack == NTLevel.backdoor) {
              setCheckingSector(sector, 1);

              var possibleAKeys = await operation.wait(
                  recovery.staticEncryptedNested(
                      StaticEncryptedNestedDart(
                          uid: backdoorInfo!.$1,
                          nt: backdoorInfo.$2.nonces[sector].nt,
                          ntEnc: backdoorInfo.$2.nonces[sector].ntEnc,
                          ntParEnc: backdoorInfo.$2.nonces[sector].parity),
                      operation: operation));

              var possibleBKeys = await operation.wait(
                  recovery.staticEncryptedNested(
                      StaticEncryptedNestedDart(
                          uid: backdoorInfo.$1,
                          nt: backdoorInfo.$3.nonces[sector].nt,
                          ntEnc: backdoorInfo.$3.nonces[sector].ntEnc,
                          ntParEnc: backdoorInfo.$3.nonces[sector].parity),
                      operation: operation));

              var filtered = await operation.wait(
                  StaticEncryptedKeysFilterAsync.filterKeys(
                      possibleAKeys,
                      possibleBKeys,
                      backdoorInfo.$2.nonces[sector].nt,
                      backdoorInfo.$3.nonces[sector].nt));

              if (checkMarks[sector + 40] != ChameleonKeyCheckmark.found &&
                  checkMarks[sector + 40] != ChameleonKeyCheckmark.disabled &&
                  await operation.wait(checkKeysOnSector(
                      mfClassicConvertKeys(filtered.$2.reversed.toList()),
                      1,
                      sector))) {
                checkMarks[sector + 40] = ChameleonKeyCheckmark.found;
              }

              if (checkMarks[sector] == ChameleonKeyCheckmark.found ||
                  checkMarks[sector] == ChameleonKeyCheckmark.disabled) {
                found = true;
                break;
              } else if (await operation.wait(checkKeysOnSector(
                  mfClassicConvertKeys(await operation.wait(
                      StaticEncryptedKeysFilterAsync.findMatchingKeys(
                          backdoorInfo.$3.nonces[sector].nt,
                          bytesToU64(Uint8List.fromList(
                              [0, 0, ...validKeys[sector + 40]])),
                          backdoorInfo.$2.nonces[sector].nt,
                          possibleAKeys))),
                  0,
                  sector))) {
                found = true;
                break;
              } else if (await operation.wait(checkKeysOnSector(
                  mfClassicConvertKeys(filtered.$1.reversed.toList()),
                  0,
                  sector))) {
                found = true;
                break;
              }

              setMissingSector(sector, 0);
              setMissingSector(sector, 1);
            }

            if (keys.isNotEmpty) {
              appState.log!.d("Found keys: $keys. Checking them...");

              if (await operation.wait(checkKeysOnSector(
                  mfClassicConvertKeys(keys), keyType, sector))) {
                found = true;

                break;
              }
            } else {
              appState.log!.e("Can't find keys, retrying...");
            }
          }
          if (!found) setMissingSector(sector, keyType);
        }
      }
    }

    state = "";
    allKeysExists = true;
    for (var sector = 0;
        sector <
            mfClassicGetSectorCount(mifareClassicType,
                isEV1: isMifareClassicEV1);
        sector++) {
      for (var keyType = 0; keyType < 2; keyType++) {
        if (getSectorState(sector, keyType) != ChameleonKeyCheckmark.found &&
            getSectorState(sector, keyType) != ChameleonKeyCheckmark.disabled) {
          allKeysExists = false;
        }
      }
    }
    update();
  }

  /// Reads the whole card into [cardData], zero-filling blocks the known keys
  /// can't read. Throws if the card leaves the field, or if it is no longer the
  /// one with [uid] (formatted as in `HFCardInfo.uid`) when that is given.
  Future<void> dumpData({String? uid}) =>
      operation.run(() => _dumpData(uid), onCancelled: _clearCancelledProgress);

  /// An empty read means either "no access" or "no card"; a scan tells which.
  Future<void> _requireCard(String? uid) async {
    final card = await operation.wait(appState.communicator!.scan14443aTag());
    if (card == null || (uid != null && bytesToHexSpace(card.uid) != uid)) {
      throw StateError('Card was removed or changed while dumping');
    }
  }

  Future<void> _dumpData(String? uid) async {
    error = '';
    cardData = List.generate(256, (_) => Uint8List(0));

    for (var sector = 0;
        sector <
            mfClassicGetSectorCount(mifareClassicType,
                isEV1: isMifareClassicEV1);
        sector++) {
      for (var block = 0;
          block < mfClassicGetBlockCountBySector(sector);
          block++) {
        for (var keyType = 0; keyType < 2; keyType++) {
          appState.log!
              .d("Dumping sector $sector, block $block with key $keyType");

          if (getSectorKey(sector, keyType).isEmpty) {
            appState.log!.w("Skipping missing key");
            cardData[block + mfClassicGetFirstBlockCountBySector(sector)] =
                Uint8List(16);
            continue;
          }

          var blockData = await operation.wait(appState.communicator!
              .mf1ReadBlock(block + mfClassicGetFirstBlockCountBySector(sector),
                  0x60 + keyType, getSectorKey(sector, keyType)));

          if (blockData.isEmpty) {
            if (keyType == 1 || getSectorKey(sector, 1).isEmpty) {
              await _requireCard(uid);
            }

            if (keyType == 1) {
              blockData = Uint8List(16);
            } else {
              continue;
            }
          }

          if (mfClassicGetSectorTrailerBlockBySector(sector) ==
              block + mfClassicGetFirstBlockCountBySector(sector)) {
            // set keys in sector trailer
            if (getSectorKey(sector, 0).isNotEmpty) {
              blockData.setRange(0, 6, getSectorKey(sector, 0));
            }

            if (getSectorKey(sector, 1).isNotEmpty) {
              blockData.setRange(10, 16, getSectorKey(sector, 1));
            }
          }

          cardData[block + mfClassicGetFirstBlockCountBySector(sector)] =
              blockData;

          dumpProgress = (block + mfClassicGetFirstBlockCountBySector(sector)) /
              (mfClassicGetBlockCount(mifareClassicType,
                  isEV1: isMifareClassicEV1));

          update();

          break;
        }
      }
    }
  }

  Future<dynamic> collectHardnestedNonces(int block, int keyType,
      Uint8List knownKey, int targetBlock, int targetKeyType) async {
    NestedNonces nonces = NestedNonces(nonces: []);
    while (true) {
      var collectedNonces = await operation.wait(appState.communicator!
          .getMf1NestedNonces(
              block, keyType, knownKey, targetBlock, targetKeyType,
              level: NTLevel.hard));
      nonces.nonces.addAll(collectedNonces.nonces);
      List info = nonces.getNoncesInfo();
      appState.log!.d(
          "Collected ${nonces.nonces.length} nonces, sum ${info[0]}, num ${info[1]}");

      if (nonces.nonces.isEmpty) {
        return localizations.recovery_old_firmware;
      }

      hardnestedProgress = info[1] / 256;
      state = localizations.hardnested_collecting_nonces(
          (hardnestedProgress! * 256).toInt().toString());
      update();
      if (info[1] == 256) {
        if ([
          0,
          32,
          56,
          64,
          80,
          96,
          104,
          112,
          120,
          128,
          136,
          144,
          152,
          160,
          176,
          192,
          200,
          224,
          256
        ].contains(info[0])) {
          break;
        }

        appState.log!.e("Got wrong sum, trying to collect nonces again...");
        nonces.nonces = [];
      }
    }

    hardnestedProgress = null;
    return nonces;
  }

  void setKeyAsFound(int sector, int keyType, Uint8List key) {
    checkMarks[sector + (keyType * 40)] = ChameleonKeyCheckmark.found;
    validKeys[sector + (keyType * 40)] = key;
    update();
  }

  void setCheckingSector(int sector, int keyType) {
    if (getSectorState(sector, keyType) == ChameleonKeyCheckmark.none) {
      checkMarks[sector + (keyType * 40)] = ChameleonKeyCheckmark.checking;
    }
    update();
  }

  void setMissingSector(int sector, int keyType) {
    if (getSectorState(sector, keyType) == ChameleonKeyCheckmark.checking) {
      checkMarks[sector + (keyType * 40)] = ChameleonKeyCheckmark.none;
      update();
    }
  }

  Uint8List getSectorKey(int sector, int keyType) {
    return validKeys[sector + (keyType * 40)];
  }

  ChameleonKeyCheckmark getSectorState(int sector, int keyType) {
    return checkMarks[sector + (keyType * 40)];
  }
}
