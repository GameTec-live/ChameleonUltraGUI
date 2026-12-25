import 'dart:async';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/menu/tools/t55xx_password_cleaner.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A Chameleon with opt-in passwords and a protected tag on it. Like the firmware, it
/// answers LF commands with a status and no data unless it is in reader mode.
class _Device extends ChameleonCommunicator {
  _Device({this.password = '33333333', this.lite = false, this.uid})
    : super(Logger(level: Level.off));

  final String password;
  final bool lite;
  String? uid;
  bool reader = false;

  /// Old keys of the write requests, in order.
  final tried = <String>[];

  /// Runs before a write is answered, to fail it or hold it back.
  Future<void> Function(int attempt)? onWrite;

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    ChameleonMessage reply(int status, [List<int> data = const []]) =>
        ChameleonMessage(
          command: cmd.value,
          status: status,
          data: Uint8List.fromList(data),
        );

    switch (cmd) {
      case ChameleonCommand.getDeviceCapabilities:
        final feature = ChameleonCommand.getT55xxWriteFeatures.value;
        return reply(0x68, [feature >> 8, feature & 0xFF]);
      case ChameleonCommand.getT55xxWriteFeatures:
        return reply(0x68, [1]);
      case ChameleonCommand.getDeviceMode:
        return reply(0x68, [reader ? 1 : 0]);
      case ChameleonCommand.changeDeviceMode:
        if (lite) return reply(0x69);
        reader = data!.single == 1;
        return reply(0x68);
      case ChameleonCommand.writeEM410XtoT5577:
        // UID, new key, exactly one old key, "no password" flag.
        expect(data, hasLength(5 + 4 + 4 + 1));
        final key = bytesToHex(data!.sublist(9, 13));
        tried.add(key);
        await onWrite?.call(tried.length);
        if (!reader) return reply(0x66);
        if (key == password) uid = bytesToHex(data.sublist(0, 5));
        return reply(0x40);
      case ChameleonCommand.scanEM410Xtag:
        if (!reader) return reply(0x66);
        if (uid == null) return reply(0x41);
        return reply(0x40, [
          TagType.em410X.value >> 8,
          TagType.em410X.value & 0xFF,
          ...hexToBytes(uid!),
        ]);
      default:
        throw StateError('Unexpected command $cmd');
    }
  }
}

void main() {
  late ChameleonGUIState state;

  Future<void> start(WidgetTester tester, _Device device) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = SharedPreferencesProvider();
    await preferences.load();
    preferences.setDictionaries([
      Dictionary(
        name: 'Passwords',
        keyLength: 8,
        keys: [
          '11111111',
          '22222222',
          '33333333',
          '44444444',
        ].map(hexToBytes).toList(),
      ),
    ]);
    state = ChameleonGUIState(preferences)..communicator = device;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const T55XXPasswordCleanerMenu(),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Passwords').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start password reset'));
    // Lets the read before the first password finish its retries.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('switches to reader mode and stops at the password that works', (
    tester,
  ) async {
    final device = _Device();
    await start(tester, device);
    await tester.pumpAndSettle();

    expect(device.tried, ['11111111', '22222222', '33333333']);
    expect(find.text('Previous password was: 33 33 33 33'), findsOneWidget);
  });

  testWidgets('says so when no password works', (tester) async {
    final device = _Device(password: 'AABBCCDD');
    await start(tester, device);
    await tester.pumpAndSettle();

    expect(device.tried, hasLength(4));
    expect(find.textContaining('None of the password'), findsOneWidget);
  });

  testWidgets('tries nothing on a device without reader mode', (tester) async {
    final device = _Device(lite: true);
    await start(tester, device);
    await tester.pumpAndSettle();

    expect(device.tried, isEmpty);
    expect(find.textContaining('reader mode'), findsOneWidget);
  });

  testWidgets('does not take a tag that already has the test ID as a success', (
    tester,
  ) async {
    final device = _Device(uid: 'DEADBEEFFF');
    await start(tester, device);
    await tester.pumpAndSettle();

    expect(device.tried, isEmpty);
    expect(find.textContaining('Previous password was'), findsNothing);
    expect(find.textContaining('DE AD BE EF FF'), findsOneWidget);
  });

  testWidgets('stops at the first error and shows it', (tester) async {
    final device = _Device();
    device.onWrite = (attempt) async {
      if (attempt == 2) throw TimeoutException('No reply');
    };
    await start(tester, device);
    await tester.pumpAndSettle();

    expect(device.tried, ['11111111', '22222222']);
    expect(
      find.textContaining('password 2 of 4 (22 22 22 22)'),
      findsOneWidget,
    );
    expect(find.textContaining('No reply'), findsOneWidget);
    expect(find.textContaining('None of the password'), findsNothing);
  });

  testWidgets('stops when the device disconnects, even if another connects', (
    tester,
  ) async {
    final device = _Device();
    final next = _Device();
    device.onWrite = (_) async => state.communicator = next;
    await start(tester, device);
    await tester.pumpAndSettle();

    expect(device.tried, ['11111111']);
    expect(next.tried, isEmpty);
    expect(find.textContaining('disconnected'), findsOneWidget);
  });

  testWidgets('cancelling stops after the current password', (tester) async {
    final device = _Device();
    final write = Completer<void>();
    device.onWrite = (_) => write.future;
    await start(tester, device);

    // Tapping outside must not close the dialog while a tag is being written.
    await tester.tapAt(const Offset(5, 5));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(T55XXPasswordCleanerMenu), findsOneWidget);
    // No second run can start next to the one still finishing.
    expect(find.text('Start password reset'), findsNothing);

    write.complete();
    await tester.pumpAndSettle();
    expect(device.tried, ['11111111']);
    expect(find.textContaining('1 of 4 passwords'), findsOneWidget);
  });

  testWidgets('a password that works while cancelling is still reported', (
    tester,
  ) async {
    final device = _Device(password: '11111111');
    final write = Completer<void>();
    device.onWrite = (_) => write.future;
    await start(tester, device);
    await tester.tap(find.text('Cancel'));
    write.complete();
    await tester.pumpAndSettle();

    expect(find.text('Previous password was: 11 11 11 11'), findsOneWidget);
  });

  testWidgets('stops when its dialog is removed', (tester) async {
    final device = _Device();
    final write = Completer<void>();
    device.onWrite = (_) => write.future;
    await start(tester, device);

    await tester.pumpWidget(const SizedBox());
    write.complete();
    await tester.pumpAndSettle();
    expect(device.tried, ['11111111']);
    expect(tester.takeException(), isNull);
  });
}
