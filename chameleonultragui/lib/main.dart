import 'dart:async';
import 'dart:io';
import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/connector/serial_android.dart';
import 'package:chameleonultragui/connector/serial_ble.dart';
import 'package:chameleonultragui/connector/serial_emulator.dart';
import 'package:chameleonultragui/connector/serial_macos.dart';
import 'package:chameleonultragui/gui/page/tools.dart';
import 'package:chameleonultragui/gui/page/plugins.dart';
import 'package:chameleonultragui/helpers/font.dart';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/link_action.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:app_links/app_links.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'connector/serial_native.dart';

// Page imports
import 'package:chameleonultragui/gui/page/home.dart';
import 'package:chameleonultragui/gui/page/saved_cards.dart';
import 'package:chameleonultragui/gui/page/settings.dart';
import 'package:chameleonultragui/gui/page/connect.dart';
import 'package:chameleonultragui/gui/page/debug.dart';
import 'package:chameleonultragui/gui/page/slot_manager.dart';
import 'package:chameleonultragui/gui/page/flashing.dart';
import 'package:chameleonultragui/gui/page/read_card.dart';
import 'package:chameleonultragui/gui/page/write_card.dart';
import 'package:chameleonultragui/gui/page/pending_connection.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

// Shared Preferences Provider
import 'package:chameleonultragui/sharedprefsprovider.dart';

// Logger
import 'package:logger/logger.dart';

import 'package:chameleonultragui/plugins/launch.dart';
import 'package:chameleonultragui/plugins/store.dart';
import 'package:chameleonultragui/sync/sync_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final sharedPreferencesProvider = SharedPreferencesProvider();
  await sharedPreferencesProvider.load();
  final sync = SyncService(sharedPreferencesProvider.preferences);
  sharedPreferencesProvider.onLocalChange = sync.localChanged;
  sync.start();
  runApp(ChameleonGUI(sharedPreferencesProvider, sync));
}

class ChameleonGUI extends StatelessWidget {
  // Root Widget
  final SharedPreferencesProvider _sharedPreferencesProvider;
  final SyncService _sync;
  const ChameleonGUI(this._sharedPreferencesProvider, this._sync, {super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _sharedPreferencesProvider),
        ChangeNotifierProvider.value(value: _sync),
        ChangeNotifierProvider(
          create: (context) => ChameleonGUIState(_sharedPreferencesProvider)
            // Remote data changed settings, cards, ...: rebuild everything.
            ..watchSync(_sync),
        ),
      ],
      child: MainPage(sharedPreferencesProvider: _sharedPreferencesProvider),
    );
  }
}

class ChameleonGUIState extends ChangeNotifier {
  final SharedPreferencesProvider sharedPreferencesProvider;
  ChameleonGUIState(this.sharedPreferencesProvider);

  SharedPreferencesProvider? _sharedPreferencesProvider;
  Logger? log; // Logger

  // Android uses AndroidSerial, iOS can only use BLESerial
  // The rest (desktops?) can use NativeSerial
  AbstractSerial? connector;
  ChameleonCommunicator? communicator;

  bool devMode = false;
  double? progress; // DFU
  bool writeInProgress = false; // Card write running on the write page
  // Device tasks outside the write page (reads, scans, MIFARE dumps, key
  // check and recovery). Each owner marks only itself, so a disposed page
  // can never clear a task that a newer page instance started.
  final Set<Object> _deviceTasks = {};
  bool get deviceTaskActive => _deviceTasks.isNotEmpty;
  void setDeviceTask(Object owner, bool active) =>
      active ? _deviceTasks.add(owner) : _deviceTasks.remove(owner);
  bool pluginRunActive = false; // A plugin run window is open
  // A read requested by a deep link, waiting for the Read Card page to
  // start it. The page clears it as soon as it takes the request.
  final ValueNotifier<ReadLinkAction?> pendingLinkRead = ValueNotifier(null);

  // Flashing easter egg
  bool easterEgg = false;
  dynamic _suppressedAutoReconnectPort;

  GlobalKey navigationRailKey = GlobalKey();
  Size? navigationRailSize;

  void changesMade() {
    notifyListeners();
  }

  void watchSync(SyncService sync) {
    sync.onRemoteChange = (collections) {
      if (collections.contains('plugins')) PluginStore.remoteChanges.value++;
      changesMade();
    };
  }

  void onConnectorStateChanged() {
    if (connector == null || !connector!.connected) {
      communicator = null;
      progress = null;
      pendingLinkRead.value = null;
    }
    notifyListeners();
  }

  bool isAutoReconnectSuppressed(dynamic devicePort) {
    return _suppressedAutoReconnectPort == devicePort;
  }

  void clearAutoReconnectSuppression([dynamic devicePort]) {
    if (devicePort == null || _suppressedAutoReconnectPort == devicePort) {
      _suppressedAutoReconnectPort = null;
    }
  }

  void syncAutoReconnectSuppression(Iterable<dynamic> visiblePorts) {
    if (_suppressedAutoReconnectPort == null) {
      return;
    }

    for (final port in visiblePorts) {
      if (port == _suppressedAutoReconnectPort) {
        return;
      }
    }

    _suppressedAutoReconnectPort = null;
  }

  Future<void> disconnect({bool manual = false}) async {
    final suppressedPort = manual ? connector?.activeDevicePort : null;
    await connector?.performDisconnect();
    if (manual && suppressedPort != null) {
      _suppressedAutoReconnectPort = suppressedPort;
    }
    communicator = null;
    progress = null;
    pendingLinkRead.value = null;
    notifyListeners();
  }

  void setProgressBar(dynamic value) {
    progress = value;
    notifyListeners();
  }
}

class MainPage extends StatefulWidget {
  const MainPage({super.key, required this.sharedPreferencesProvider});

  final SharedPreferencesProvider sharedPreferencesProvider;

  @override
  State<MainPage> createState() => _MainPageState();
}

class _MainPageState extends State<MainPage> {
  var selectedIndex = 0;

  // Both URL schemes share the same host-to-page mapping.
  static const _deepLinkSchemes = {'chameleonultra', 'cugui'};

  final AppLinks _appLinks = AppLinks();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<Uri>? _linkSubscription;
  bool _handlingPluginLink = false;
  bool _handlingActionLink = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => updateNavigationRailWidth(context));
    // uriLinkStream also replays the link that launched the app (cold start),
    // so getInitialLink() is not needed and would deliver that link twice.
    _linkSubscription = _appLinks.uriLinkStream.listen(
      _handleDeepLink,
      onError: _onDeepLinkError,
    );
  }

  void _onDeepLinkError(Object error, StackTrace stackTrace) {
    final log = mounted
        ? Provider.of<ChameleonGUIState>(context, listen: false).log
        : null;
    if (log != null) {
      log.e('Deep link error', error: error, stackTrace: stackTrace);
    } else {
      debugPrint('Deep link error: $error');
    }
  }

  void _handleDeepLink(Uri uri) {
    if (!mounted || !_deepLinkSchemes.contains(uri.scheme)) {
      return;
    }
    // chameleonultra://plugin/run?id=...: run an installed plugin.
    if (uri.host.toLowerCase() == 'plugin') {
      _handlePluginLink(uri);
      return;
    }
    // chameleonultra://read/hf or chameleonultra://slots/activate?slot=1:
    // start a read or activate a slot. Without a path these are page links.
    if (const {'read', 'slots'}.contains(uri.host.toLowerCase()) &&
        uri.pathSegments.isNotEmpty) {
      _handleActionLink(uri);
      return;
    }
    // chameleonultra://<action>[?param=value] or cugui://<action>[?param=value]
    final target = switch (uri.host.toLowerCase()) {
      'home' || 'connect' => 0,
      'slots' || 'slot-manager' => 1,
      'cards' || 'saved-cards' => 2,
      'read' => 3,
      'write' => 4,
      'tools' => 5,
      'plugins' => 6,
      'settings' => 7,
      _ => -1,
    };
    if (target < 0) {
      return;
    }
    // A sub-page or dialog is open on top of the main page, or the page is
    // writing a card: switching pages would dispose it, so ignore the link.
    final appState = Provider.of<ChameleonGUIState>(context, listen: false);
    if (appState.writeInProgress ||
        (_navigatorKey.currentState?.canPop() ?? false)) {
      final log = appState.log;
      if (log != null) {
        log.i('Deep link ignored, a write, sub-page or dialog is active: $uri');
      } else {
        debugPrint(
          'Deep link ignored, a write, sub-page or dialog is active: $uri',
        );
      }
      return;
    }
    // Pages 1, 3 and 4 need a connected device; build() already falls back
    // to the connect page when the device is offline.
    if (selectedIndex != target) {
      setState(() {
        selectedIndex = target;
      });
    }
  }

  /// Handles `chameleonultra://plugin/run?id=...&repo=...&input=...`.
  /// Never runs code on its own: the user confirms first.
  Future<void> _handlePluginLink(Uri uri) async {
    final context = _navigatorKey.currentContext;
    if (context == null) {
      // Cold start: the navigator is not built yet.
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _handlePluginLink(uri));
      return;
    }
    final localizations = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final appState = Provider.of<ChameleonGUIState>(context, listen: false);
    // Same rule as page links, plus no device task or plugin run in flight.
    if (_handlingPluginLink ||
        _handlingActionLink ||
        appState.pendingLinkRead.value != null ||
        appState.pluginRunActive ||
        appState.writeInProgress ||
        appState.deviceTaskActive ||
        (_navigatorKey.currentState?.canPop() ?? false)) {
      messenger.showSnackBar(
          SnackBar(content: Text(localizations.plugin_link_busy)));
      return;
    }
    _handlingPluginLink = true;
    try {
      final launch = PluginLaunch.parse(uri);
      if (launch == null) return;
      final plugin = launch.find(await PluginStore().load());
      if (plugin == null) {
        messenger.showSnackBar(SnackBar(
            content: Text(localizations.plugin_link_not_found(launch.id))));
        return;
      }
      if (!context.mounted) return;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(localizations.plugin_link_title(plugin.name)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(localizations.plugin_link_message),
                const SizedBox(height: 16),
                Text(localizations.plugin_link_id(launch.id)),
                if (launch.input case final input?) ...[
                  const SizedBox(height: 8),
                  Text(localizations.plugin_link_input),
                  Text(input, style: const TextStyle(fontFamily: 'RobotoMono')),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(localizations.cancel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(localizations.plugin_link_run),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted || !context.mounted) return;
      setState(() => selectedIndex = 6); // Plugins page
      final started =
          await runPlugin(context, appState, plugin, input: launch.input);
      if (!started) {
        messenger.showSnackBar(
            SnackBar(content: Text(localizations.plugin_link_busy)));
      }
    } on FormatException catch (error) {
      messenger.showSnackBar(SnackBar(
          content: Text(localizations.plugin_link_invalid(error.message))));
    } finally {
      _handlingPluginLink = false;
    }
  }

  /// Handles the read and slot links described in [LinkAction].
  /// Sends nothing unless a device is connected and nothing else is running.
  Future<void> _handleActionLink(Uri uri) async {
    final context = _navigatorKey.currentContext;
    if (context == null) {
      // Cold start: the navigator is not built yet.
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _handleActionLink(uri));
      return;
    }
    final localizations = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final appState = Provider.of<ChameleonGUIState>(context, listen: false);
    // Same rule as plugin links: one thing at a time.
    if (_handlingActionLink ||
        _handlingPluginLink ||
        appState.pendingLinkRead.value != null ||
        appState.pluginRunActive ||
        appState.writeInProgress ||
        appState.deviceTaskActive ||
        (_navigatorKey.currentState?.canPop() ?? false)) {
      messenger.showSnackBar(
          SnackBar(content: Text(localizations.plugin_link_busy)));
      return;
    }
    _handlingActionLink = true;
    try {
      final action = LinkAction.parse(uri);
      if (action == null) return;
      final connector = appState.connector;
      final communicator = appState.communicator;
      if (communicator == null ||
          connector == null ||
          !connector.connected ||
          connector.isDFU ||
          connector.pendingConnection) {
        messenger.showSnackBar(
            SnackBar(content: Text(localizations.link_action_no_device)));
        return;
      }
      switch (action) {
        case ReadLinkAction():
          // Same answer as the page's own buttons: only the Ultra reads.
          if (connector.device != ChameleonDevice.ultra) {
            messenger.showSnackBar(
                SnackBar(content: Text(localizations.lite_no_read)));
            return;
          }
          // ReadCardPage is built without arguments, so it picks the
          // request up from the app state once it is on screen.
          appState.pendingLinkRead.value = action;
          if (mounted && selectedIndex != 3) {
            setState(() => selectedIndex = 3); // Read Card page
          }
        case ActivateSlotLinkAction(:final slot):
          appState.setDeviceTask(this, true);
          try {
            // A disabled slot cannot emulate anything: leave the device alone.
            if (!(await communicator.getEnabledSlots())[slot - 1].any()) {
              messenger.showSnackBar(SnackBar(
                  content:
                      Text(localizations.link_action_slot_disabled(slot))));
              return;
            }
            await _switchSlot(communicator, slot);
            appState.changesMade();
            messenger.showSnackBar(SnackBar(
                content: Text(localizations.link_action_slot_activated(slot))));
          } catch (error) {
            appState.log?.e('Slot link failed', error: error);
            messenger.showSnackBar(SnackBar(
                content: Text(localizations.link_action_slot_failed(slot))));
          } finally {
            appState.setDeviceTask(this, false);
          }
        case StepSlotLinkAction(:final step):
          appState.setDeviceTask(this, true);
          try {
            final enabled = [
              for (final slot in await communicator.getEnabledSlots())
                slot.any(),
            ];
            final active = await communicator.getActiveSlot();
            final target =
                nextEnabledSlot(active: active, enabled: enabled, step: step);
            if (target == null) {
              messenger.showSnackBar(SnackBar(
                  content:
                      Text(localizations.link_action_no_other_slot(active + 1))));
              return;
            }
            await _switchSlot(communicator, target + 1);
            appState.changesMade();
            messenger.showSnackBar(SnackBar(
                content: Text(
                    localizations.link_action_slot_activated(target + 1))));
          } catch (error) {
            appState.log?.e('Slot link failed', error: error);
            messenger.showSnackBar(SnackBar(
                content: Text(localizations.link_action_step_failed)));
          } finally {
            appState.setDeviceTask(this, false);
          }
      }
    } on FormatException catch (error) {
      messenger.showSnackBar(SnackBar(
          content: Text(localizations.link_action_invalid(error.message))));
    } finally {
      _handlingActionLink = false;
    }
  }

  /// Activates [slot], numbered 1 to 8 as the GUI shows it, and reads it back,
  /// so a device that did not switch is reported instead of looking done.
  Future<void> _switchSlot(
      ChameleonCommunicator communicator, int slot) async {
    await communicator.activateSlot(slot - 1);
    // activateSlot() drops the reply, so ask the device.
    if (await communicator.getActiveSlot() != slot - 1) {
      throw StateError('Slot $slot is not active');
    }
  }

  @override
  void dispose() {
    _linkSubscription?.cancel();
    super.dispose();
  }

  @override
  void reassemble() async {
    // Disconnect on reload
    var appState = Provider.of<ChameleonGUIState>(context, listen: false);
    await appState.disconnect();

    super.reassemble();
  }

  AbstractSerial getConnector(ChameleonGUIState appState) {
    if (appState._sharedPreferencesProvider!.isEmulatedChameleon()) {
      return EmulatorSerial(log: appState.log!);
    }

    if (Platform.isMacOS) {
      return MacOSSerial(log: appState.log!);
    }

    if (Platform.isAndroid) {
      return AndroidSerial(log: appState.log!);
    }

    if (Platform.isIOS) {
      return BLESerial(log: appState.log!);
    }

    return NativeSerial(log: appState.log!);
  }

  Logger getLogger(ChameleonGUIState appState) {
    if (appState._sharedPreferencesProvider!.isDebugLogging() &&
        appState._sharedPreferencesProvider!.isDebugMode()) {
      return Logger(
        output: SharedPreferencesLogger(appState._sharedPreferencesProvider!),
        printer: PrettyPrinter(
          noBoxingByDefault: true,
        ),
        filter: ChameleonLogFilter(),
      );
    } else {
      return Logger();
    }
  }

  @override
  Widget build(BuildContext context) {
    var appState = context.watch<ChameleonGUIState>();
    appState._sharedPreferencesProvider = widget.sharedPreferencesProvider;
    appState.log ??= getLogger(appState);
    appState.connector ??= getConnector(appState);
    appState.connector!.connectionStateCallback =
        appState.onConnectorStateChanged;

    if (appState.sharedPreferencesProvider.getSideBarAutoExpansion()) {
      double width = MediaQuery.of(context).size.width;
      if (width >= 600) {
        appState.sharedPreferencesProvider.setSideBarExpanded(true);
      } else {
        appState.sharedPreferencesProvider.setSideBarExpanded(false);
      }
    }

    appState.devMode = appState.sharedPreferencesProvider.isDebugMode();

    Widget page; // Set Page
    if (!appState.connector!.connected &&
        selectedIndex != 0 &&
        selectedIndex != 2 &&
        selectedIndex != 5 &&
        selectedIndex != 6 &&
        selectedIndex != 7 &&
        selectedIndex != 8) {
      // Offline pages remain available without a device.
      selectedIndex = 0;
    }
    if (appState.connector!.connected && appState.connector!.isDFU) {
      // The rail is hidden in DFU mode and the wakelock is tied to the
      // flashing page, so always show it while flashing firmware.
      selectedIndex = 0;
    }

    switch (selectedIndex) {
      // Sidebar Navigation
      case 0:
        if (appState.connector!.pendingConnection) {
          page = const PendingConnectionPage();
        } else {
          if (appState.connector!.connected) {
            if (appState.connector!.isDFU) {
              page = const FlashingPage();
            } else {
              page = const HomePage();
            }
          } else {
            page = const ConnectPage();
          }
        }
        break;
      case 1:
        page = const SlotManagerPage();
        break;
      case 2:
        page = const SavedCardsPage();
        break;
      case 3:
        page = const ReadCardPage();
        break;
      case 4:
        page = const WriteCardPage();
        break;
      case 5:
        page = const ToolsPage();
        break;
      case 6:
        page = const PluginsPage();
        break;
      case 7:
        page = const SettingsMainPage();
        break;
      case 8:
        page = const DebugPage();
        break;
      default:
        throw UnimplementedError('no widget for $selectedIndex');
    }

    try {
      WakelockPlus.toggle(enable: page is FlashingPage);
    } catch (_) {}

    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'Chameleon Ultra GUI', // App Name
      locale: widget.sharedPreferencesProvider.getLocale(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
            seedColor: widget.sharedPreferencesProvider.getThemeColor()),
        brightness: Brightness.light,
        appBarTheme: AppBarTheme(
            systemOverlayStyle: SystemUiOverlayStyle(
                statusBarColor: ColorScheme.fromSeed(
                        seedColor:
                            widget.sharedPreferencesProvider.getThemeColor(),
                        brightness: Brightness.light)
                    .surface,
                statusBarBrightness: Brightness.light,
                statusBarIconBrightness: Brightness.dark)),
      ).useCustomSystemFont(Brightness.light),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
            seedColor: widget.sharedPreferencesProvider.getThemeColor(),
            brightness: Brightness.dark),
        brightness: Brightness.dark,
        appBarTheme: AppBarTheme(
            systemOverlayStyle: SystemUiOverlayStyle(
                statusBarColor: ColorScheme.fromSeed(
                        seedColor:
                            widget.sharedPreferencesProvider.getThemeColor(),
                        brightness: Brightness.dark)
                    .surface,
                statusBarBrightness: Brightness.dark,
                statusBarIconBrightness: Brightness.light)),
      ).useCustomSystemFont(Brightness.dark),
      themeMode: widget.sharedPreferencesProvider.getTheme(), // Dark Theme
      home: LayoutBuilder(// Build Page
          builder: (context, constraints) {
        return SafeArea(
          left: false,
          right: false,
          top: false,
          bottom: true,
          child: Scaffold(
              body: Row(
                children: [
                  (!appState.connector!.isDFU || !appState.connector!.connected)
                      ? SafeArea(
                          child: NavigationRail(
                            key: appState.navigationRailKey,
                            // Sidebar
                            extended: appState.sharedPreferencesProvider
                                .getSideBarExpanded(),
                            destinations: [
                              // Sidebar Items
                              NavigationRailDestination(
                                icon: const Icon(Icons.home),
                                label: Text(
                                    AppLocalizations.of(context)!.home), // Home
                              ),
                              NavigationRailDestination(
                                disabled: !appState.connector!.connected,
                                icon: const Icon(Icons.widgets),
                                label: Text(
                                    AppLocalizations.of(context)!.slot_manager),
                              ),
                              NavigationRailDestination(
                                icon: const Icon(Icons.auto_awesome_motion),
                                label: Text(
                                    AppLocalizations.of(context)!.saved_cards),
                              ),
                              NavigationRailDestination(
                                disabled: !appState.connector!.connected,
                                icon: const Icon(Icons.sensors),
                                label: Text(
                                    AppLocalizations.of(context)!.read_card),
                              ),
                              NavigationRailDestination(
                                disabled: !appState.connector!.connected,
                                icon: const Icon(Icons.system_update_alt),
                                label: Text(
                                    AppLocalizations.of(context)!.write_card),
                              ),
                              NavigationRailDestination(
                                icon: const Icon(Icons.handyman),
                                label:
                                    Text(AppLocalizations.of(context)!.tools),
                              ),
                              NavigationRailDestination(
                                icon: const Icon(Icons.extension),
                                label: Text(AppLocalizations.of(context)!.plugins),
                              ),
                              NavigationRailDestination(
                                icon: const Icon(Icons.settings),
                                label: Text(
                                    AppLocalizations.of(context)!.settings),
                              ),
                              if (appState.devMode)
                                NavigationRailDestination(
                                  icon: const Icon(Icons.bug_report),
                                  label: Text(
                                      '🐞 ${AppLocalizations.of(context)!.debug} 🐞'),
                                ),
                            ],
                            selectedIndex: selectedIndex,
                            onDestinationSelected: (value) {
                              setState(() {
                                selectedIndex = value;
                              });
                            },
                          ),
                        )
                      : const SizedBox(),
                  Expanded(
                    child: Container(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      child: page,
                    ),
                  ),
                ],
              ),
              bottomNavigationBar: const BottomProgressBar()),
        );
      }),
    );
  }
}

class BottomProgressBar extends StatelessWidget {
  const BottomProgressBar({super.key});

  @override
  Widget build(BuildContext context) {
    var appState = context.watch<ChameleonGUIState>();
    return (appState.connector!.connected && appState.connector!.isDFU)
        ? LinearProgressIndicator(
            value: appState.progress,
            backgroundColor: Colors.grey[300],
            valueColor: const AlwaysStoppedAnimation<Color>(Colors.blue),
          )
        : const SizedBox();
  }
}
