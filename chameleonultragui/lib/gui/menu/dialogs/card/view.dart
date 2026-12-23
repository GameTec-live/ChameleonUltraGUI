import 'package:chameleonultragui/helpers/sl1_card_save.dart';
import 'package:chameleonultragui/gui/menu/dialogs/card/edit.dart';
import 'package:chameleonultragui/gui/menu/dialogs/dictionary/export.dart';
import 'package:chameleonultragui/gui/menu/pages/dump_editor.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/helpers/mifare_ultralight/general.dart';
import 'package:flutter/material.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:provider/provider.dart';
import 'package:chameleonultragui/main.dart';
import 'package:flutter/services.dart';
import 'package:chameleonultragui/gui/menu/dialogs/confirm_delete.dart';
import 'package:uuid/uuid.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class CardViewMenu extends StatefulWidget {
  final CardSave tagSave;
  final Future<void> Function(CardSave card) onMove;

  const CardViewMenu({
    super.key,
    required this.tagSave,
    required this.onMove,
  });

  @override
  CardViewMenuState createState() => CardViewMenuState();
}

class CardViewMenuState extends State<CardViewMenu> {
  late CardSave currentSavedCard;
  String uid = '';

  @override
  void initState() {
    super.initState();
    currentSavedCard = widget.tagSave;
    if (chameleonTagToFrequency(currentSavedCard.tag) == TagFrequency.lf) {
      LFCard card =
          getLFCardFromUID(currentSavedCard.tag, currentSavedCard.uid);
      uid = card.toViewableString();
    } else {
      uid = currentSavedCard.uid;
    }
  }

  void _refreshCardData() {
    var appState = context.read<ChameleonGUIState>();
    var cards = appState.sharedPreferencesProvider.getCards();
    var updatedCard = cards.firstWhere(
      (card) => card.id == widget.tagSave.id,
      orElse: () => widget.tagSave,
    );

    if (chameleonTagToFrequency(updatedCard.tag) == TagFrequency.lf) {
      LFCard card = getLFCardFromUID(updatedCard.tag, updatedCard.uid);
      uid = card.toViewableString();
    } else {
      uid = updatedCard.uid;
    }

    setState(() {
      currentSavedCard = updatedCard;
    });
  }

  @override
  Widget build(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;
    var appState = context.watch<ChameleonGUIState>();
    final coverageBlocks =
        currentSavedCard.sl1Profile?.json['classic']['blocks'] as List?;
    final dictionaryKeys = isMifareClassic(currentSavedCard.tag)
        ? mfClassicGetKeysFromCard(currentSavedCard)
        : <Uint8List>[];
    final ioProxCard = currentSavedCard.tag == TagType.ioProx &&
            hexToBytes(currentSavedCard.uid).length >= 4
        ? IoProxCard.fromUID(currentSavedCard.uid)
        : null;

    return AlertDialog(
      title: Text(currentSavedCard.name,
          maxLines: 3, overflow: TextOverflow.ellipsis),
      content: SingleChildScrollView(
          child: Column(
        mainAxisAlignment: MainAxisAlignment.start,
        children: [
            if (coverageBlocks != null)
              ExpansionTile(
                title: Text(localizations.card_read_details),
                children: [
                  Text(
                    localizations.classic_coverage_summary(
                      coverageBlocks.where((b) => !(b['data'] as String).contains('?')).length,
                      coverageBlocks.length,
                    ),
                  ),
                ],
              ),
            Row(
            children: [
              Expanded(
                child: Text(
                  "${localizations.uid}: ${ioProxCard == null ? uid : currentSavedCard.uid}",
                  softWrap: true,
                  overflow: TextOverflow.visible,
                ),
              ),
              IconButton(
                tooltip: localizations.copy_field(localizations.uid),
                onPressed: () async {
                  ClipboardData data =
                      ClipboardData(text: currentSavedCard.uid);
                  await Clipboard.setData(data);
                },
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  "${localizations.tag_type}: ${chameleonTagToString(currentSavedCard.tag, localizations)}",
                  softWrap: true,
                  overflow: TextOverflow.visible,
                ),
              ),
              IconButton(
                tooltip: localizations.copy_field(localizations.tag_type),
                onPressed: () async {
                  ClipboardData data = ClipboardData(
                      text: chameleonTagToString(
                          currentSavedCard.tag, localizations));
                  await Clipboard.setData(data);
                },
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
          if (ioProxCard != null)
            for (final field in [
              (localizations.version, ioProxCard.version),
              (localizations.facility_code, ioProxCard.facilityCode),
              (localizations.card_number, ioProxCard.cardNumber),
            ])
              Row(children: [
                Expanded(child: Text('${field.$1}: ${field.$2}')),
                IconButton(
                  tooltip: localizations.copy_field(field.$1),
                  onPressed: () => Clipboard.setData(
                      ClipboardData(text: field.$2.toString())),
                  icon: const Icon(Icons.copy),
                ),
              ]),
          if (chameleonTagToFrequency(currentSavedCard.tag) ==
              TagFrequency.hf) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    "${localizations.sak}: ${bytesToHex(u8ToBytes(currentSavedCard.sak))}",
                    softWrap: true,
                    overflow: TextOverflow.visible,
                  ),
                ),
                IconButton(
                  tooltip: localizations.copy_field(localizations.sak),
                  onPressed: () async {
                    ClipboardData data = ClipboardData(
                        text: currentSavedCard.sak == 0
                            ? localizations.unavailable
                            : bytesToHex(u8ToBytes(currentSavedCard.sak)));
                    await Clipboard.setData(data);
                  },
                  icon: const Icon(Icons.copy),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    "${localizations.atqa}: ${currentSavedCard.atqa.isNotEmpty ? bytesToHexSpace(currentSavedCard.atqa) : localizations.unavailable}",
                    softWrap: true,
                    overflow: TextOverflow.visible,
                  ),
                ),
                IconButton(
                  tooltip: localizations.copy_field(localizations.atqa),
                  onPressed: () async {
                    ClipboardData data = ClipboardData(
                        text: currentSavedCard.atqa.isNotEmpty
                            ? bytesToHex(currentSavedCard.atqa)
                            : localizations.unavailable);
                    await Clipboard.setData(data);
                  },
                  icon: const Icon(Icons.copy),
                ),
              ],
            ),
            if (isMifareClassic(currentSavedCard.tag))
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(height: 8),
                  ElevatedButton(
                      onPressed: dictionaryKeys.isNotEmpty
                          ? () async {
                              await showDialog(
                                context: context,
                                builder: (BuildContext context) {
                                  return DictionaryExportMenu(
                                      keys: dictionaryKeys);
                                },
                              );
                            }
                          : null,
                      child: Text(localizations.export_to_dictionary)),
                ],
              ),
            if (isMifareUltralight(currentSavedCard.tag))
              Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        "${localizations.ultralight_version}: ${currentSavedCard.extraData.ultralightVersion.isNotEmpty ? bytesToHexSpace(currentSavedCard.extraData.ultralightVersion) : localizations.unavailable}",
                        softWrap: true,
                        overflow: TextOverflow.visible,
                      ),
                    ),
                    IconButton(
                      tooltip: localizations.copy_field(
                          localizations.ultralight_version),
                      onPressed: () async {
                        ClipboardData data = ClipboardData(
                            text: currentSavedCard
                                    .extraData.ultralightVersion.isNotEmpty
                                ? bytesToHexSpace(currentSavedCard
                                    .extraData.ultralightVersion)
                                : localizations.unavailable);
                        await Clipboard.setData(data);
                      },
                      icon: const Icon(Icons.copy),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        "${localizations.ultralight_signature}: ${currentSavedCard.extraData.ultralightSignature.isNotEmpty ? bytesToHexSpace(currentSavedCard.extraData.ultralightSignature) : localizations.unavailable}",
                        softWrap: true,
                        overflow: TextOverflow.visible,
                      ),
                    ),
                    IconButton(
                      tooltip: localizations.copy_field(
                          localizations.ultralight_signature),
                      onPressed: () async {
                        ClipboardData data = ClipboardData(
                            text: currentSavedCard
                                    .extraData.ultralightSignature.isNotEmpty
                                ? bytesToHexSpace(currentSavedCard
                                    .extraData.ultralightSignature)
                                : localizations.unavailable);
                        await Clipboard.setData(data);
                      },
                      icon: const Icon(Icons.copy),
                    ),
                  ],
                ),
              ])
          ],
        ],
      )),
      actions: [
        Wrap(
            spacing: 4,
            runSpacing: 4,
            alignment: WrapAlignment.end,
            children: [
              IconButton(
                tooltip: localizations.move_card,
                onPressed: () async {
                  await widget.onMove(currentSavedCard);
                  _refreshCardData();
                },
                icon: const Icon(Icons.drive_file_move_outline),
              ),
              IconButton(
                tooltip: localizations.edit_card,
                onPressed: () async {
                  await showDialog(
                    context: context,
                    builder: (BuildContext context) {
                      return CardEditMenu(tagSave: currentSavedCard);
                    },
                  );
                  _refreshCardData();
                },
                icon: const Icon(Icons.edit),
              ),
              IconButton(
                tooltip: localizations.duplicate_card,
                onPressed: () {
                  var cards = appState.sharedPreferencesProvider.getCards();
                  var duplicate = CardSave.fromJson(currentSavedCard.toJson());
                  duplicate.id = const Uuid().v4();
                  duplicate.name =
                      "${currentSavedCard.name} (${localizations.copy})";
                  cards.add(duplicate);
                  appState.sharedPreferencesProvider.setCards(cards);
                  appState.changesMade();
                  Navigator.pop(context);
                },
                icon: const Icon(Icons.copy_all),
              ),
              if (isMifareClassic(currentSavedCard.tag) ||
                  isMifareUltralight(currentSavedCard.tag))
                IconButton(
                  tooltip: localizations.dump_editor,
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => DumpEditor(
                          cardSave: currentSavedCard,
                          onSave: (dumpData) {
                            // Update card data
                            var updatedCard = CardSave(
                            sl1Profile: currentSavedCard.sl1Profile,
                            nativeClassicCoverage:
                                currentSavedCard.nativeClassicCoverage,
                            id: currentSavedCard.id,
                              uid: currentSavedCard.uid,
                              sak: currentSavedCard.sak,
                              atqa: currentSavedCard.atqa,
                              name: currentSavedCard.name,
                              tag: currentSavedCard.tag,
                              data: dumpData,
                              ats: currentSavedCard.ats,
                              extraData: currentSavedCard.extraData,
                              folderId: currentSavedCard.folderId,
                              color: currentSavedCard.color,
                          );

                          reconcileSl1(
                            updatedCard,
                            memoryChanged: !classicBlockListsEqual(
                              currentSavedCard.data,
                              dumpData,
                            ),
                          );

                          reconcileNativeClassicCoverage(
                            updatedCard,
                            previous: currentSavedCard,
                          );

                            // Update the card in storage
                            var cards =
                                appState.sharedPreferencesProvider.getCards();
                            for (int i = 0; i < cards.length; i++) {
                              if (cards[i].id == currentSavedCard.id) {
                                cards[i] = updatedCard;
                                break;
                              }
                            }
                            appState.sharedPreferencesProvider.setCards(cards);
                            appState.changesMade();
                            Navigator.pop(
                                context); // Close the card view dialog
                          },
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.edit_document),
                ),
              IconButton(
                tooltip: localizations.export,
                onPressed: () async {
                  await showDialog(
                    context: context,
                    builder: (BuildContext context) {
                      return AlertDialog(
                        title: Text(localizations.select_save_format),
                        actions: [
                          if (isMifareClassic(currentSavedCard.tag))
                            ElevatedButton(
                              onPressed: () async {
                              final exported = await saveTag(currentSavedCard, context, true);
                                if (exported && context.mounted) {
                                  Navigator.pop(context);
                                }
                              },
                              child: Text(localizations.save_as(".bin")),
                            ),
                          ElevatedButton(
                            onPressed: () async {
                            final exported = await saveTag(currentSavedCard, context, false);
                              if (exported && context.mounted) {
                                Navigator.pop(context);
                              }
                            },
                            child: Text(localizations.save_as(".json")),
                          ),
                        ],
                      );
                    },
                  );
                  if (context.mounted) {
                    Navigator.pop(context);
                  }
                },
                icon: const Icon(Icons.download_rounded),
              ),
              IconButton(
                tooltip: localizations.delete,
                onPressed: () async {
                  if (appState.sharedPreferencesProvider.getConfirmDelete() ==
                      true) {
                    var confirm = await showDialog(
                      context: context,
                      builder: (BuildContext context) {
                        return ConfirmDeletionMenu(
                            thingBeingDeleted: currentSavedCard.name);
                      },
                    );

                    if (confirm != true) {
                      return;
                    }
                  }
                  var tags = appState.sharedPreferencesProvider.getCards();
                  List<CardSave> output = [];
                  for (var tagTest in tags) {
                    if (tagTest.id != currentSavedCard.id) {
                      output.add(tagTest);
                    }
                  }
                  appState.sharedPreferencesProvider.setCards(output);
                  appState.changesMade();
                  if (context.mounted) {
                    Navigator.pop(context);
                  }
                },
                icon: const Icon(Icons.delete_outline),
              ),
              ElevatedButton(
                onPressed: () {
                  Navigator.pop(context);
                },
                child: Text(localizations.ok),
              ),
            ]),
      ],
    );
  }
}
