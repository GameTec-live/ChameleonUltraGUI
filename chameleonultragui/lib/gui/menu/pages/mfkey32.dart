import 'package:chameleonultragui/gui/component/cancel_recovery.dart';
import 'package:chameleonultragui/helpers/recovery_operation.dart';
import 'package:chameleonultragui/gui/component/error_page.dart';
import 'package:chameleonultragui/gui/menu/dialogs/dictionary/export.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/mfkey32.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/recovery/recovery.dart';
import 'package:chameleonultragui/recovery/recovery.dart' as recovery;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter/services.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

class Mfkey32Menu extends StatefulWidget {
  /// Replaceable, so tests don't need the native library.
  final Future<List<int>> Function(Mfkey32Dart mfkey,
      {RecoveryOperation? operation}) solver;

  const Mfkey32Menu({super.key, this.solver = recovery.mfkey32});

  @override
  Mfkey32MenuState createState() => Mfkey32MenuState();
}

class Mfkey32MenuState extends State<Mfkey32Menu> {
  late final Future<int> detectionCount;

  /// Where each recovered key was first found.
  final Map<int, DetectionResult> keys = {};
  bool loading = false;
  final operation = RecoveryOperation();

  /// Null until the nonces are downloaded and the first pair is checked.
  double? progress;

  @override
  void initState() {
    super.initState();
    detectionCount = getMf1DetectionCount();
  }

  @override
  void dispose() {
    operation.cancel();
    super.dispose();
  }

  Future<int> getMf1DetectionCount() async =>
      context.read<ChameleonGUIState>().communicator!.getMf1DetectionCount();

  Uint8List keyBytes(int key) => u64ToBytes(key).sublist(2, 8);

  String keyHex(int key) => bytesToHex(keyBytes(key)).toUpperCase();

  String uidHex(int uid) => bytesToHex(u32ToBytes(uid)).toUpperCase();

  Future<void> handleMfkeyCalculation() async {
    var appState = context.read<ChameleonGUIState>();

    var count =
        await operation.wait(appState.communicator!.getMf1DetectionCount());
    var detections = await operation.wait(appState.communicator!
        .getMf1DetectionResult(count,
            checkCancelled: operation.checkCancelled));
    // One group per UID, block and key type. A single nonce can't be solved.
    var groups = [
      for (var blocks in detections.values)
        for (var types in blocks.values)
          for (var group in types.values)
            if (group.length > 1) group
    ];

    for (var (index, group) in groups.indexed) {
      var results = recoverMfkey32Keys(
          group,
          (mfkey) =>
              operation.wait(widget.solver(mfkey, operation: operation)));
      await for (var (:key, progress: groupProgress) in results) {
        if (!mounted) return;
        setState(() {
          if (key != null) {
            keys.putIfAbsent(key, () => group.first);
          }
          progress = (index + groupProgress) / groups.length;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;
    return FutureBuilder(
      future: detectionCount,
      builder: (BuildContext context, AsyncSnapshot<int> snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Scaffold(
            appBar: AppBar(
              title: const Text('Mfkey32'),
            ),
            body: const Center(child: CircularProgressIndicator()),
          );
        } else if (snapshot.hasError) {
          return ErrorPage(errorMessage: snapshot.error.toString());
        } else {
          final count = snapshot.requireData;

          return Scaffold(
            appBar: AppBar(
              title: const Text('Mfkey32'),
            ),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    Text(
                      localizations.recover_keys_via("Mfkey32"),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 25.0),
                    loading
                        ? OutlinedButton(
                            onPressed: null,
                            child:
                                Text(localizations.recover_keys_nonce(count)),
                          )
                        : ElevatedButton(
                            onPressed: (count > 0)
                                ? () async {
                                    setState(() {
                                      loading = true;
                                    });
                                    try {
                                      await operation
                                          .run(handleMfkeyCalculation);
                                    } finally {
                                      if (mounted) {
                                        setState(() {
                                          loading = false;
                                          progress = null;
                                        });
                                      }
                                    }
                                  }
                                : null,
                            child:
                                Text(localizations.recover_keys_nonce(count)),
                          ),
                    if (loading) CancelRecovery(operation: operation),
                    const SizedBox(height: 8.0),
                    Visibility(
                      visible: !loading && keys.isNotEmpty,
                      child: ElevatedButton(
                        onPressed: () {
                          showDialog<String>(
                              context: context,
                              builder: (BuildContext context) =>
                                  DictionaryExportMenu(
                                      defaultName: uidHex(keys.values.last.uid),
                                      keys: keys.keys.map(keyBytes).toList()));
                        },
                        child: Text(localizations.save_recovered_keys),
                      ),
                    ),
                    const SizedBox(height: 16.0),
                    Expanded(
                      child: ListView(
                        children: [
                          for (var MapEntry(key: key, value: source)
                              in keys.entries)
                            Row(
                              children: [
                                Text(
                                  uidHex(source.uid),
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(width: 8.0),
                                TextButton(
                                  onPressed: () => Clipboard.setData(
                                      ClipboardData(text: keyHex(key))),
                                  child: Text(
                                    "block ${source.block} key ${source.type == 0x60 ? 'A' : 'B'}: ${keyHex(key)}",
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          loading
                              ? const Center(child: CircularProgressIndicator())
                              : const SizedBox(),
                          loading
                              ? const SizedBox(height: 8.0)
                              : const SizedBox(),
                          loading
                              ? Center(
                                  child:
                                      Text(localizations.recovery_in_progress))
                              : const SizedBox(),
                        ],
                      ),
                    ),
                    if (loading) LinearProgressIndicator(value: progress)
                  ],
                ),
              ),
            ),
          );
        }
      },
    );
  }
}
