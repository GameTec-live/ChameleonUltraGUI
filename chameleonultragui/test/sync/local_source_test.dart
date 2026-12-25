@Timeout(Duration(seconds: 30))
library;

import 'dart:convert';

import 'package:chameleonultragui/sync/backend.dart';
import 'package:chameleonultragui/sync/crypto.dart';
import 'package:chameleonultragui/sync/engine.dart';
import 'package:chameleonultragui/sync/hlc.dart';
import 'package:chameleonultragui/sync/local_source.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

String card(String id, String name) => jsonEncode({'id': id, 'name': name});

void main() {
  test('a batch equals single writes but writes each preference once', () {
    final before = {
      'cards': [for (var i = 0; i < 4; i++) card('c$i', 'old')],
      'locale': 'de',
    };
    final changes = {
      'cards': {
        'c2': card('c2', 'new'),
        'c0': null,
        'c9': card('c9', 'added'),
        'gone': null,
      },
      'plugins': {'p': card('p', 'Plugin')},
      'settings': {
        'app_theme': '2',
        'confirm_delete': 'false',
        'locale': null,
        'debug': 'true', // Not synced: ignored.
      },
      '_devices': {'d': '{"name":"D"}'},
      '_vault': {'meta': '{}'},
    };
    final single = RecordingPreferences(before);
    final batch = RecordingPreferences(before);
    for (final MapEntry(key: collection, value: records) in changes.entries) {
      for (final MapEntry(key: id, value: json) in records.entries) {
        PreferencesSource(single).write(collection, id, json);
      }
    }
    PreferencesSource(batch).writeAll(changes);
    expect(batch.values, single.values);
    expect(batch.getStringList('cards'), [
      card('c1', 'old'),
      card('c2', 'new'),
      card('c3', 'old'),
      card('c9', 'added'),
    ]);
    expect(
      batch.writes.map((write) => write.$1),
      unorderedEquals([
        'cards',
        'plugins_v1',
        'app_theme',
        'confirm_delete',
        'locale',
        'sync_internal_v1',
      ]),
    );
  });

  test('a malformed value fails the batch before anything is written', () {
    final prefs = RecordingPreferences();
    expect(
      () => PreferencesSource(prefs).writeAll({
        'cards': {'c': card('c', 'Office')},
        'settings': {'app_theme': '{'},
      }),
      throwsFormatException,
    );
    expect(prefs.writes, isEmpty);
  });

  group('pulling into preferences', () {
    const ledgerKey = 'ledger';
    late MemoryBackend backend;
    late Keychain keychain;
    late MemorySource a;
    late SyncEngine engineA;
    var wall = 1000;

    /// An engine that keeps its ledger in [prefs], like SyncService. Without
    /// one the device is just joining.
    SyncEngine device(RecordingPreferences prefs) {
      final stored = prefs.getString(ledgerKey);
      late final SyncEngine engine;
      return engine = SyncEngine(
        source: PreferencesSource(prefs),
        backend: backend,
        vaultId: 'vault',
        keychain: keychain,
        hlc: Hlc('b', now: () => wall++),
        ledger: stored == null
            ? SyncLedger({})
            : SyncLedger.fromJson(jsonDecode(stored)),
        onApplied: () =>
            prefs.setString(ledgerKey, jsonEncode(engine.ledger.toJson())),
      );
    }

    setUp(() async {
      backend = MemoryBackend();
      keychain = Keychain.create();
      a = MemorySource();
      engineA = SyncEngine(
        source: a,
        backend: backend,
        vaultId: 'vault',
        keychain: keychain,
        hlc: Hlc('a', now: () => wall++),
        ledger: SyncLedger({}, bootstrapped: true),
      );
      for (var i = 0; i < 30; i++) {
        a.write('cards', 'c$i', card('c$i', 'v1'));
      }
      a.write('settings', 'app_theme', '2');
      await engineA.sync();
    });

    test('a page writes each preference once, data before ledger', () async {
      final prefs = RecordingPreferences();
      expect(await device(prefs).sync(), {'cards', 'settings'});
      expect(prefs.getStringList('cards'), hasLength(30));
      expect(prefs.writes.map((write) => write.$1), [
        'cards',
        'app_theme',
        ledgerKey,
      ]);
    });

    test('an edit made during the pull wins, the rest is applied', () async {
      final prefs = RecordingPreferences();
      final engine = device(prefs);
      await engine.sync();
      for (var i = 0; i < 3; i++) {
        a.write('cards', 'c$i', card('c$i', 'v2'));
      }
      await engineA.sync();
      backend.onPull = () {
        backend.onPull = null;
        prefs.setStringList('cards', [
          for (final item in prefs.getStringList('cards')!)
            item == card('c1', 'v1') ? card('c1', 'mine') : item,
        ]);
      };
      await engine.sync();
      await engineA.sync();
      expect(prefs.getStringList('cards')!.take(4), [
        card('c0', 'v2'),
        card('c1', 'mine'),
        card('c2', 'v2'),
        card('c3', 'v1'),
      ]);
      expect(a.data['cards']!['c1'], card('c1', 'mine'));
    });

    test('a later page failing keeps and reports the applied ones', () async {
      backend.pageSize = 10;
      final prefs = RecordingPreferences();
      var pulls = 0;
      backend.onPull = () {
        if (++pulls == 2) throw const SyncException('offline');
      };
      final changed = <String>{};
      await expectLater(
        device(prefs).sync(changed),
        throwsA(isA<SyncException>()),
      );
      expect(changed, {'cards'});
      expect(prefs.getStringList('cards'), hasLength(10));

      // The app restarts; meanwhile another device edited an applied card.
      final applied = jsonDecode(prefs.getStringList('cards')!.first)['id'];
      a.write('cards', applied, card(applied, 'v2'));
      await engineA.sync();
      await device(prefs).sync();
      expect(prefs.getStringList('cards'), hasLength(30));
      expect(prefs.getStringList('cards'), contains(card(applied, 'v2')));
    });

    test('a crash between any two writes loses and skips nothing', () async {
      final prefs = RecordingPreferences();
      await device(prefs).sync();
      a.write('cards', 'c0', null);
      a.write('cards', 'c1', card('c1', 'v2'));
      a.write('cards', 'new', card('new', 'v1'));
      a.write('settings', 'app_theme', '3');
      await engineA.sync();
      backend.pageSize = 2;
      await device(prefs).sync();
      expect(prefs.writes.length, greaterThan(6));

      for (var count = 0; count <= prefs.writes.length; count++) {
        final crashed = prefs.crashedAfter(count);
        await device(crashed).sync();
        await engineA.sync();
        expect(a.data['cards'], hasLength(30), reason: 'after $count writes');
        expect(a.data['cards']!['c0'], isNull);
        expect(a.data['cards']!['c1'], card('c1', 'v2'));
        expect(a.data['settings'], {'app_theme': '3'});
        expect(
          crashed.getStringList('cards'),
          unorderedEquals(a.data['cards']!.values),
        );
      }
    });
  });
}
