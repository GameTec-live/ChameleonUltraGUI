import 'package:chameleonultragui/gui/menu/tools/dictionary_download.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/t55xx/keys.dart';
import 'package:chameleonultragui/helpers/t55xx/write/base.dart';
import 'package:chameleonultragui/helpers/validators.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class T55XXPasswordCleanerMenu extends StatefulWidget {
  const T55XXPasswordCleanerMenu({super.key});

  @override
  T55XXPasswordCleanerMenuState createState() =>
      T55XXPasswordCleanerMenuState();
}

class T55XXPasswordCleanerMenuState extends State<T55XXPasswordCleanerMenu> {
  String? selectedDictionaryId;
  final TextEditingController newKeyController = TextEditingController();
  bool isProcessing = false;

  /// Set by the user while [isProcessing]; the run ends once the current password is done.
  bool cancelRequested = false;
  int currentKeyIndex = 0;
  int totalKeys = 0;
  String? currentKey;

  /// Whether the firmware leaves tags without a password unless asked; null until known.
  /// When true, the tag is left without a password and no new one is needed.
  bool? passwordOptIn;
  bool passwordOptInFailed = false;

  @override
  void initState() {
    super.initState();
    newKeyController.text = t55xxDefaultPassword;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPasswordOptIn());
  }

  Future<void> _loadPasswordOptIn() async {
    var communicator = context.read<ChameleonGUIState>().communicator;
    if (communicator == null) return;
    // A failed check must not fall back to old firmware's behaviour: show it and offer a retry.
    setState(() => passwordOptInFailed = false);
    try {
      var value = await communicator.isT55xxPasswordOptIn();
      if (mounted) setState(() => passwordOptIn = value);
    } catch (_) {
      if (mounted) setState(() => passwordOptInFailed = true);
    }
  }

  @override
  void dispose() {
    newKeyController.dispose();
    super.dispose();
  }

  /// Tries the dictionary's passwords one by one, writing a test ID with each and reading
  /// it back. The firmware accepts several passwords per write, but doesn't say which one
  /// worked, and a long list outlasts the command timeout.
  Future<void> _startPasswordReset() async {
    if (selectedDictionaryId == null) return;

    var appState = context.read<ChameleonGUIState>();
    List<Dictionary> dictionaries =
        appState.sharedPreferencesProvider.getDictionaries(keyLength: 8);
    Dictionary? selectedDictionary =
        dictionaries.where((d) => d.id == selectedDictionaryId).firstOrNull;
    if (selectedDictionary == null) return;

    var localizations = AppLocalizations.of(context)!;
    final communicator = appState.communicator;
    final keys = selectedDictionary.keys;
    final setPassword = passwordOptIn == true ? false : null;
    final newKey = hexToBytes(
        passwordOptIn == true ? t55xxNoPasswordKey : newKeyController.text);
    const targetUID = "DE AD BE EF FF";

    setState(() {
      isProcessing = true;
      cancelRequested = false;
      currentKeyIndex = 0;
      totalKeys = keys.length;
      currentKey = null;
    });

    try {
      if (communicator == null) throw (localizations.device_disconnected);
      if (!await communicator.isReaderDeviceMode()) {
        await communicator.setReaderDeviceMode(true);
        if (!await communicator.isReaderDeviceMode()) {
          throw (localizations.reader_mode_unavailable);
        }
      }
      // On such a tag the first password would look right even if the write failed.
      if (await t55xxReadBack(communicator.readEM410X, targetUID)) {
        throw (localizations.password_reset_test_id_present(targetUID));
      }

      for (final (i, key) in keys.indexed) {
        if (!mounted) return;
        if (cancelRequested) {
          _showResult(localizations.t55xx_password_cleaner,
              localizations.password_reset_cancelled(keys.length, i));
          return;
        }

        setState(() {
          currentKeyIndex = i + 1;
          currentKey = bytesToHexSpace(key);
        });

        // A device connected since then may have other firmware and another tag.
        if (appState.communicator != communicator) {
          throw (localizations.device_disconnected);
        }
        await communicator.writeEM410XtoT55XX(
            hexToBytes(targetUID), newKey, [key],
            setPassword: setPassword);

        if ((await communicator.readEM410X()).toString() == targetUID) {
          _showResult(localizations.password_found,
              localizations.password_reset_success(bytesToHexSpace(key)));
          return;
        }
      }

      _showResult(localizations.password_reset_failed,
          localizations.password_reset_no_match);
    } catch (e) {
      final error = appState.communicator == communicator
          ? e.toString()
          : localizations.device_disconnected;
      _showResult(
          localizations.password_reset_failed,
          currentKeyIndex == 0
              ? error
              : localizations.password_reset_interrupted(
                  error, currentKeyIndex, currentKey!, totalKeys));
    } finally {
      if (mounted) setState(() => isProcessing = false);
    }
  }

  void _cancel() => setState(() => cancelRequested = true);

  void _showResult(String title, String message) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(AppLocalizations.of(context)!.ok),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    var appState = context.watch<ChameleonGUIState>();
    var localizations = AppLocalizations.of(context)!;

    List<Dictionary> dictionaries =
        appState.sharedPreferencesProvider.getDictionaries(keyLength: 8);

    final dialog = AlertDialog(
      title: Text(localizations.t55xx_password_cleaner),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Card(
              color: Colors.orange.withValues(alpha: 0.1),
              child: Padding(
                padding: const EdgeInsets.all(12.0),
                child: Row(
                  children: [
                    const Icon(Icons.warning, color: Colors.orange),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        localizations.t55xx_password_cleaner_warning,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              localizations.select_t55xx_dictionary,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (dictionaries.isEmpty) ...[
              Card(
                color: Colors.red.withValues(alpha: 0.1),
                child: Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(localizations.no_t55xx_dictionaries),
                      const SizedBox(height: 8),
                      ElevatedButton.icon(
                        onPressed: () {
                          showDialog(
                            context: context,
                            builder: (context) =>
                                const DictionaryDownloadMenu(),
                          );
                        },
                        icon: const Icon(Icons.download),
                        label: Text(localizations.download_dictionaries),
                      ),
                    ],
                  ),
                ),
              ),
            ] else ...[
              DropdownButtonFormField<String>(
                initialValue: selectedDictionaryId,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
                hint: Text(localizations.select_t55xx_dictionary),
                items: dictionaries.map((Dictionary dictionary) {
                  return DropdownMenuItem<String>(
                    value: dictionary.id,
                    child: Text(dictionary.name),
                  );
                }).toList(),
                onChanged: isProcessing
                    ? null
                    : (String? newValue) {
                        setState(() {
                          selectedDictionaryId = newValue;
                        });
                      },
              ),
            ],
            const SizedBox(height: 16),
            if (passwordOptInFailed)
              Row(
                children: [
                  Expanded(
                      child: Text(localizations.t55xx_feature_check_failed)),
                  TextButton(
                    onPressed: _loadPasswordOptIn,
                    child: Text(localizations.retry),
                  ),
                ],
              )
            else if (passwordOptIn == true)
              Text(localizations.t55xx_password_cleaner_no_password)
            else ...[
              Text(
                localizations.enter_new_password,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: newKeyController,
                enabled: !isProcessing,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                ),
                inputFormatters: hexFormatter,
                validator: (value) => validateHex(value, localizations,
                    exactBytes: 4, fieldName: localizations.key, required: true),
                onChanged: (value) {
                  setState(() {});
                },
              ),
            ],
            if (isProcessing) ...[
              const SizedBox(height: 16),
              Text(
                localizations.password_reset_progress,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: totalKeys > 0 ? currentKeyIndex / totalKeys : 0,
              ),
              const SizedBox(height: 8),
              Text('$currentKeyIndex / $totalKeys'),
              if (currentKey != null) ...[
                const SizedBox(height: 4),
                Text('${localizations.trying_password}: $currentKey'),
              ],
            ],
          ],
        ),
      ),
      actions: [
        if (isProcessing) ...[
          TextButton(
            onPressed: cancelRequested ? null : _cancel,
            child: Text(localizations.cancel),
          ),
        ] else ...[
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(localizations.cancel),
          ),
          ElevatedButton(
            onPressed: (selectedDictionaryId != null &&
                    passwordOptIn != null &&
                    (passwordOptIn == true ||
                        newKeyController.text.length == 8))
                ? _startPasswordReset
                : null,
            child: Text(localizations.start_password_reset),
          ),
        ],
      ],
    );

    // Closing mid-write would hide whether the tag was reset, so it cancels first.
    return PopScope(
      canPop: !isProcessing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: dialog,
    );
  }
}
