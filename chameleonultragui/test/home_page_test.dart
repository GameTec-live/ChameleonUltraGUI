import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:chameleonultragui/bridge/chameleon.dart';
import 'package:chameleonultragui/connector/serial_abstract.dart';
import 'package:chameleonultragui/connector/serial_emulator.dart';
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';
import 'package:chameleonultragui/gui/page/home.dart';
import 'package:chameleonultragui/helpers/definitions.dart';
import 'package:chameleonultragui/main.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = Logger(level: Level.off);

const _loadCommands = [
  ChameleonCommand.getSlotInfo,
  ChameleonCommand.getActiveSlot,
  ChameleonCommand.getDeviceCapabilities,
  ChameleonCommand.getBatteryChargeEx,
  ChameleonCommand.getAppVersion,
  ChameleonCommand.getGitVersion,
  ChameleonCommand.getDeviceMode,
];

class _FakeDevice extends ChameleonCommunicator {
  _FakeDevice({
    this.usedSlots = 3,
    this.gitVersion = 'v2.3.0-5-gabc1234',
    this.legacy = false,
    this.supported = true,
  }) : super(_log);

  int usedSlots;
  final String gitVersion;
  final bool legacy;
  final bool supported;
  int activeSlot = 0;
  final commands = <ChameleonCommand>[];
  final failing = <ChameleonCommand>{};

  /// Slots of the received setActiveSlot commands
  final slotChanges = <int>[];

  /// When set, setActiveSlot replies wait for it
  Completer<void>? slotReply;

  @override
  Future<ChameleonMessage?> sendCmd(
    ChameleonCommand cmd, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 5),
    bool skipReceive = false,
    bool firstRun = false,
  }) async {
    commands.add(cmd);
    if (cmd == ChameleonCommand.setActiveSlot) {
      slotChanges.add(data![0]);
      await slotReply?.future;
    }
    if (failing.contains(cmd)) throw TimeoutException('No reply');
    if (cmd == ChameleonCommand.setActiveSlot) activeSlot = data![0];

    final capabilities = [
      ChameleonCommand.getBatteryChargeEx,
      if (supported) ChameleonCommand.mf0UlcAuth,
    ];
    return ChameleonMessage(
      command: cmd.value,
      status: 0x68,
      data: Uint8List.fromList(switch (cmd) {
        ChameleonCommand.getSlotInfo => [
          for (var i = 0; i < 8; i++) ...[
            ...[0, i < usedSlots ? TagType.em410X.value : 0],
            ...[0, 0],
          ],
        ],
        ChameleonCommand.getActiveSlot => [activeSlot],
        ChameleonCommand.getDeviceCapabilities => [
          for (final c in capabilities) ...[c.value >> 8, c.value & 0xFF],
        ],
        ChameleonCommand.getBatteryChargeEx => [0x0F, 0xA0, 75, 3],
        ChameleonCommand.getAppVersion => legacy ? [0, 1] : [2, 3],
        ChameleonCommand.getGitVersion => ascii.encode(gitVersion),
        ChameleonCommand.getDeviceMode => [0],
        _ => [],
      }),
    );
  }
}

Future<ChameleonGUIState> _openHome(
  WidgetTester tester,
  _FakeDevice device, {
  bool settle = true,
  String? repository,
}) async {
  SharedPreferences.setMockInitialValues({'firmware_repository': ?repository});
  await SharedPreferencesProvider().load();
  await tester.binding.setSurfaceSize(const Size(1200, 1000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final appState = ChameleonGUIState(SharedPreferencesProvider())
    ..log = _log
    ..communicator = device
    ..connector = (EmulatorSerial(log: _log)
      ..connected = true
      ..device = ChameleonDevice.ultra
      ..portName = 'COM1');
  await tester.pumpWidget(_app(appState));
  if (settle) await tester.pumpAndSettle();
  return appState;
}

/// With [index] 1 the home page is kept alive but hidden.
Widget _app(ChameleonGUIState appState, {int index = 0}) =>
    ChangeNotifierProvider.value(
      value: appState,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: IndexedStack(
            index: index,
            children: const [HomePage(), Text('other page')],
          ),
        ),
      ),
    );

/// Position of the highlighted slot, 0-7
int _shownSlot(WidgetTester tester) => tester
    .widgetList<Icon>(
      find.byWidgetPredicate(
        (w) =>
            w is Icon &&
            (w.icon == Icons.circle || w.icon == Icons.circle_outlined),
      ),
    )
    .toList()
    .indexWhere((icon) => icon.color == Colors.red);

final _latest = 'def5678'.padRight(40, '0');

/// Answers GitHub requests and records them. Firmware downloads return no
/// valid archive, so flashing can never start.
http.Client _github(List<Uri> requests, {String compare = 'ahead'}) =>
    MockClient((request) async {
      requests.add(request.url);
      if (request.url.path.endsWith('/actions/artifacts')) {
        return http.Response(
          jsonEncode({
            'artifacts': [
              {
                'id': 1,
                'name': 'ultra-dfu-app',
                'expired': false,
                'workflow_run': {
                  'id': 1,
                  'head_branch': 'main',
                  'repository_id': 581338100,
                  'head_repository_id': 581338100,
                  'head_sha': _latest,
                },
              },
            ],
          }),
          200,
        );
      }
      if (request.url.path.contains('/compare/')) {
        return http.Response(jsonEncode({'status': compare}), 200);
      }
      return http.Response('[]', 200);
    });

bool _isDownload(Uri url) => url.host == 'nightly.link';

void main() {
  testWidgets('shows the page at once and loads without duplicate commands', (
    tester,
  ) async {
    final device = _FakeDevice();
    final appState = await _openHome(tester, device, settle: false);
    expect(find.text('Chameleon Ultra'), findsOneWidget);
    expect(find.text('Used Slots: …/8'), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.text('Used Slots: 3/8'), findsOneWidget);
    expect(find.text('2.3 (v2.3.0-5-gabc1234)'), findsOneWidget);
    expect(device.commands, _loadCommands);

    // Rebuilds don't query the device
    appState.changesMade();
    await tester.binding.setSurfaceSize(const Size(1300, 900));
    await tester.pumpAndSettle();
    expect(device.commands, _loadCommands);
  });

  testWidgets('switching the mode only sends the mode', (tester) async {
    final device = _FakeDevice();
    await _openHome(tester, device);
    device.commands.clear();

    await tester.tap(find.byTooltip('Go to reader mode'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Go to emulator mode'), findsOneWidget);
    expect(device.commands, [ChameleonCommand.changeDeviceMode]);
  });

  testWidgets('reloads after a reconnect and when shown again', (tester) async {
    final appState = await _openHome(tester, _FakeDevice());

    final device = _FakeDevice(usedSlots: 5);
    appState.communicator = device;
    appState.changesMade();
    await tester.pump();
    expect(find.text('Used Slots: 3/8'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Used Slots: 5/8'), findsOneWidget);
    expect(device.commands, _loadCommands);

    await tester.pumpWidget(_app(appState, index: 1));
    await tester.pumpAndSettle();
    device
      ..usedSlots = 6
      ..activeSlot = 4;
    expect(device.commands, _loadCommands);

    await tester.pumpWidget(_app(appState));
    await tester.pump();
    expect(find.text('Used Slots: 5/8'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Used Slots: 6/8'), findsOneWidget);
    expect(_shownSlot(tester), 4);
  });

  testWidgets('a failed load disconnects', (tester) async {
    final device = _FakeDevice()..failing.add(ChameleonCommand.getAppVersion);
    final appState = await _openHome(tester, device);
    expect(appState.communicator, isNull);
    expect(appState.connector!.connected, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('warns about legacy firmware once per connection', (
    tester,
  ) async {
    final appState = await _openHome(tester, _FakeDevice(legacy: true));
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(appState));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  group('slot arrows', () {
    final next = find.byTooltip('Next slot');

    testWidgets('send one command per tap', (tester) async {
      final device = _FakeDevice();
      await _openHome(tester, device);
      device.commands.clear();

      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(device.commands, [ChameleonCommand.setActiveSlot]);
      expect(device.activeSlot, 1);
      expect(_shownSlot(tester), 1);

      await tester.tap(find.byTooltip('Previous slot'));
      await tester.tap(find.byTooltip('Previous slot')); // Already at the first
      await tester.pumpAndSettle();
      expect(device.slotChanges, [1, 0]);
      expect(_shownSlot(tester), 0);
    });

    testWidgets('keep quick taps while the device is busy', (tester) async {
      final device = _FakeDevice()..slotReply = Completer();
      await _openHome(tester, device);

      await tester.tap(next);
      await tester.tap(next);
      await tester.pump();
      expect(_shownSlot(tester), 2);
      expect(device.slotChanges, [1]);

      device.slotReply!.complete();
      await tester.pumpAndSettle();
      expect(device.slotChanges, [1, 2]);
      expect(device.activeSlot, 2);
      expect(_shownSlot(tester), 2);
    });

    testWidgets('go back to the slot of the device after a failure', (
      tester,
    ) async {
      final device = _FakeDevice();
      await _openHome(tester, device);
      await tester.tap(next);
      await tester.pumpAndSettle();

      device
        ..failing.add(ChameleonCommand.setActiveSlot)
        ..slotReply = Completer();
      await tester.tap(next);
      await tester.tap(next);
      await tester.pump();
      expect(_shownSlot(tester), 3);

      device.slotReply!.complete();
      await tester.pumpAndSettle();
      expect(device.slotChanges, [1, 2, 3]);
      expect(_shownSlot(tester), 1);
    });

    testWidgets('drop waiting taps after a reconnect', (tester) async {
      final device = _FakeDevice()..slotReply = Completer();
      final appState = await _openHome(tester, device);
      await tester.tap(next);
      await tester.tap(next);

      final nextDevice = _FakeDevice();
      appState.communicator = nextDevice;
      appState.changesMade();
      device.slotReply!.complete();
      await tester.pumpAndSettle();
      expect(device.slotChanges, [1]);
      expect(nextDevice.slotChanges, isEmpty);
    });
  });

  group('firmware update', () {
    /// Opens the page and taps [button], returns the GitHub requests.
    Future<List<Uri>> check(
      WidgetTester tester,
      _FakeDevice device, {
      String compare = 'ahead',
      Finder? button,
      String? answer,
      String? repository,
    }) async {
      final requests = <Uri>[];
      await http.runWithClient(() async {
        await _openHome(tester, device, repository: repository);
        await tester.tap(button ?? find.byTooltip('Check for updates'));
        await tester.pumpAndSettle();
        if (answer != null) {
          expect(requests.where(_isDownload), isEmpty);
          await tester.tap(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.text(answer),
            ),
          );
          await tester.pumpAndSettle();
        }
      }, () => _github(requests, compare: compare));
      expect(
        device.commands,
        isNot(contains(ChameleonCommand.enterBootloader)),
      );
      return requests;
    }

    final warning = find.textContaining('could not be recognized');

    testWidgets('asks first and does nothing when cancelled', (tester) async {
      final requests = await check(tester, _FakeDevice());
      expect(find.text('Installed: 2.3 (v2.3.0-5-gabc1234)'), findsOneWidget);
      expect(find.text('Available: def5678'), findsOneWidget);
      expect(warning, findsNothing);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(requests.where(_isDownload), isEmpty);
    });

    testWidgets('downloads only after confirming', (tester) async {
      final requests = await check(tester, _FakeDevice(), answer: 'Update');
      expect(requests.where(_isDownload), hasLength(1));
      expect(find.textContaining('Update error'), findsOneWidget);
    });

    testWidgets('the outdated firmware banner asks too', (tester) async {
      final requests = await check(
        tester,
        _FakeDevice(supported: false),
        button: find.widgetWithText(TextButton, 'Update'),
        answer: 'Cancel',
      );
      expect(requests.where(_isDownload), isEmpty);
    });

    testWidgets('warns about a newer build', (tester) async {
      await check(tester, _FakeDevice(), compare: 'behind');
      expect(warning, findsOneWidget);
    });

    testWidgets('warns about a modified build', (tester) async {
      await check(tester, _FakeDevice(gitVersion: 'v2.3.0-5-gabc1234-dirty'));
      expect(warning, findsOneWidget);
    });

    testWidgets('asks only the configured repository', (tester) async {
      final requests = await check(
        tester,
        _FakeDevice(gitVersion: 'v2.3.0'),
        compare: 'diverged',
        repository: 'someone/fork',
        answer: 'Update',
      );
      expect(requests.map((url) => url.path), [
        '/repos/someone/fork/actions/artifacts',
        '/repos/someone/fork/tags',
        // The tag is unknown there, so there is no commit to compare
        '/repos/someone/fork/actions/artifacts',
        startsWith('/someone/fork/'),
      ]);
    });

    testWidgets('compares with the configured repository', (tester) async {
      final requests = await check(
        tester,
        _FakeDevice(),
        repository: 'someone/fork',
      );
      expect(
        requests.last.path,
        '/repos/someone/fork/compare/abc1234...$_latest',
      );
      expect(warning, findsNothing);
    });

    testWidgets('the warning names the configured repository', (tester) async {
      await check(
        tester,
        _FakeDevice(),
        compare: 'diverged',
        repository: 'someone/fork',
      );
      expect(find.textContaining('build from someone/fork'), findsOneWidget);
    });

    for (final (label, answer, downloads) in [
      ('Flash latest FW via DFU', 'Cancel', 0),
      ('Flash latest FW via DFU', 'Flash', 1),
      ('Flash .zip FW via DFU', 'Cancel', 0),
    ]) {
      testWidgets('device settings: $label, $answer', (tester) async {
        final device = _FakeDevice();
        final requests = <Uri>[];
        await http.runWithClient(() async {
          await _openHome(tester, device);
          await tester.tap(find.byTooltip('Device Settings'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ElevatedButton, label));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNWidgets(2));
          expect(requests, isEmpty);

          await tester.tap(find.widgetWithText(TextButton, answer));
          await tester.pumpAndSettle();
        }, () => _github(requests));
        expect(requests.where(_isDownload), hasLength(downloads));
        expect(
          device.commands,
          isNot(contains(ChameleonCommand.enterBootloader)),
        );
      });
    }

    testWidgets('does not ask when up to date', (tester) async {
      await check(tester, _FakeDevice(gitVersion: 'v2.3.0-9-gdef5678'));
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('up-to-date'), findsOneWidget);
    });
  });
}
