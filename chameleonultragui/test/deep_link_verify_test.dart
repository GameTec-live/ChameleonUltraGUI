// Widget tests for deep links: the chameleonultra:// and cugui:// URL schemes
// handled by MainPage through app_links. The app_links platform channels are
// mocked, so the tests need neither a device nor the native plugin.
import 'dart:async';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/gui/page/connect.dart';
import 'package:chameleonultragui/gui/page/flashing.dart';
import 'package:chameleonultragui/gui/page/plugins.dart';
import 'package:chameleonultragui/gui/page/read_card.dart';
import 'package:chameleonultragui/gui/page/tools.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/gui/page/settings.dart';
import 'package:chameleonultragui/gui/page/sync.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/plugins/plugin.dart';
import 'package:chameleonultragui/plugins/store.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:chameleonultragui/sync/sync_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const events = EventChannel('com.llfbandit.app_links/events');
const methods = MethodChannel('com.llfbandit.app_links/messages');

/// Records every command a link makes the GUI send; no card is in the field.
class _LinkTestDevice extends ChameleonCommunicator {
  _LinkTestDevice() : super(Logger());
  final sent = <String>[];
  List<bool> enabled = List.filled(8, true);
  int active = 0;
  bool ignoreActivate = false;
  bool failActivate = false;
  Completer<void>? scanGate; // holds the HF scan open while set

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    sent.add(cmd.name);
    throw StateError('Unexpected command ${cmd.name}');
  }

  @override
  Future<bool> isReaderDeviceMode() async => true;
  @override
  Future<CardData?> scan14443aTag() async {
    sent.add('scan14443aTag');
    await scanGate?.future;
    return null;
  }

  @override
  Future<EM410XCard?> readEM410X() async {
    sent.add('readEM410X');
    return null;
  }

  @override
  Future<HIDCard?> readHIDProx() async => null;
  @override
  Future<VikingCard?> readViking() async => null;
  @override
  Future<PacCard?> readPac() async => null;
  @override
  Future<IoProxCard?> readIoProx() async => null;
  @override
  Future<JablotronCard?> readJablotron() async => null;

  @override
  Future<List<EnabledSlotInfo>> getEnabledSlots() async {
    sent.add('getEnabledSlots');
    return [for (final slot in enabled) EnabledSlotInfo(hf: slot)];
  }

  @override
  Future<void> activateSlot(int slot) async {
    sent.add('activateSlot $slot');
    if (failActivate) throw StateError('No reply');
    if (!ignoreActivate) active = slot;
  }

  @override
  Future<int> getActiveSlot() async {
    sent.add('getActiveSlot');
    return active;
  }
}

void main() {
  late SharedPreferencesProvider prefs;
  late SyncService sync;
  late List<String> launchLinks; // emitted as soon as Dart listens (cold start)
  MockStreamHandlerEventSink? sink;
  int initialLinkCalls = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'emulate_device': true});
    prefs = SharedPreferencesProvider();
    await prefs.load();
    sync = SyncService(prefs.preferences);
    launchLinks = [];
    sink = null;
    initialLinkCalls = 0;
  });

  Future<void> pumpApp(WidgetTester tester) async {
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(methods, (call) async {
      initialLinkCalls++;
      return null;
    });
    m.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (args, s) {
          sink = s;
          for (final l in launchLinks) {
            s.success(l);
          }
        },
      ),
    );
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    await tester.pumpWidget(ChameleonGUI(prefs, sync));
    // Let the app's existing 500ms updateNavigationRailWidth timer finish while
    // the rail is still visible (it null-checks the rail context).
    await tester.pump(const Duration(milliseconds: 600));
  }

  ChameleonGUIState appState(WidgetTester t) => Provider.of<ChameleonGUIState>(
    t.element(find.byType(MainPage)),
    listen: false,
  );

  Future<void> emit(WidgetTester t, String link) async {
    sink!.success(link);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
  }

  testWidgets('cold start: buffered launch link is handled via stream only', (
    t,
  ) async {
    launchLinks = ['chameleonultra://settings'];
    await pumpApp(t);
    expect(find.byType(SettingsMainPage), findsOneWidget);
    expect(initialLinkCalls, 0, reason: 'getInitialLink must not be called');
    expect(find.byType(MainPage), findsOneWidget);
    // Drain the app's 500ms rail-width timer before the test ends.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('warm links switch pages; unknown/foreign ignored', (t) async {
    await pumpApp(t);
    expect(find.byType(ConnectPage), findsOneWidget);
    await emit(t, 'chameleonultra://saved-cards');
    expect(find.byType(SavedCardsPage), findsOneWidget);
    await emit(t, 'chameleonultra://bogus');
    expect(find.byType(SavedCardsPage), findsOneWidget);
    await emit(t, 'https://settings');
    expect(find.byType(SavedCardsPage), findsOneWidget);
    await emit(t, 'chameleonultra://read'); // offline -> falls back
    expect(find.byType(ConnectPage), findsOneWidget);
    // Drain the app's 500ms rail-width timer before the test ends.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('links ignored while connected in DFU mode', (t) async {
    await pumpApp(t);
    final c = appState(t).connector!;
    c.connected = true;
    c.isDFU = true;
    appState(t).changesMade();
    await t.pump();
    expect(find.byType(FlashingPage), findsOneWidget);
    await emit(t, 'chameleonultra://settings');
    expect(find.byType(FlashingPage), findsOneWidget);
    expect(find.byType(SettingsMainPage), findsNothing);
    // Drain the app's 500ms rail-width timer before the test ends.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('links still work while a connection is pending', (t) async {
    await pumpApp(t);
    final c = appState(t).connector!;
    c.pendingConnection = true;
    appState(t).changesMade();
    await t.pump();
    await emit(t, 'chameleonultra://settings');
    expect(find.byType(SettingsMainPage), findsOneWidget);
    // Drain the app's 500ms rail-width timer before the test ends.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('stream error is logged, not swallowed; stream keeps working', (
    t,
  ) async {
    final printed = <String>[];
    final orig = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => printed.add(m ?? '');
    await pumpApp(t);
    appState(t).log = null; // force the debugPrint fallback path
    sink!.error(code: 'X', message: 'boom');
    await t.pump();
    debugPrint = orig;
    expect(printed.any((m) => m.contains('Deep link error')), isTrue);
    await emit(t, 'chameleonultra://settings');
    expect(find.byType(SettingsMainPage), findsOneWidget);
    // Drain the app's 500ms rail-width timer before the test ends.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('dispose cancels the subscription', (t) async {
    await pumpApp(t);
    expect(sink, isNotNull);
    await t.pumpWidget(const SizedBox());
    // Emitting after dispose must not throw (no setState after dispose).
    sink!.success('chameleonultra://settings');
    await t.pump();
    expect(t.takeException(), isNull);
    // Drain the app's 500ms rail-width timer before the test ends.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('link during DFU reconnect window cannot strand the user', (
    t,
  ) async {
    await pumpApp(t);
    // flashFirmware() has disconnected and is polling for the DFU device:
    // connected == false, isDFU == false, pendingConnection == false.
    await emit(t, 'chameleonultra://settings');
    expect(find.byType(SettingsMainPage), findsOneWidget);
    final c = appState(t).connector!;
    c.connected = true; // DFU device found and connected
    c.isDFU = true;
    appState(t).changesMade();
    await t.pump();
    expect(find.byType(FlashingPage), findsOneWidget);
    expect(find.byType(SettingsMainPage), findsNothing);
    expect(find.byType(NavigationRail), findsNothing);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('link is ignored and logged while a sub-page is open', (t) async {
    final printed = <String>[];
    final orig = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => printed.add(m ?? '');
    await pumpApp(t);
    await emit(t, 'chameleonultra://settings');
    appState(t).log = null; // force the debugPrint fallback path
    final btn = find.byIcon(Icons.sync);
    await t.ensureVisible(btn.first);
    await t.pump();
    await t.tap(btn.first);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(SyncPage), findsOneWidget);
    await emit(t, 'chameleonultra://cards');
    await t.pump(const Duration(seconds: 1));
    debugPrint = orig;
    expect(find.byType(SyncPage), findsOneWidget);
    expect(find.byType(SettingsMainPage, skipOffstage: false), findsOneWidget);
    expect(find.byType(SavedCardsPage, skipOffstage: false), findsNothing);
    expect(printed.any((m) => m.contains('Deep link ignored')), isTrue);
    // After closing the sub-page, links work again.
    t.state<NavigatorState>(find.byType(Navigator).first).pop();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    await emit(t, 'chameleonultra://cards');
    expect(find.byType(SavedCardsPage), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('link is ignored while a card write is running', (t) async {
    await pumpApp(t);
    await emit(t, 'cugui://cards');
    appState(t).writeInProgress = true;
    await emit(t, 'cugui://settings');
    expect(find.byType(SavedCardsPage), findsOneWidget);
    expect(find.byType(SettingsMainPage), findsNothing);
    // Once the write has finished, links work again.
    appState(t).writeInProgress = false;
    await emit(t, 'cugui://settings');
    expect(find.byType(SettingsMainPage), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('link is ignored while a dialog is open', (t) async {
    await pumpApp(t);
    await emit(t, 'chameleonultra://settings');
    showDialog<void>(
      context: t.element(find.byType(SettingsMainPage)),
      builder: (_) => const AlertDialog(title: Text('dlg')),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.text('dlg'), findsOneWidget);
    await emit(t, 'chameleonultra://cards');
    expect(find.text('dlg'), findsOneWidget);
    expect(find.byType(SettingsMainPage, skipOffstage: false), findsOneWidget);
    expect(find.byType(SavedCardsPage, skipOffstage: false), findsNothing);
    await t.pump(const Duration(seconds: 1));
  });

  // Every host must map to the same page index for both schemes.
  // Index: 0 Home/Connect, 1 Slot Manager, 2 Saved Cards, 3 Read, 4 Write,
  // 5 Tools, 6 Plugins, 7 Settings.
  const mapping = <String, int>{
    'settings': 7,
    'home': 0,
    'slots': 1,
    'connect': 0,
    'slot-manager': 1,
    'cards': 2,
    'read': 3,
    'saved-cards': 2,
    'write': 4,
    'tools': 5,
    'plugins': 6,
    'SETTINGS': 7,
  };
  const offlinePages = <int, Type>{
    0: ConnectPage,
    2: SavedCardsPage,
    5: ToolsPage,
    6: PluginsPage,
    7: SettingsMainPage,
  };
  for (final scheme in ['chameleonultra', 'cugui']) {
    testWidgets('$scheme:// maps every host to its page index', (t) async {
      await pumpApp(t);
      final dynamic state = t.state(find.byType(MainPage));
      for (final e in mapping.entries) {
        // Park on a page that is neither the target nor the offline fallback,
        // so a dropped link can never look like a handled one.
        final park = e.value == 7 ? 'tools' : 'settings';
        await emit(t, 'chameleonultra://$park');
        expect(state.selectedIndex, e.value == 7 ? 5 : 7);

        sink!.success('$scheme://${e.key}');
        await t.idle(); // deliver the event; no frame built yet
        // Target chosen by the handler, before build() applies the offline
        // fallback for the device-only pages 1, 3 and 4.
        expect(state.selectedIndex, e.value, reason: '$scheme://${e.key}');
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        // No device in the test: device-only pages fall back to connect.
        final shown = offlinePages[e.value] ?? ConnectPage;
        expect(
          find.byType(shown),
          findsOneWidget,
          reason: '$scheme://${e.key}',
        );
        expect(
          t.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
          offlinePages.containsKey(e.value) ? e.value : 0,
        );
      }
      await emit(t, 'chameleonultra://settings');
      await emit(t, '${scheme.toUpperCase()}://tools'); // scheme any case
      expect(find.byType(ToolsPage), findsOneWidget);
      await emit(t, '$scheme://bogus');
      expect(find.byType(ToolsPage), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('cugui cold start link and other schemes', (t) async {
    launchLinks = ['cugui://settings'];
    await pumpApp(t);
    expect(find.byType(SettingsMainPage), findsOneWidget);
    await emit(t, 'cuguix://cards');
    await emit(t, 'cu://cards');
    await emit(t, 'https://cards');
    expect(find.byType(SettingsMainPage), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('plugin link prompt shows the plugin ID and the link data', (
    t,
  ) async {
    await PluginStore().save([
      Plugin(id: 'demo-id', name: 'Demo', code: 'return'),
    ]);
    await pumpApp(t);
    await emit(t, 'cugui://plugin/run?id=demo-id&input=04%20A1%20B2');
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Run Demo?'), findsOneWidget);
    expect(find.text('Plugin ID: demo-id'), findsOneWidget);
    expect(find.text('04 A1 B2'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(PluginsPage), findsNothing);
  });

  // Read and slot action links. Connects a fake device while an offline
  // page is open, so the home page does not query it.
  Future<_LinkTestDevice> connectDevice(
    WidgetTester t, {
    ChameleonDevice type = ChameleonDevice.ultra,
  }) async {
    await emit(t, 'cugui://settings');
    final device = _LinkTestDevice();
    final state = appState(t);
    state.connector!
      ..connected = true
      ..device = type;
    state.communicator = device;
    state.changesMade();
    await t.pump();
    return device;
  }

  // Drop the message on screen, so the next one cannot be mistaken for it.
  Future<void> clearMessages(WidgetTester t) async {
    t
        .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
        .clearSnackBars();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(SnackBar), findsNothing);
  }

  ReadCardPageState readPage(WidgetTester t) =>
      t.state<ReadCardPageState>(find.byType(ReadCardPage));

  for (final scheme in ['chameleonultra', 'cugui']) {
    testWidgets('$scheme://read/hf opens the page and starts one read', (
      t,
    ) async {
      await pumpApp(t);
      final device = await connectDevice(t);
      device.scanGate = Completer();
      await emit(t, '$scheme://read/hf');
      expect(find.byType(ReadCardPage), findsOneWidget);
      expect(device.sent, ['scan14443aTag']);
      // The read is running: the page and the app state both show it.
      expect(readPage(t).scanInProgress, isTrue);
      expect(appState(t).deviceTaskActive, isTrue);
      device.scanGate!.complete();
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(device.sent, ['scan14443aTag']);
      expect(readPage(t).scanInProgress, isFalse);
      expect(readPage(t).isContinuousHFScan, isFalse);
      expect(appState(t).pendingLinkRead.value, isNull);
      expect(appState(t).deviceTaskActive, isFalse);
      expect(readPage(t).hfInfo.cardExist, isFalse); // no card in the field
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('$scheme://slots/activate sends the slot number minus one', (
      t,
    ) async {
      await pumpApp(t);
      final device = await connectDevice(t);
      await emit(t, '$scheme://slots/activate?slot=5');
      expect(device.sent, [
        'getEnabledSlots',
        'activateSlot 4',
        'getActiveSlot',
      ]);
      expect(find.text('Slot 5 is now active'), findsOneWidget);
      expect(find.byType(SettingsMainPage), findsOneWidget);
      expect(appState(t).deviceTaskActive, isFalse);
      await t.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('read/lf starts one LF read on an already open page', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    await emit(t, 'cugui://read');
    expect(find.byType(ReadCardPage), findsOneWidget);
    expect(device.sent, isEmpty);
    await emit(t, 'cugui://read/lf');
    expect(device.sent, ['readEM410X']);
    expect(readPage(t).scanInProgress, isFalse);
    expect(readPage(t).lfInfo.cardExist, isFalse);
    expect(appState(t).pendingLinkRead.value, isNull);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('continuous read links start the continuous scans', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    await emit(t, 'cugui://read/hf/continuous');
    expect(readPage(t).isContinuousHFScan, isTrue);
    expect(readPage(t).isContinuousLFScan, isFalse);
    expect(device.sent, ['scan14443aTag']);
    expect(appState(t).deviceTaskActive, isTrue);
    // The running scan shows as Cancel, and blocks further links.
    expect(find.text('Cancel'), findsOneWidget);
    await emit(t, 'cugui://read/lf/continuous');
    expect(readPage(t).isContinuousLFScan, isFalse);
    expect(device.sent, ['scan14443aTag']);
    readPage(t).stopContinuousHFScan();
    await t.pump();
    await clearMessages(t);
    device.sent.clear();

    await emit(t, 'cugui://read/lf/continuous');
    expect(readPage(t).isContinuousLFScan, isTrue);
    expect(readPage(t).isContinuousHFScan, isFalse);
    expect(device.sent, ['readEM410X']);
    readPage(t).stopContinuousLFScan();
    await t.pump();
    expect(appState(t).deviceTaskActive, isFalse);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('cugui://read opens the page without starting anything', (
    t,
  ) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    for (final link in ['cugui://read', 'chameleonultra://read/']) {
      await emit(t, 'cugui://settings');
      await emit(t, link);
      expect(find.byType(ReadCardPage), findsOneWidget, reason: link);
      expect(readPage(t).scanInProgress, isFalse);
      expect(readPage(t).isContinuousHFScan, isFalse);
      expect(readPage(t).isContinuousLFScan, isFalse);
      expect(appState(t).pendingLinkRead.value, isNull);
      expect(appState(t).deviceTaskActive, isFalse);
    }
    expect(device.sent, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a disabled slot sends nothing but the enabled query', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    device.enabled[2] = false;
    await emit(t, 'cugui://slots/activate?slot=3');
    expect(device.sent, ['getEnabledSlots']);
    expect(device.active, 0);
    expect(find.textContaining('Slot 3 is disabled'), findsOneWidget);
    expect(appState(t).deviceTaskActive, isFalse);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('slots/next and slots/previous wrap around enabled slots', (
    t,
  ) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    device.active = 7; // Slot 8
    await emit(t, 'cugui://slots/next');
    expect(device.sent, [
      'getEnabledSlots',
      'getActiveSlot',
      'activateSlot 0',
      'getActiveSlot',
    ]);
    expect(find.text('Slot 1 is now active'), findsOneWidget);
    await clearMessages(t);
    device.sent.clear();
    device.active = 0; // Slot 1
    await emit(t, 'cugui://slots/previous');
    expect(device.sent, [
      'getEnabledSlots',
      'getActiveSlot',
      'activateSlot 7',
      'getActiveSlot',
    ]);
    expect(find.text('Slot 8 is now active'), findsOneWidget);
    expect(appState(t).deviceTaskActive, isFalse);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('slots/next skips a disabled slot', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    device.enabled[1] = false; // Slot 2
    await emit(t, 'cugui://slots/next');
    expect(device.sent, [
      'getEnabledSlots',
      'getActiveSlot',
      'activateSlot 2',
      'getActiveSlot',
    ]);
    expect(find.text('Slot 3 is now active'), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a step with no other enabled slot sends nothing', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    for (var slot = 1; slot < 8; slot++) {
      device.enabled[slot] = false;
    }
    await emit(t, 'cugui://slots/next');
    expect(device.sent, ['getEnabledSlots', 'getActiveSlot']);
    expect(device.active, 0);
    expect(
      find.text('No other slot is enabled. Slot 1 is still active.'),
      findsOneWidget,
    );
    expect(appState(t).deviceTaskActive, isFalse);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a step that did not switch is a failure', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    device.ignoreActivate = true;
    await emit(t, 'cugui://slots/previous');
    expect(device.sent, [
      'getEnabledSlots',
      'getActiveSlot',
      'activateSlot 7',
      'getActiveSlot',
    ]);
    expect(find.text('Could not switch to another slot'), findsOneWidget);
    expect(find.text('Slot 8 is now active'), findsNothing);
    expect(appState(t).deviceTaskActive, isFalse);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a slot that did not switch or a device error is a failure', (
    t,
  ) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    device.ignoreActivate = true;
    await emit(t, 'cugui://slots/activate?slot=2');
    expect(device.sent, ['getEnabledSlots', 'activateSlot 1', 'getActiveSlot']);
    expect(find.text('Could not activate slot 2'), findsOneWidget);
    expect(find.text('Slot 2 is now active'), findsNothing);
    await clearMessages(t);
    device.failActivate = true;
    await emit(t, 'cugui://slots/activate?slot=4');
    expect(find.text('Could not activate slot 4'), findsOneWidget);
    expect(appState(t).deviceTaskActive, isFalse);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('malformed action links show a message and send nothing', (
    t,
  ) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    for (final link in [
      'cugui://slots/activate',
      'cugui://slots/activate?slot=9',
      'cugui://slots/activate?slot=1&slot=2',
      'cugui://slots/enable?slot=1',
      'cugui://read/uhf',
      'cugui://read/hf/continuous/now',
    ]) {
      await emit(t, link);
      expect(find.textContaining('Invalid link'), findsOneWidget, reason: link);
      expect(find.byType(SettingsMainPage), findsOneWidget, reason: link);
      await clearMessages(t);
    }
    expect(device.sent, isEmpty);
  });

  const actionLinks = [
    'cugui://read/hf',
    'cugui://read/lf/continuous',
    'cugui://slots/activate?slot=1',
    'cugui://slots/next',
    'cugui://slots/previous',
  ];

  Future<void> expectRefused(
    WidgetTester t,
    _LinkTestDevice? device,
    String message,
  ) async {
    for (final link in actionLinks) {
      await emit(t, link);
      expect(find.textContaining(message), findsOneWidget, reason: link);
      expect(find.byType(ReadCardPage), findsNothing, reason: link);
      expect(appState(t).pendingLinkRead.value, isNull, reason: link);
      await clearMessages(t);
    }
    expect(device?.sent ?? const [], isEmpty);
  }

  const noDevice = 'needs a connected Chameleon';
  const busy = 'Another plugin or task is running';

  testWidgets('action links send nothing while offline', (t) async {
    launchLinks = ['cugui://read/hf']; // cold start
    await pumpApp(t);
    expect(find.textContaining(noDevice), findsOneWidget);
    expect(find.byType(ConnectPage), findsOneWidget);
    await clearMessages(t);
    await emit(t, 'cugui://settings');
    await expectRefused(t, null, noDevice);
    // Connected, but the communicator is gone.
    final device = await connectDevice(t);
    appState(t).communicator = null;
    await expectRefused(t, device, noDevice);
  });

  testWidgets('action links send nothing in DFU mode', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    appState(t).connector!.isDFU = true;
    await expectRefused(t, device, noDevice);
    appState(t).connector!.isDFU = false;
  });

  testWidgets('action links send nothing while a connection is pending', (
    t,
  ) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    appState(t).connector!.pendingConnection = true;
    await expectRefused(t, device, noDevice);
  });

  testWidgets('read links are refused on a Chameleon Lite', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t, type: ChameleonDevice.lite);
    for (final link in actionLinks.take(2)) {
      await emit(t, link);
      expect(
        find.text('Chameleon Lite does not support reading cards'),
        findsOneWidget,
      );
      expect(find.byType(ReadCardPage), findsNothing);
      expect(appState(t).pendingLinkRead.value, isNull);
      await clearMessages(t);
    }
    expect(device.sent, isEmpty);
    // The Lite still has slots.
    await emit(t, actionLinks[2]);
    expect(device.sent, contains('activateSlot 0'));
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('action links send nothing while a card write is running', (
    t,
  ) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    appState(t).writeInProgress = true;
    await expectRefused(t, device, busy);
  });

  testWidgets('action links send nothing while a device task is running', (
    t,
  ) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    final owner = Object();
    appState(t).setDeviceTask(owner, true);
    await expectRefused(t, device, busy);
    appState(t).setDeviceTask(owner, false);
    await emit(t, actionLinks[2]);
    expect(device.sent, contains('activateSlot 0'));
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('action links send nothing while a plugin is running', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    appState(t).pluginRunActive = true;
    await expectRefused(t, device, busy);
  });

  testWidgets('action links send nothing while a dialog is open', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    showDialog<void>(
      context: t.element(find.byType(SettingsMainPage)),
      builder: (_) => const AlertDialog(title: Text('dlg')),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    for (final link in actionLinks) {
      await emit(t, link);
      expect(find.text('dlg'), findsOneWidget);
      expect(find.textContaining(busy), findsOneWidget, reason: link);
      expect(find.byType(ReadCardPage, skipOffstage: false), findsNothing);
      await clearMessages(t);
    }
    expect(device.sent, isEmpty);
  });

  testWidgets('a replayed slot link does not run twice', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    sink!.success('cugui://slots/activate?slot=6');
    sink!.success('cugui://slots/activate?slot=6');
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(device.sent, ['getEnabledSlots', 'activateSlot 5', 'getActiveSlot']);
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('a replayed read link does not start a second read', (t) async {
    await pumpApp(t);
    final device = await connectDevice(t);
    sink!.success('cugui://read/hf/continuous');
    sink!.success('cugui://read/hf/continuous');
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(device.sent, ['scan14443aTag']);
    expect(readPage(t).isContinuousHFScan, isTrue);
    readPage(t).stopContinuousHFScan();
    await t.pump(const Duration(seconds: 1));
  });
}
