import 'package:chameleonultragui/gui/component/active_slot_label.dart';
import 'package:chameleonultragui/gui/component/card_list.dart';
import 'package:chameleonultragui/gui/component/error_page.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/replace.dart';
import 'package:chameleonultragui/gui/menu/dialogs/slot/settings.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/slot_dump.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:provider/provider.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class SlotManagerPage extends StatefulWidget {
  const SlotManagerPage({super.key});

  @override
  SlotManagerPageState createState() => SlotManagerPageState();
}

class SlotManagerPageState extends State<SlotManagerPage> {
  List<SlotTypes> usedSlots = List.generate(
    8,
    (_) => SlotTypes(),
  );

  List<EnabledSlotInfo> enabledSlots = List.generate(
    8,
    (_) => EnabledSlotInfo(),
  );

  List<SlotNames> slotData = List.generate(
    8,
    (_) => SlotNames(),
  );

  int activeSlot = 0;
  int progress = -1;
  int gridPosition = 0;
  bool onlyOneSlot = false;

  /// Pending or finished [loadSlotData]. Not started from [build], as that
  /// would ask the device again on every rebuild.
  late Future<void> slotsLoaded;

  @override
  void initState() {
    super.initState();
    slotsLoaded = loadSlotData();
  }

  Future<void> loadSlotData() async {
    var communicator = context.read<ChameleonGUIState>().communicator!;

    usedSlots = await communicator.getSlotTagTypes();
    enabledSlots = await communicator.getEnabledSlots();
    slotData = await communicator.getSlotTagNames();
    activeSlot = await communicator.getActiveSlot();
  }

  /// Ends an upload and shows what the slots hold now.
  void reloadSlots() {
    if (mounted) {
      setState(() {
        progress = -1;
        // The builder reports errors, but only listens from the next frame on
        slotsLoaded = loadSlotData()..ignore();
      });
    }
  }

  void refreshSlot() {
    if (mounted) {
      reloadSlots();
      context.read<ChameleonGUIState>().changesMade();
    }
  }

  void setUploadState(int progressBar) {
    // The upload goes on when the user leaves the page
    if (mounted) {
      setState(() {
        progress = progressBar;
      });
    }
  }

  Future<void> onTap(CardSave card, AppLocalizations localizations) async {
    var appState = context.read<ChameleonGUIState>();
    var scaffoldMessenger = ScaffoldMessenger.of(context);

    setUploadState(0);

    try {
      await loadCardToSlot(appState.communicator!, gridPosition, card,
          fallbackName: localizations.no_name, onProgress: setUploadState);
    } catch (e) {
      appState.log?.e("Failed to load card to slot: $e");
      scaffoldMessenger.showSnackBar(
          SnackBar(content: Text("${localizations.error}: $e")));
    }

    reloadSlots();
    appState.changesMade();
  }

  Future<String?> cardSelectDialog(BuildContext context) {
    var appState = context.read<ChameleonGUIState>();
    var tags = appState.sharedPreferencesProvider.getCards();

    // Don't allow user to upload more tags while already uploading dump
    if (progress != -1) {
      return Future.value("");
    }

    tags.sort((a, b) => a.name.compareTo(b.name));

    // Disconnecting removes this page but leaves the picker open, so it has to
    // be closed without this page's context.
    var navigator = Navigator.of(context);

    return showSearch<String>(
      context: context,
      delegate: CardSearchDelegate(
          cards: tags,
          onTap: (CardSave card, void Function(BuildContext, String) close,
              AppLocalizations localizations) async {
            close(navigator.context, card.name);
            if (mounted &&
                await confirmSlotReplace(this.context,
                    slot: gridPosition,
                    types: usedSlots[gridPosition],
                    names: slotData[gridPosition],
                    card: card) &&
                mounted) {
              onTap(card, localizations);
            }
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    var appState = context.read<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(localizations.slot_manager),
      ),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            FutureBuilder(
              future: slotsLoaded,
              builder: (BuildContext context, AsyncSnapshot<void> snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting ||
                    progress != -1) {
                  return const Center(child: CircularProgressIndicator());
                } else if (snapshot.hasError) {
                  appState.connector!.performDisconnect();
                  return ErrorPage(errorMessage: snapshot.error.toString());
                } else {
                  return Expanded(
                    child: AlignedGridView.count(
                        padding: const EdgeInsets.all(20),
                        crossAxisCount:
                            MediaQuery.of(context).size.width >= 700 ? 2 : 1,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                        itemCount: 8,
                        itemBuilder: (BuildContext context, int index) {
                          return Container(
                            constraints: const BoxConstraints(
                                maxHeight: 160, minHeight: 100),
                            child: ElevatedButton(
                              onPressed: () {
                                setState(() {
                                  gridPosition = index;
                                });
                                cardSelectDialog(context);
                              },
                              style: ButtonStyle(
                                shape: WidgetStateProperty.all<
                                    RoundedRectangleBorder>(
                                  RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(18.0),
                                  ),
                                ),
                                side: index == activeSlot
                                    ? WidgetStatePropertyAll(BorderSide(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                        width: 3))
                                    : null,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.only(
                                    top: 8.0, left: 8.0, bottom: 6.0),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(Icons.nfc,
                                            color: enabledSlots[index].any()
                                                ? Colors.green
                                                : Colors.deepOrange),
                                        const SizedBox(width: 5),
                                        Expanded(
                                          child: Text(
                                            "${localizations.slot} ${index + 1}",
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (index == activeSlot)
                                          const ActiveSlotLabel(),
                                      ],
                                    ),
                                    const SizedBox(height: 20),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.start,
                                      children: [
                                        const Icon(Icons.credit_card),
                                        const SizedBox(width: 5),
                                        Expanded(
                                            child: Text(
                                          slotContentToString(
                                              slotData[index].hf,
                                              usedSlots[index].hf,
                                              localizations),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ))
                                      ],
                                    ),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.start,
                                            children: [
                                              const Icon(Icons.wifi),
                                              const SizedBox(width: 5),
                                              Expanded(
                                                  child: Text(
                                                slotContentToString(
                                                    slotData[index].lf,
                                                    usedSlots[index].lf,
                                                    localizations),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                softWrap: true,
                                              ))
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: localizations.slot_settings,
                                          onPressed: () {
                                            showDialog(
                                              context: context,
                                              builder: (BuildContext context) {
                                                return SlotSettings(
                                                    slot: index,
                                                    refresh: refreshSlot);
                                              },
                                            );
                                          },
                                          icon: const Icon(Icons.settings),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }),
                  );
                }
              },
            ),
            if (progress != -1) ...[
              const SizedBox(height: 32),
              Text(localizations.uploading_dump),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: LinearProgressIndicator(
                  value: (progress / 100).toDouble(),
                ),
              ),
            ]
          ],
        ),
      ),
    );
  }
}
