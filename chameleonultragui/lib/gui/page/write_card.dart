import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/gui/component/card_list.dart';
import 'package:chameleonultragui/gui/component/mifare/vanity_sak_checkbox.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/vanity_sak.dart';
import 'package:chameleonultragui/helpers/mifare_classic/write/base.dart';
import 'package:chameleonultragui/helpers/t55xx/write/base.dart';
import 'package:chameleonultragui/helpers/write.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class WriteCardPage extends StatefulWidget {
  const WriteCardPage({super.key});

  @override
  WriteCardPageState createState() => WriteCardPageState();
}

class WriteCardPageState extends State<WriteCardPage> {
  int step = 0;
  int progress = -1;
  bool written = false;
  bool vanitySak = false;
  bool showVanitySak = false;
  bool detecting = false;
  CardSave? card;
  AbstractWriteHelper? baseHelper;
  AbstractWriteHelper? helper;

  Future<String?> cardSelectDialog(BuildContext context) {
    var appState = context.read<ChameleonGUIState>();
    var tags = appState.sharedPreferencesProvider.getCards();

    tags.sort((a, b) => a.name.compareTo(b.name));

    // Disconnecting removes this page but leaves the picker open, so it has to
    // be closed without this page's context.
    var navigator = Navigator.of(context);

    return showSearch<String>(
      context: context,
      delegate: CardSearchDelegate(
          cards: tags,
          onTap: (selectedCard, close, localizations) {
            close(navigator.context, selectedCard.name);
            if (mounted) onTap(selectedCard, localizations);
          }),
    );
  }

  // Doesn't use the reader: the card type is read when writing starts.
  void onTap(CardSave selectedCard, AppLocalizations localizations) {
    var appState = Provider.of<ChameleonGUIState>(context, listen: false);

    setState(() {
      card = selectedCard;
      showVanitySak =
          mfClassicVanitySakVisibleInWrite(selectedCard.tag, selectedCard.data);
      vanitySak = mfClassicVanitySakFromUidHex(selectedCard.uid) ?? false;
      baseHelper = AbstractWriteHelper.getClassByCardType(
          selectedCard.tag, appState, updateState, localizations);
    });

    if (baseHelper != null) {
      setState(() {
        helper = baseHelper!.getAvailableMethods()[0];
      });
    }
  }

  Future<void> ensureReaderMode() async {
    var communicator = context.read<ChameleonGUIState>().communicator!;
    if (!await communicator.isReaderDeviceMode()) {
      await communicator.setReaderDeviceMode(true);
    }
  }

  Future<void> detectMagicType() async {
    var appState = Provider.of<ChameleonGUIState>(context, listen: false);
    var scaffoldMessenger = ScaffoldMessenger.of(context);
    var localizations = AppLocalizations.of(context)!;
    setState(() {
      detecting = true;
    });

    try {
      await _detectMagicType();
    } catch (e) {
      // e.g. the reader timed out or was disconnected
      appState.log?.e("Failed to detect Magic card type: $e");
      if (!mounted) return;
      scaffoldMessenger.hideCurrentSnackBar();
      scaffoldMessenger.showSnackBar(SnackBar(
        content: Text('${localizations.error}: $e'),
        action: SnackBarAction(
          label: localizations.close,
          onPressed: () {},
        ),
      ));
    } finally {
      if (mounted) {
        setState(() {
          detecting = false;
        });
      }
    }
  }

  Future<void> _detectMagicType() async {
    var appState = Provider.of<ChameleonGUIState>(context, listen: false);
    var scaffoldMessenger = ScaffoldMessenger.of(context);
    var localizations = AppLocalizations.of(context)!;

    await ensureReaderMode();

    for (final magicHelper in baseHelper!.getAvailableMethods()) {
      if (!mounted) return; // left the page, stop probing
      if (await magicHelper.isMagic(card)) {
        setState(() {
          helper = magicHelper;
        });

        try {
          await helper?.getCardType();
        } catch (_) {
          await helper?.getCardType();
        }
        if (!mounted) return;

        appState.log?.i("Detected Magic card type: ${magicHelper.name}");
        scaffoldMessenger.hideCurrentSnackBar();
        var snackBar = SnackBar(
          content: Text(
              '${localizations.detected_magic_card_type}: ${helper!.name}'),
          action: SnackBarAction(
            label: localizations.close,
            onPressed: () {},
          ),
        );

        scaffoldMessenger.showSnackBar(snackBar);
        return;
      }
    }

    if (!mounted) return;
    var snackBar = SnackBar(
      content: Text(localizations.failed_to_detect_magic_card_type),
      action: SnackBarAction(
        label: localizations.close,
        onPressed: () {},
      ),
    );

    scaffoldMessenger.showSnackBar(snackBar);
  }

  void updateState() {
    setState(() {
      helper = helper;
    });
  }

  void updateProgress(int writeProgress) {
    if (!mounted) return;
    setState(() {
      progress = writeProgress;
    });
  }

  Future<void> writeCard() async {
    // Deep links must not switch pages (and dispose this one) mid-write.
    var appState = Provider.of<ChameleonGUIState>(context, listen: false);
    appState.writeInProgress = true;
    try {
      await _writeCard();
    } finally {
      appState.writeInProgress = false;
    }
  }

  Future<void> _writeCard() async {
    var scaffoldMessenger = ScaffoldMessenger.of(context);
    var localizations = AppLocalizations.of(context)!;
    SnackBar snackBar;
    bool success = false;
    updateProgress(0);

    try {
      await ensureReaderMode();

      if (helper is BaseMifareClassicWriteHelper) {
        (helper as BaseMifareClassicWriteHelper).vanitySak = vanitySak;
      }
      // The card may not have been on the reader when the dump was picked, and
      // a method picked from the dropdown hasn't read it at all
      await helper!.getCardType();
      if (!mounted) return; // left the page, don't start writing
      success = await helper!.writeData(card!, updateProgress);
    } catch (_) {
      // e.g. the reader timed out, report it as a failed write
    }

    if (!mounted) return;
    if (success) {
      snackBar = SnackBar(
        content: Text(localizations.magic_success_write),
        action: SnackBarAction(
          label: localizations.close,
          onPressed: () {},
        ),
      );
    } else {
      snackBar = SnackBar(
        content: Text(helper is BaseT55XXCardHelper
            ? localizations.t55xx_failed_write(localizations.magic_failed_write,
                localizations.tools, localizations.t55xx_password_cleaner)
            : localizations.magic_failed_write),
        // The T55xx message is longer; give it time to be read.
        duration: helper is BaseT55XXCardHelper
            ? const Duration(seconds: 8)
            : const Duration(seconds: 4),
        action: SnackBarAction(
          label: localizations.close,
          onPressed: () {},
        ),
      );
    }

    scaffoldMessenger.hideCurrentSnackBar();
    scaffoldMessenger.showSnackBar(snackBar);

    setState(() {
      written = true;
    });

    updateProgress(-1);
  }

  void onStepContinue() async {
    var localizations = AppLocalizations.of(context)!;
    var scaffoldMessenger = ScaffoldMessenger.of(context);
    var appState = Provider.of<ChameleonGUIState>(context, listen: false);

    if (appState.connector!.device == ChameleonDevice.lite) {
      showDialog<String>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text(localizations.no_supported),
          content: Text(localizations.lite_no_read,
              style: const TextStyle(fontWeight: FontWeight.bold)),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context, localizations.ok),
              child: Text(localizations.ok),
            ),
          ],
        ),
      );

      return;
    }

    if (step != 2) {
      if (step == 1) {
        await helper?.reset();
      }
      setState(() {
        step++;
      });
    } else if (helper != null && helper!.isReady() && progress == -1) {
      SnackBar snackBar;
      updateProgress(0);

      try {
        await ensureReaderMode();

        // isCompatible is also false when there's no card, so say that instead
        if (helper is BaseMifareClassicWriteHelper &&
            await appState.communicator!.scan14443aTag() == null) {
          snackBar = SnackBar(
            content: Text(localizations.no_card_found),
            action: SnackBarAction(
              label: localizations.close,
              onPressed: () {},
            ),
          );

          scaffoldMessenger.hideCurrentSnackBar();
          scaffoldMessenger.showSnackBar(snackBar);
        } else if (!await helper!.isCompatible(card!)) {
          snackBar = SnackBar(
            content: Text(localizations.magic_incompatible_card),
            action: SnackBarAction(
              label: localizations.continue_anyway,
              onPressed: () async {
                await writeCard();
              },
            ),
          );

          scaffoldMessenger.hideCurrentSnackBar();
          scaffoldMessenger.showSnackBar(snackBar);
        } else {
          await writeCard();
        }
      } catch (_) {
        // e.g. the reader timed out
        if (!mounted) return;
        snackBar = SnackBar(
          content: Text(localizations.magic_failed_write),
          action: SnackBarAction(
            label: localizations.close,
            onPressed: () {},
          ),
        );

        scaffoldMessenger.hideCurrentSnackBar();
        scaffoldMessenger.showSnackBar(snackBar);
      }

      updateProgress(-1);
    }
  }

  void onStepBack() async {
    setState(() {
      written = false;
      step--;
    });

    if (step == 1) {
      await helper?.reset();
    }
  }

  void onStepReset() async {
    setState(() {
      written = false;
      step = 0;
    });
  }

  List<Widget> createButtonsForStep(ControlsDetails details, int step) {
    var localizations = AppLocalizations.of(context)!;
    List<Widget> widgets = [];

    if (written) {
      widgets.add(TextButton(
        onPressed: (progress == -1) ? onStepContinue : null,
        child: Text(localizations.write_again),
      ));

      widgets.add(TextButton(
        onPressed: (progress == -1) ? onStepReset : null,
        child: Text(localizations.reset),
      ));
    } else {
      if (step == 0 || step == 1) {
        widgets.add(TextButton(
          onPressed:
              (step == 0 && card == null ||
                      step == 1 && (baseHelper == null || detecting))
                  ? null
                  : onStepContinue,
          child: Text(localizations.next),
        ));
      }

      if (step == 2) {
        widgets.add(TextButton(
          onPressed: (helper != null && helper!.isReady() && progress == -1)
              ? onStepContinue
              : null,
          child: Text(localizations.write_data_to_magic_card),
        ));
      }

      if (step != 0) {
        widgets.add(TextButton(
          onPressed: detecting ? null : onStepBack,
          child: Text(localizations.back),
        ));
      }
    }

    return widgets;
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;
    var typeLocalization = {
      'gen1': localizations.gen1,
      'gen2': localizations.gen2,
      'gen3': localizations.gen3,
      't55xx': localizations.t55xx,
    };

    return Scaffold(
      appBar: AppBar(
        title: Text(localizations.write_card),
      ),
      body: SingleChildScrollView(
          child: Center(
              child: Stepper(
        physics: const ClampingScrollPhysics(),
        controlsBuilder: (BuildContext context, ControlsDetails details) {
          return Column(children: [
            const SizedBox(height: 8),
            Row(
              children: createButtonsForStep(details, step),
            )
          ]);
        },
        currentStep: step,
        steps: [
          Step(
            title: Text(localizations.select_saved_card_to_write),
            subtitle: step > 0 && card != null ? Text(card!.name) : null,
            content: Card(
              child: Column(
                children: [
                  ListTile(
                    title: Row(children: [
                      FilterChip(
                        onSelected: (bool selected) {
                          cardSelectDialog(context);
                        },
                        avatar: (card != null)
                            ? CircleAvatar(
                                backgroundColor: Colors.transparent,
                                child: Icon(
                                    (chameleonTagToFrequency(card!.tag) ==
                                            TagFrequency.hf)
                                        ? Icons.credit_card
                                        : Icons.wifi,
                                    color: card!.color),
                              )
                            : null,
                        label: Text((card != null)
                            ? card!.name
                            : localizations.select_saved_card),
                      )
                    ]),
                  ),
                  if (showVanitySak)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: VanitySakCheckbox(
                          value: vanitySak,
                          onChanged: (v) => setState(() => vanitySak = v!)),
                    ),
                ],
              ),
            ),
            isActive: step >= 1,
          ),
          Step(
            title: Text(localizations.select_magic_card),
            subtitle: step > 1 && helper != null
                ? Text(typeLocalization[helper!.name]!)
                : null,
            content: Card(
              child: ListTile(
                title: (baseHelper != null)
                    ? Wrap(
                        direction: Axis.horizontal,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                            DropdownButton<AbstractWriteHelper>(
                              value: helper,
                              items: baseHelper!
                                  .getAvailableMethods()
                                  .map<DropdownMenuItem<AbstractWriteHelper>>(
                                      (AbstractWriteHelper helperClass) {
                                return DropdownMenuItem<AbstractWriteHelper>(
                                  value: helperClass,
                                  child:
                                      Text(typeLocalization[helperClass.name]!),
                                );
                              }).toList(),
                              onChanged: (AbstractWriteHelper? helperClass) {
                                setState(() {
                                  helper = helperClass;
                                });
                              },
                            ),
                            const SizedBox(width: 8),
                            if (baseHelper!.autoDetect)
                              TextButton(
                                onPressed: detecting ? null : detectMagicType,
                                child:
                                    Text(localizations.auto_detect_magic_card),
                              ),
                            if (detecting)
                              const SizedBox.square(
                                dimension: 20,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                          ])
                    : Text(localizations.writing_is_not_yet_supported),
              ),
            ),
            isActive: step >= 2,
          ),
          Step(
            title: Text(localizations.write_data_to_magic_card),
            content: Card(
              child: ListTile(
                title: (progress == -1)
                    ? (helper != null && helper!.isReady())
                        ? (helper != null &&
                                helper!.getFailedBlocks().isNotEmpty)
                            ? Text(
                                "${localizations.otp_magic_warning(localizations.write_data_to_magic_card)} ${localizations.some_blocks_failed_to_write}: ${helper!.getFailedBlocks().join(", ")}")
                            : Column(children: [
                                Text(localizations.otp_magic_warning(
                                    localizations.write_data_to_magic_card)),
                                const SizedBox(height: 8),
                                Text(localizations.keep_stable_warning,
                                    style: const TextStyle(
                                        color: Colors.orange,
                                        fontWeight: FontWeight.bold))
                              ])
                        : (helper != null && helper!.writeWidgetSupported())
                            ? helper!.getWriteWidget(context, setState)
                            : Text(localizations.error)
                    : LinearProgressIndicator(value: progress.toDouble() / 100),
              ),
            ),
            isActive: step >= 3,
          ),
        ],
      ))),
    );
  }
}
