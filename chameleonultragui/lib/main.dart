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

  // Short device tasks (reads, scans). Each owner marks only itself, so a
  // disposed page can never clear a task that a newer page instance started.
  final Set<Object> _deviceTasks = {};
  void setDeviceTask(Object owner, bool active) =>
      active ? _deviceTasks.add(owner) : _deviceTasks.remove(owner);
  bool pluginRunActive = false; // A plugin run window is open

  // Device each running [runDeviceWork] belongs to
  final List<ChameleonCommunicator?> _deviceWork = [];

  /// Work on the connected device is running. Work left over from a device
  /// that has disconnected doesn't count.
  bool get deviceBusy => _deviceWork.contains(communicator);

  /// Anything is still using a device, so no plugin may start.
  bool get deviceTaskActive => _deviceTasks.isNotEmpty || _deviceWork.isNotEmpty;

  // Flashing easter egg
  bool easterEgg = false;
  dynamic _suppressedAutoReconnectPort;

  GlobalKey navigationRailKey = GlobalKey();
  Size? navigationRailSize;

  void changesMade() {
    notifyListeners();
  }

  /// Wraps long work on the device (recovery, dump, write, upload), so that
  /// [MainPage] keeps the page alive when the user switches tabs and keeps
  /// other pages off the device until the work is done.
  Future<void> runDeviceWork(Future<void> Function() work) async {
    final device = communicator;
    _deviceWork.add(device);
    notifyListeners();
    try {
      await work();
    } finally {
      _deviceWork.remove(device);
      notifyListeners();
    }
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

  // Page whose device work is running, see [ChameleonGUIState.runDeviceWork]
  int? _workPage;

  // Pages that stay mounted (but hidden) when another one is selected
  final Set<int> _keptPages = {};

  /// While work is running, only its own page may use the device. Saved cards
  /// and settings don't need it.
  bool _isBlocked(ChameleonGUIState appState, int page) =>
      appState.deviceBusy &&
      page != (_workPage ?? selectedIndex) &&
      page != 2 &&
      page != 7;

  /// Icon in the navigation rail, with a dot while hidden work is running.
  Widget _railIcon(int page, IconData icon) => Badge(
      isLabelVisible: page == _workPage && page != selectedIndex,
      child: Icon(icon));

  // Both URL schemes share the same host-to-page mapping.
  static const _deepLinkSchemes = {'chameleonultra', 'cugui'};

  final AppLinks _appLinks = AppLinks();
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<Uri>? _linkSubscription;
  bool _handlingPluginLink = false;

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
    // A sub-page or dialog is open on top of the main page, or another page is
    // working with the device: ignore the link.
    final appState = Provider.of<ChameleonGUIState>(context, listen: false);
    if (_isBlocked(appState, target) ||
        (_navigatorKey.currentState?.canPop() ?? false)) {
      final log = appState.log;
      if (log != null) {
        log.i('Deep link ignored, device work, sub-page or dialog active: $uri');
      } else {
        debugPrint(
          'Deep link ignored, device work, sub-page or dialog active: $uri',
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
        appState.pluginRunActive ||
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
      // Work may have started while the prompt was open
      var started = false;
      if (!appState.deviceTaskActive) {
        setState(() => selectedIndex = 6); // Plugins page
        started =
            await runPlugin(context, appState, plugin, input: launch.input);
      }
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

  Widget _buildPage(ChameleonGUIState appState, int index) => switch (index) {
        // Sidebar Navigation
        0 when appState.connector!.pendingConnection =>
          const PendingConnectionPage(),
        0 when !appState.connector!.connected => const ConnectPage(),
        0 when appState.connector!.isDFU => const FlashingPage(),
        0 => const HomePage(),
        1 => const SlotManagerPage(),
        2 => const SavedCardsPage(),
        3 => const ReadCardPage(),
        4 => const WriteCardPage(),
        5 => const ToolsPage(),
        6 => const PluginsPage(),
        7 => const SettingsMainPage(),
        8 => const DebugPage(),
        _ => throw UnimplementedError('no widget for $index'),
      };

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

    if (appState.connector!.connected && !appState.connector!.isDFU) {
      _workPage = appState.deviceBusy ? _workPage ?? selectedIndex : null;
      if (_workPage != null) {
        _keptPages.add(_workPage!);
      } else {
        // The outcome of hidden work has been seen. Slots are always reloaded.
        _keptPages.removeAll([selectedIndex, 1]);
      }
      if (selectedIndex == 3) {
        _keptPages.add(3); // Keep the read result, even when idle
      }
    } else {
      _workPage = null;
      _keptPages.clear();
    }

    final page = _buildPage(appState, selectedIndex);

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
                                disabled: _isBlocked(appState, 0),
                                icon: const Icon(Icons.home),
                                label: Text(
                                    AppLocalizations.of(context)!.home), // Home
                              ),
                              NavigationRailDestination(
                                disabled: !appState.connector!.connected ||
                                    _isBlocked(appState, 1),
                                icon: _railIcon(1, Icons.widgets),
                                label: Text(
                                    AppLocalizations.of(context)!.slot_manager),
                              ),
                              NavigationRailDestination(
                                icon: const Icon(Icons.auto_awesome_motion),
                                label: Text(
                                    AppLocalizations.of(context)!.saved_cards),
                              ),
                              NavigationRailDestination(
                                disabled: !appState.connector!.connected ||
                                    _isBlocked(appState, 3),
                                icon: _railIcon(3, Icons.sensors),
                                label: Text(
                                    AppLocalizations.of(context)!.read_card),
                              ),
                              NavigationRailDestination(
                                disabled: !appState.connector!.connected ||
                                    _isBlocked(appState, 4),
                                icon: _railIcon(4, Icons.system_update_alt),
                                label: Text(
                                    AppLocalizations.of(context)!.write_card),
                              ),
                              NavigationRailDestination(
                                disabled: _isBlocked(appState, 5),
                                icon: const Icon(Icons.handyman),
                                label:
                                    Text(AppLocalizations.of(context)!.tools),
                              ),
                              NavigationRailDestination(
                                disabled: _isBlocked(appState, 6),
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
                                  disabled: _isBlocked(appState, 8),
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
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          for (final index in {..._keptPages, selectedIndex})
                            Visibility(
                              key: ValueKey(index),
                              visible: index == selectedIndex,
                              maintainState: true,
                              // Idle hidden pages skip rebuilds until shown
                              child: InheritedProvider.value(
                                value: appState,
                                updateShouldNotify: (_, _) =>
                                    index == selectedIndex ||
                                    index == _workPage,
                                child: _buildPage(appState, index),
                              ),
                            ),
                        ],
                      ),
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
