import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/dialogs/dictionary/export.dart';
import 'package:chameleonultragui/gui/menu/pages/mfkey32.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/mfkey32.dart';
import 'package:chameleonultragui/helpers/recovery_operation.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/recovery/recovery.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';

const _uid = 0x9C599B32;
const _noKey = 0xFFFFFFFFFFFFFFFF;

final _random = Random(1);
int _word() => _random.nextInt(1 << 32);

DetectionResult _nonce(int key, {int block = 4, int type = 0x60}) {
  final (nt, nr) = (_word(), _word());
  return DetectionResult(
    block: block,
    type: type,
    isNested: false,
    uid: _uid,
    nt: nt,
    nr: nr,
    ar: mfkey32Response(key, _uid, nt, nr),
  );
}

/// Stands in for the native solver: knows [keys] instead of searching 2^48.
class _Solver {
  final List<int> keys;
  int calls = 0;

  _Solver(this.keys);

  Future<List<int>> call(Mfkey32Dart m, {RecoveryOperation? operation}) async {
    calls++;
    return [
      keys.firstWhere(
        (key) =>
            mfkey32Response(key, m.uid, m.nt0, m.nr0Enc) == m.ar0Enc &&
            mfkey32Response(key, m.uid, m.nt1, m.nr1Enc) == m.ar1Enc,
        orElse: () => _noKey,
      ),
    ];
  }
}

class _Communicator extends ChameleonCommunicator {
  final List<DetectionResult> detections;

  _Communicator(this.detections) : super(Logger(level: Level.off));

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async =>
      ChameleonMessage(
        command: cmd.value,
        status: 0,
        data: switch (cmd) {
          ChameleonCommand.mf1GetDetectionStatus => Uint8List(1),
          ChameleonCommand.mf1GetDetectionCount =>
            u32ToBytes(detections.length),
          ChameleonCommand.mf1GetDetectionResult => Uint8List.fromList([
              for (final item in detections) ...[
                item.block,
                item.type - 0x60,
                for (final word in [item.uid, item.nt, item.nr, item.ar])
                  ...u32ToBytes(word),
              ],
            ]),
          _ => throw StateError('Unexpected $cmd'),
        },
      );
}

Future<void> _open(
  WidgetTester tester,
  List<DetectionResult> detections,
  Future<List<int>> Function(Mfkey32Dart, {RecoveryOperation? operation})
      solver,
) async {
  final app = ChameleonGUIState(SharedPreferencesProvider())
    ..communicator = _Communicator(detections);
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: app,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Mfkey32Menu(solver: solver),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  const keyA = 0xA0A1A2A3A4A5, keyB = 0xB0B1A2A3A4A5, keyC = 0x4D3A99C351DD;

  test('reader response matches the native cipher', () {
    expect(
        mfkey32Response(keyA, 0xF1446BEA, 3614262064, 3177840169), 2189586634);
  });

  test('one call solves a group that shares a key', () async {
    final solver = _Solver([keyA]);
    final results = await recoverMfkey32Keys(
            [for (var i = 0; i < 50; i++) _nonce(keyA)], solver.call)
        .toList();
    expect(results.single.key, keyA);
    expect(solver.calls, 1);
  });

  test('finds every key a reader tried, even if only used twice', () async {
    final solver = _Solver([keyA, keyB, keyC]);
    final results = await recoverMfkey32Keys([
      for (var i = 0; i < 2; i++)
        for (final key in [keyA, keyB, keyC]) _nonce(key),
      for (var i = 0; i < 6; i++) _nonce(keyC),
    ], solver.call)
        .toList();
    expect(results.map((r) => r.key).nonNulls.toSet(), {keyA, keyB, keyC});
    expect(solver.calls, lessThan(12 * 11 / 2));
  });

  test('a false match does not hide the real key', () async {
    // The first pair mixes two keys, and is given a key that fits by chance.
    final solver = _Solver([keyA]);
    var first = true;
    final results = await recoverMfkey32Keys(
        [_nonce(keyA), _nonce(keyB), _nonce(keyA)], (mfkey) async {
      if (!first) return solver.call(mfkey);
      first = false;
      return [keyC];
    }).toList();
    expect(results.map((r) => r.key), contains(keyA));
  });

  test('identical nonces are not solved against each other', () async {
    final solver = _Solver([keyA]);
    final nonce = _nonce(keyA);
    await recoverMfkey32Keys([nonce, nonce, nonce], solver.call).drain<void>();
    expect(solver.calls, 0);
  });

  testWidgets('shows and saves each valid key once', (tester) async {
    // keyA and keyB differ only in their first two bytes.
    final solver = _Solver([keyA, keyB]);
    await _open(
        tester,
        [
          for (var i = 0; i < 10; i++) _nonce(keyA),
          for (var i = 0; i < 3; i++) _nonce(keyB, type: 0x61),
          for (var i = 0; i < 2; i++) _nonce(keyA, block: 8),
          for (var i = 0; i < 3; i++) _nonce(_word(), block: 12),
        ],
        solver.call);
    await tester.tap(find.byType(ElevatedButton));
    await tester.pumpAndSettle();

    expect(find.textContaining('block '), findsNWidgets(2));
    expect(find.text('block 4 key A: A0A1A2A3A4A5'), findsOneWidget);
    expect(find.text('block 4 key B: B0B1A2A3A4A5'), findsOneWidget);
    await tester.tap(find.byType(ElevatedButton).last);
    await tester.pumpAndSettle();
    final export = tester.widget<DictionaryExportMenu>(
      find.byType(DictionaryExportMenu),
    );
    expect(export.keys.map(bytesToHex), ['a0a1a2a3a4a5', 'b0b1a2a3a4a5']);
    expect(export.defaultName, '9C599B32');
  });

  testWidgets('progress never goes back', (tester) async {
    final pending = <Completer<List<int>>>[];
    await _open(
        tester,
        [
          for (final block in [4, 8])
            for (var i = 0; i < 3; i++) _nonce(_word(), block: block),
        ],
        (mfkey, {operation}) => (pending..add(Completer())).last.future);
    await tester.tap(find.byType(ElevatedButton));
    await tester.pump();

    final progress = <double>[];
    for (var i = 0; i < 6; i++) {
      pending[i].complete([_noKey]);
      await tester.pump();
      await tester.pump();
      progress.addAll(
        tester
            .widgetList<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .map((bar) => bar.value!),
      );
    }
    expect(progress, orderedEquals([...progress]..sort()));
    expect(progress.toSet(), hasLength(greaterThan(4)));
    await tester.pumpAndSettle();
  });

  testWidgets('closing the page stops the recovery', (tester) async {
    final pending = Completer<List<int>>();
    var calls = 0;
    await _open(tester, [for (var i = 0; i < 5; i++) _nonce(keyC)], (
      mfkey, {
      operation,
    }) {
      calls++;
      return pending.future;
    });
    await tester.tap(find.byType(ElevatedButton));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    pending.complete([keyC]);
    await tester.pump();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });
}
