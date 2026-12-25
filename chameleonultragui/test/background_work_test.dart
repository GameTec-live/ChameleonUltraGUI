// Work started on a device page must survive switching tabs.
import 'dart:async';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/gui/page/flashing.dart';
import 'package:chameleonultragui/gui/page/read_card.dart';
import 'package:chameleonultragui/gui/page/settings.dart';
import 'package:chameleonultragui/gui/page/slot_manager.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/helpers/mifare_classic/general.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:chameleonultragui/sync/sync_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus_platform_interface/wakelock_plus_platform_interface.dart';

/// A Chameleon with a MIFARE Classic 1K card on it that opens with [_key].
class _Device extends ChameleonCommunicator {
  _Device() : super(Logger(level: Level.off));

  static final _key = gMifareClassicKeys.first;

  /// While set, key checks and slot writes wait for it, like a slow device.
  Completer<void>? hold;
  bool reader = false;
  bool cardPresent = true;
  bool sector1Locked = false; // [_key] doesn't open sector 1
  int distanceReads = 0;
  int scans = 0;
  int slotLoads = 0;
  bool slotSaved = false;

  @override
  Future<bool> isReaderDeviceMode() async => reader;
  @override
  Future<void> setReaderDeviceMode(bool readerMode) async =>
      reader = readerMode;
  @override
  Future<List<int>> getDeviceCapabilities() async => [];
  @override
  Future<CardData?> scan14443aTag() async {
    scans++;
    return cardPresent
        ? CardData(
            uid: Uint8List.fromList([0xDE, 0xAD, 0xBE, 0xEF]),
            atqa: Uint8List.fromList([0, 4]),
            sak: 8,
            ats: Uint8List(0),
          )
        : null;
  }

  @override
  Future<bool> detectMf1Support() async => true;
  @override
  Future<Uint8List> send14ARaw(
    Uint8List data, {
    int respTimeoutMs = 100,
    int? bitLen,
    bool activateRfField = true,
    bool waitResponse = true,
    bool appendCrc = true,
    bool autoSelect = true,
    bool keepRfField = false,
    bool checkResponseCrc = true,
  }) async =>
      // Only the type probe of a 1K card gets a nonce.
      data[0] == 0x60 && data[1] == 63 ? Uint8List(4) : Uint8List(0);
  @override
  Future<NTLevel> getMf1NTLevel() async => NTLevel.weak;
  @override
  Future<bool> mf1Auth(int block, int keyType, Uint8List key) async =>
      reader && block < 64 && !_isLocked(block) && listEquals(key, _key);
  bool _isLocked(int block) => sector1Locked && block ~/ 4 == 1;
  @override
  Future<Uint8List?> mf1AuthMultipleKeys(
    int block,
    int keyType,
    List<Uint8List> keys,
  ) async {
    await hold?.future;
    return reader && !_isLocked(block) ? _key : null;
  }

  @override
  Future<NTDistance> getMf1NTDistance(
    int block,
    int keyType,
    Uint8List keyKnown,
  ) async {
    distanceReads++;
    await hold?.future;
    throw TimeoutException('Waiting for response');
  }

  @override
  Future<Uint8List> mf1ReadBlock(int block, int keyType, Uint8List key) async {
    await hold?.future;
    return reader ? Uint8List(16) : Uint8List(0);
  }

  @override
  Future<List<SlotTypes>> getSlotTagTypes() async {
    slotLoads++;
    return List.generate(8, (_) => SlotTypes());
  }

  @override
  Future<List<EnabledSlotInfo>> getEnabledSlots() async =>
      List.generate(8, (_) => EnabledSlotInfo());
  @override
  Future<List<SlotNames>> getSlotTagNames() async =>
      List.generate(8, (_) => SlotNames());
  @override
  Future<void> enableSlot(int slot, TagFrequency f, bool status) async {}
  @override
  Future<void> activateSlot(int slot) async {}
  @override
  Future<void> setSlotType(int slot, TagType type) async {}
  @override
  Future<void> setDefaultDataToSlot(int slot, TagType type) async {}
  @override
  Future<void> setMf1AntiCollision(CardData card) async {}
  @override
  Future<void> setMf1BlockData(int startBlock, Uint8List blocks) async =>
      hold?.future;
  @override
  Future<void> setSlotTagName(int slot, String name, TagFrequency f) async {}
  @override
  Future<void> saveSlotData() async => slotSaved = true;
}

class _Serial extends AbstractSerial {
  _Serial() : super(log: Logger(level: Level.off)) {
    connected = true;
    device = ChameleonDevice.ultra;
  }
  @override
  Future<bool> performDisconnect() async {
    resetConnectionState();
    notifyConnectionStateChanged();
    return true;
  }

  @override
  bool isManualConnectionSupported() => false;
  @override
  Future<bool> connectSpecificDevice(dynamic devicePort) async => true;
  @override
  Future<List<Chameleon>> availableChameleons(bool onlyDFU) async => [];
  @override
  Future<bool> write(Uint8List command, {bool firmware = false}) async => true;
}

class _Wakelock extends WakelockPlusPlatformInterface {
  bool on = false;

  @override
  Future<void> toggle({required bool enable}) async => on = enable;
}

void main() {
  late _Device device;
  late ChameleonGUIState app;
  late _Wakelock wakelock;

  Future<void> settle(WidgetTester t) async {
    // Not pumpAndSettle: a hidden or running page may show a spinner.
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> openTab(WidgetTester t, IconData icon) async {
    await t.tap(
      find.descendant(
        of: find.byType(NavigationRail),
        matching: find.byIcon(icon),
      ),
    );
    await settle(t);
  }

  Finder railBadge(IconData icon) =>
      find.ancestor(of: find.byIcon(icon), matching: find.byType(Badge)).first;

  Future<void> press(WidgetTester t, String label) async {
    final button = find.widgetWithText(ElevatedButton, label).first;
    await t.ensureVisible(button);
    await t.tap(button);
    await settle(t);
  }

  Future<void> pumpApp(WidgetTester t) async {
    SharedPreferences.setMockInitialValues({'emulate_device': true});
    final prefs = SharedPreferencesProvider();
    await prefs.load();
    prefs.setCards([
      CardSave(
        uid: 'DE AD BE EF',
        name: 'Door',
        tag: TagType.mifare1K,
        sak: 8,
        atqa: Uint8List.fromList([0, 4]),
        data: List.generate(64, (_) => Uint8List(16)),
      ),
    ]);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel('com.llfbandit.app_links/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    wakelockPlusPlatformInstance = wakelock = _Wakelock();
    await t.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(ChameleonGUI(prefs, SyncService(prefs.preferences)));
    await settle(t); // includes the app's 500ms rail width timer
    app = Provider.of<ChameleonGUIState>(
      t.element(find.byType(MainPage)),
      listen: false,
    );
    device = _Device();
    app
      ..log = Logger(level: Level.off)
      ..connector = _Serial()
      ..communicator = device;
    // Straight to a page that doesn't talk to the device by itself.
    app.changesMade();
    await t.pump();
    await openTab(t, Icons.auto_awesome_motion);
    expect(t.takeException(), isNull);
  }

  Future<void> readCard(WidgetTester t) async {
    await openTab(t, Icons.sensors);
    await press(t, 'Read');
    expect(find.text('UID: DE AD BE EF'), findsOneWidget);
  }

  testWidgets('key check and dump finish while another tab is open', (t) async {
    await pumpApp(t);
    await readCard(t);

    device.hold = Completer();
    await press(t, 'Check keys from dictionary');
    await openTab(t, Icons.settings);
    expect(find.byType(SettingsMainPage), findsOneWidget);
    expect(find.byType(ReadCardPage), findsNothing);
    expect(wakelock.on, isTrue);
    expect(t.widget<Badge>(railBadge(Icons.sensors)).isLabelVisible, isTrue);
    device.hold!.complete();
    device.hold = null;
    await settle(t);
    expect(t.takeException(), isNull);
    expect(wakelock.on, isFalse);

    await openTab(t, Icons.sensors);
    expect(t.widget<Badge>(railBadge(Icons.sensors)).isLabelVisible, isFalse);
    device.hold = Completer();
    await press(t, 'Dump card');
    await openTab(t, Icons.auto_awesome_motion);
    device.hold!.complete();
    device.hold = null;
    await settle(t);
    expect(t.takeException(), isNull);

    await openTab(t, Icons.sensors);
    expect(find.text('View dump'), findsOneWidget);
  });

  testWidgets('a key recovery that fails while hidden can be retried', (
    t,
  ) async {
    await pumpApp(t);
    device.sector1Locked = true;
    await readCard(t);
    await press(t, 'Check keys from dictionary');

    device.hold = Completer();
    await press(t, 'Recover keys');
    await openTab(t, Icons.settings);
    device.hold!.complete();
    device.hold = null;
    await settle(t);
    expect(t.takeException(), isNull);
    expect(app.deviceBusy, isFalse);

    await openTab(t, Icons.sensors);
    final error = find.textContaining('went wrong while recovering keys');
    expect(error, findsOneWidget);
    expect(device.distanceReads, 1);

    // The retry works on the same sector again and clears the old error.
    final hold = device.hold = Completer();
    await press(t, 'Recover keys');
    expect(device.distanceReads, 2);
    expect(error, findsNothing);
    hold.complete();
    await settle(t);
    expect(error, findsOneWidget);
  });

  testWidgets('an idle read result survives switching tabs', (t) async {
    await pumpApp(t);
    await readCard(t);
    await openTab(t, Icons.settings);
    await openTab(t, Icons.sensors);
    expect(find.text('UID: DE AD BE EF'), findsOneWidget);
  });

  testWidgets('a slot upload is saved while another tab is open', (t) async {
    await pumpApp(t);
    await openTab(t, Icons.widgets);
    await t.tap(find.textContaining('Slot 1'));
    await settle(t);
    device.hold = Completer();
    await t.tap(find.text('Door'));
    await settle(t);
    await openTab(t, Icons.settings);
    // Other pages must not switch the device to reader mode meanwhile.
    await openTab(t, Icons.sensors);
    expect(find.byType(SettingsMainPage), findsOneWidget);
    device.hold!.complete();
    device.hold = null;
    await settle(t);
    expect(t.takeException(), isNull);
    expect(device.slotSaved, isTrue);

    // Slots may change on other pages, so they are loaded again.
    expect(find.byType(SlotManagerPage, skipOffstage: false), findsNothing);
    final loads = device.slotLoads;
    await openTab(t, Icons.widgets);
    expect(device.slotLoads, greaterThan(loads));
    expect(find.textContaining('Slot 1'), findsOneWidget);
  });

  testWidgets('a kept read result works after emulator mode was used', (
    t,
  ) async {
    await pumpApp(t);
    await readCard(t);
    await openTab(t, Icons.settings);
    device.reader = false;
    await openTab(t, Icons.sensors);
    await press(t, 'Check keys from dictionary');
    expect(device.reader, isTrue);
    expect(find.text('Dump card'), findsOneWidget);
  });

  testWidgets('a continuous scan stops when its page is hidden', (t) async {
    await pumpApp(t);
    device.cardPresent = false;
    await openTab(t, Icons.sensors);
    await press(t, 'Continuous scan');
    await t.pump(const Duration(seconds: 2));
    expect(device.scans, greaterThan(1));
    await openTab(t, Icons.settings);
    final scans = device.scans;
    await t.pump(const Duration(seconds: 5));
    expect(device.scans, scans);
    await openTab(t, Icons.sensors);
    expect(find.text('Continuous scan'), findsNWidgets(2)); // HF and LF
  });

  testWidgets('a disconnect during a continuous scan is clean', (t) async {
    await pumpApp(t);
    device.cardPresent = false;
    await openTab(t, Icons.sensors);
    await press(t, 'Continuous scan');
    await app.disconnect();
    await settle(t);
    expect(t.takeException(), isNull);
    expect(app.deviceTaskActive, isFalse);
  });

  testWidgets('hidden idle pages are not rebuilt by app state changes', (
    t,
  ) async {
    await pumpApp(t);
    await readCard(t);
    await openTab(t, Icons.settings);
    final page = find.byType(ReadCardPage, skipOffstage: false);
    Widget body() => t.widget(
      find
          .descendant(
            of: page,
            matching: find.byType(Scaffold, skipOffstage: false),
            skipOffstage: false,
          )
          .first,
    );
    final before = body();
    app.changesMade();
    await t.pump();
    expect(body(), same(before));
    await openTab(t, Icons.sensors);
    expect(body(), isNot(same(before)));
  });

  testWidgets('a disconnect ends hidden work and resets the pages', (t) async {
    await pumpApp(t);
    await readCard(t);
    final hold = device.hold = Completer();
    await press(t, 'Check keys from dictionary');
    await openTab(t, Icons.settings);

    await app.disconnect();
    await settle(t);
    expect(find.byType(ReadCardPage, skipOffstage: false), findsNothing);
    expect(app.deviceBusy, isFalse);
    expect(wakelock.on, isFalse);

    // Another device connects before the old work has noticed.
    app
      ..connector = _Serial()
      ..communicator = _Device();
    app.changesMade();
    await t.pump();
    hold.complete();
    await settle(t);
    expect(t.takeException(), isNull);
    await openTab(t, Icons.sensors);
    expect(find.text('UID: DE AD BE EF'), findsNothing);
  });

  testWidgets('DFU mode drops the kept pages', (t) async {
    await pumpApp(t);
    await readCard(t);
    app.connector!.isDFU = true;
    app.changesMade();
    await settle(t);
    expect(find.byType(FlashingPage), findsOneWidget);
    expect(find.byType(ReadCardPage, skipOffstage: false), findsNothing);
  });
}
