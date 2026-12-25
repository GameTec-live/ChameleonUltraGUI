// What the root widget does when it rebuilds: the app notifies its listeners
// hundreds of times during an upload, so a rebuild must be free of side effects.
import 'package:chameleonultragui/gui/component/mifare/classic.dart';
import 'package:chameleonultragui/gui/page/read_card.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:chameleonultragui/sync/sync_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Records toggles; which platform implementation it extends is irrelevant.
class RecordingWakelock extends WakelockPlusMacOSPlugin {
  final toggles = <bool>[];

  @override
  Future<void> toggle({required bool enable}) async => toggles.add(enable);
}

void main() {
  late SharedPreferencesProvider prefs;
  late List<String> writes; // platform calls that rewrite the preferences
  late RecordingWakelock wakelock;

  Future<void> pumpApp(
    WidgetTester tester, {
    double width = 1200,
    Map<String, Object> preferences = const {},
    Widget? beside,
  }) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.app_links/events'),
      (_) async => null,
    );
    writes = [];
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/shared_preferences'),
      (call) async {
        if (call.method.startsWith('getAll')) {
          return {
            'flutter.emulate_device': true,
            for (final MapEntry(:key, :value) in preferences.entries)
              'flutter.$key': value,
          };
        }
        writes.add(call.method);
        return true;
      },
    );
    wakelockPlusPlatformInstance = wakelock = RecordingWakelock();
    SharedPreferences.resetStatic();
    prefs = SharedPreferencesProvider();
    await prefs.load();

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider(create: (_) => SyncService(prefs.preferences)),
          ChangeNotifierProvider(create: (_) => ChameleonGUIState(prefs)),
        ],
        child: Row(
          textDirection: TextDirection.ltr,
          children: [
            Expanded(child: MainPage(sharedPreferencesProvider: prefs)),
            if (beside != null) Expanded(child: beside),
          ],
        ),
      ),
    );
    await tester.pump();
  }

  ChameleonGUIState appState(WidgetTester tester) =>
      tester.element(find.byType(MainPage)).read<ChameleonGUIState>();

  bool sideBarExpanded(WidgetTester tester) =>
      tester.widget<NavigationRail>(find.byType(NavigationRail)).extended;

  MaterialApp app(WidgetTester tester) =>
      tester.widget<MaterialApp>(find.byType(MaterialApp));

  testWidgets('rebuilds write no preferences and reuse the themes', (
    tester,
  ) async {
    await pumpApp(tester);
    final before = app(tester);
    for (var i = 0; i < 3; i++) {
      appState(tester).changesMade();
      await tester.pump();
    }
    expect(writes, isEmpty);
    expect(app(tester), isNot(same(before)), reason: 'the root did rebuild');
    expect(app(tester).theme, same(before.theme));
    expect(app(tester).darkTheme, same(before.darkTheme));
  });

  testWidgets('a new theme colour is applied to both themes', (tester) async {
    await pumpApp(tester);
    prefs.setThemeColor(2);
    appState(tester).changesMade();
    await tester.pump();
    for (final (theme, brightness) in [
      (app(tester).theme!, Brightness.light),
      (app(tester).darkTheme!, Brightness.dark),
    ]) {
      final colors = ColorScheme.fromSeed(
        seedColor: Colors.blue,
        brightness: brightness,
      );
      expect(theme.brightness, brightness);
      expect(theme.colorScheme, colors);
      final overlay = theme.appBarTheme.systemOverlayStyle!;
      expect(overlay.statusBarColor, colors.surface);
      expect(overlay.statusBarBrightness, brightness);
      expect(overlay.statusBarIconBrightness, isNot(brightness));
    }
  });

  testWidgets('automatic sidebar follows the window width', (tester) async {
    await pumpApp(tester, width: 599);
    expect(sideBarExpanded(tester), isFalse);
    tester.view.physicalSize = const Size(600, 900);
    await tester.pump();
    expect(sideBarExpanded(tester), isTrue);
    tester.view.physicalSize = const Size(599, 900);
    await tester.pump();
    expect(sideBarExpanded(tester), isFalse);
  });

  // Only the synced settings are set, as when the mode was picked elsewhere.
  for (final (name, index, width) in [
    ('expanded', 0, 599.0),
    ('retracted', 2, 1200.0),
  ]) {
    testWidgets('manually $name sidebar ignores the width', (tester) async {
      await pumpApp(
        tester,
        width: width,
        preferences: {
          'sidebar_auto_expanded': false,
          'sidebar_expanded_index': index,
        },
      );
      expect(sideBarExpanded(tester), index == 0);
    });
  }

  testWidgets('the wakelock is held for as long as a page needs it', (
    tester,
  ) async {
    final card = MifareClassicInfo(state: MifareClassicState.recoveryOngoing);
    final showCard = ValueNotifier(true);
    await pumpApp(
      tester,
      beside: ValueListenableBuilder(
        valueListenable: showCard,
        builder: (_, show, _) => show
            ? MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: MifareClassicHelper(
                    hfInfo: HFCardInfo(),
                    mfcInfo: card,
                  ),
                ),
              )
            : const SizedBox(),
      ),
    );
    expect(wakelock.toggles, [true]);
    expect(appState(tester).deviceTaskActive, isTrue);

    // Tapping the current destination rebuilds the root but not the page.
    await tester.tap(find.byIcon(Icons.home));
    await tester.pump();
    expect(wakelock.toggles, [true]);

    appState(tester).changesMade();
    await tester.pump();
    expect(wakelock.toggles, [true]);

    // Leaving the page mid-recovery releases it, and the device for links.
    showCard.value = false;
    await tester.pump();
    expect(wakelock.toggles, [true, false]);
    expect(appState(tester).deviceTaskActive, isFalse);

    // Flashing firmware takes it again.
    final connector = appState(tester).connector!;
    connector.connected = connector.isDFU = true;
    appState(tester).changesMade();
    await tester.pump();
    appState(tester).changesMade();
    await tester.pump();
    expect(wakelock.toggles, [true, false, true]);

    connector.connected = connector.isDFU = false;
    appState(tester).changesMade();
    await tester.pump();
    expect(wakelock.toggles, [true, false, true, false]);
  });
}
