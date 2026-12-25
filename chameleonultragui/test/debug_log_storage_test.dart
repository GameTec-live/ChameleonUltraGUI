import 'dart:ui' show AppExitResponse;

import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/sharedprefsprovider.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// In-memory preferences that record every write of the stored log lines.
class _RecordingStore extends InMemorySharedPreferencesStore {
  _RecordingStore(List<String> stored)
    : super.withData({'flutter.debug_logging_value': stored});

  final List<List<String>> writes = [];

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    if (key == 'flutter.debug_logging_value' && value is List<String>) {
      writes.add(value);
    }
    return super.setValue(valueType, key, value);
  }
}

void main() {
  final provider = SharedPreferencesProvider();

  Future<_RecordingStore> load([List<String> stored = const []]) async {
    SharedPreferences.resetStatic();
    final store = _RecordingStore(stored);
    SharedPreferencesStorePlatform.instance = store;
    await provider.load();
    return store;
  }

  testWidgets('many lines are written once per second, not once per line', (
    tester,
  ) async {
    final store = await load(['stored']);
    final output = SharedPreferencesLogger(provider);
    final event = LogEvent(Level.debug, '');

    for (var i = 0; i < 100; i++) {
      output.output(OutputEvent(event, ['a$i', 'b$i']));
      await tester.pump(const Duration(milliseconds: 9));
    }
    expect(store.writes, isEmpty);
    expect(provider.getLogLines(), hasLength(201));
    expect(provider.getLogLines().last, 'b99');

    await tester.pump(const Duration(milliseconds: 100));
    expect(store.writes.single, provider.getLogLines());
    expect(store.writes.single.first, 'stored');

    // Nothing new: no further writes. A new line starts a new batch.
    await tester.pump(const Duration(seconds: 5));
    expect(store.writes, hasLength(1));
    provider.addLogLine('next');
    await tester.pump(const Duration(seconds: 1));
    expect(store.writes, hasLength(2));
    expect(store.writes.last.last, 'next');
  });

  testWidgets('keeps the newest 5000 lines', (tester) async {
    final store = await load(List.generate(4999, (i) => 'old$i'));
    for (var i = 0; i < 3; i++) {
      provider.addLogLine('new$i');
    }
    await provider.flushLogLines();

    expect(store.writes.single, hasLength(5000));
    expect(store.writes.single.first, 'old2');
    expect(store.writes.single.last, 'new2');
    expect(provider.getLogLines(), store.writes.single);
  });

  testWidgets('clearing drops stored and pending lines', (tester) async {
    final store = await load(['stored']);
    provider.addLogLine('pending');
    provider.clearLogLines();

    expect(provider.getLogLines(), isEmpty);
    await tester.pump(const Duration(seconds: 5));
    expect(store.writes, [isEmpty]);
  });

  testWidgets('flushes when the app is hidden or asked to exit', (
    tester,
  ) async {
    final store = await load();
    final listener = provider.flushLogLinesOnExit();
    addTearDown(listener.dispose);

    provider.addLogLine('before pause');
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    expect(store.writes, [
      ['before pause'],
    ]);

    provider.addLogLine('before exit');
    expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
    expect(store.writes.last, ['before pause', 'before exit']);
    expect(store.writes, hasLength(2));
  });
}
