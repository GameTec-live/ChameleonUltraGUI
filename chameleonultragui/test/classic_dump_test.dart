import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/component/mifare/classic.dart';
import 'package:chameleonultragui/gui/page/read_card.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/helpers/mifare_classic/recovery.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _uid = '11 22 33 44';

/// A 1K card where every readable block is filled with 0xAB.
class _Card extends ChameleonCommunicator {
  _Card() : super(Logger(level: Level.off));

  /// Blocks no key may read.
  Set<int> aclBlocked = {};

  /// Blocks read before the card is swapped for [replacementUid] (null: none).
  int? blocksUntilRemoved;
  String? replacementUid;
  int reads = 0;
  int scans = 0;

  bool get _removed => reads > (blocksUntilRemoved ?? reads);

  @override
  Future<Uint8List> mf1ReadBlock(int block, int keyType, Uint8List key) async {
    reads++;
    return _removed || aclBlocked.contains(block)
        ? Uint8List(0)
        : Uint8List.fromList(List.filled(16, 0xAB));
  }

  @override
  Future<CardData?> scan14443aTag() async {
    scans++;
    final uid = _removed ? replacementUid : _uid;
    return uid == null
        ? null
        : CardData(
            uid: hexToBytes(uid),
            sak: 8,
            atqa: hexToBytes('0400'),
            ats: Uint8List(0));
  }
}

Future<MifareClassicRecovery> _recovery(_Card card, {bool keyB = true}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = SharedPreferencesProvider();
  await preferences.load();
  final recovery = MifareClassicRecovery(
    appState: ChameleonGUIState(preferences)
      ..communicator = card
      ..log = Logger(level: Level.off),
    update: () {},
    localizations: await AppLocalizations.delegate.load(const Locale('en')),
    mifareClassicType: MifareClassicType.m1k,
  );
  for (var sector = 0; sector < 16; sector++) {
    recovery.setKeyAsFound(sector, 0, hexToBytes('FFFFFFFFFFFF'));
    if (keyB) recovery.setKeyAsFound(sector, 1, hexToBytes('A0A1A2A3A4A5'));
  }
  return recovery;
}

void main() {
  test('a readable card is dumped without presence checks', () async {
    final card = _Card();
    final recovery = await _recovery(card);
    await recovery.dumpData(uid: _uid);
    expect(recovery.cardData.take(64), everyElement(contains(0xAB)));
    expect(card.reads, 64);
    expect(card.scans, 0);
  });

  for (final keyB in [true, false]) {
    group(keyB ? 'with both keys' : 'with key A only', () {
      test('an ACL-protected block is zero-filled', () async {
        final card = _Card()..aclBlocked = {5};
        final recovery = await _recovery(card, keyB: keyB);
        await recovery.dumpData(uid: _uid);
        expect(recovery.cardData[5], Uint8List(16));
        expect(recovery.cardData[6], contains(0xAB));
        expect(recovery.cardData[63], contains(0xAB));
        expect(card.scans, 1);
      });

      test('a removed card fails the dump', () async {
        final card = _Card()..blocksUntilRemoved = 10;
        final recovery = await _recovery(card, keyB: keyB);
        await expectLater(recovery.dumpData(uid: _uid), throwsStateError);
        expect(recovery.cardData[10], isEmpty);
      });
    });
  }

  test('a swapped card fails the dump', () async {
    final card = _Card()
      ..blocksUntilRemoved = 10
      ..replacementUid = '55 66 77 88';
    final recovery = await _recovery(card);
    await expectLater(recovery.dumpData(uid: _uid), throwsStateError);
  });

  for (final (button, state) in [
    ('Dump card', MifareClassicState.dump),
    ('Dump partial data', MifareClassicState.recovery),
  ]) {
    testWidgets('"$button" reports a removed card and can be retried',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final card = _Card()..blocksUntilRemoved = 10;
      final recovery = await _recovery(card);
      final info = MifareClassicInfo(type: MifareClassicType.m1k, state: state)
        ..recovery = recovery;
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: recovery.appState,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: MifareClassicHelper(
                hfInfo: HFCardInfo()..uid = _uid, mfcInfo: info),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      final error = find.text(recovery.localizations.recovery_error_dump_data);
      expect(error, findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(info.state, state);

      card.blocksUntilRemoved = null;
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(error, findsNothing);
      expect(info.state, MifareClassicState.save);
      expect(recovery.cardData.take(64), everyElement(contains(0xAB)));
    });
  }
}
