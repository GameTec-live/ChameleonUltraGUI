@Timeout(Duration(seconds: 30))
library;

import 'dart:convert';

import 'package:chameleonultragui/sync/backend.dart';
import 'package:chameleonultragui/sync/crypto.dart';
import 'package:chameleonultragui/sync/engine.dart';
import 'package:chameleonultragui/sync/hlc.dart';
import 'package:chameleonultragui/sync/local_source.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

/// The app before it knew the `confirm_delete` setting and plugins.
class OldSource extends PreferencesSource {
  OldSource(super.prefs);

  @override
  bool supports(String collection, String id) =>
      collection != 'plugins' && id != 'confirm_delete';

  @override
  Map<String, Map<String, String>> read() {
    final data = super.read()..remove('plugins');
    data['settings']!.remove('confirm_delete');
    return data;
  }

  @override
  void writeAll(Map<String, Map<String, String?>> changes) => super.writeAll({
    for (final MapEntry(key: collection, value: records) in changes.entries)
      collection: {
        for (final MapEntry(key: id, value: json) in records.entries)
          if (supports(collection, id)) id: json,
      },
  });
}

String plugin(String name) => jsonEncode({'id': 'p', 'name': name});

/// Records [OldSource] does not know: id, three values, and the preference
/// holding them with a value from before it was synced.
final unknown = {
  'settings': ('confirm_delete', ['true', 'false', 'true'], false),
  'plugins': ('p', [plugin('v1'), plugin('v2'), plugin('v3')], null),
};

void main() {
  const ledgerKey = 'ledger';
  late MemoryBackend backend;
  late Keychain keychain;
  late RecordingPreferences prefs;

  /// The other device, on the newest version.
  late MemorySource b;
  late SyncEngine engineB;
  var wall = 1000;

  void save(SyncEngine engine) =>
      prefs.setString(ledgerKey, jsonEncode(engine.ledger.toJson()));

  /// Starts the app on device A, as SyncService does.
  SyncEngine start(SyncSource source) {
    final stored = prefs.getString(ledgerKey);
    late final SyncEngine engine;
    engine = SyncEngine(
      source: source,
      backend: backend,
      vaultId: 'vault',
      keychain: keychain,
      hlc: Hlc('a', now: () => wall++),
      ledger: stored == null
          ? SyncLedger({}, bootstrapped: true)
          : SyncLedger.fromJson(jsonDecode(stored)),
      onApplied: () => save(engine),
    );
    save(engine);
    return engine;
  }

  /// Starts the app and syncs twice: once to pull, once more to push
  /// whatever the first round left behind.
  Future<SyncEngine> run(SyncSource source) async {
    final engine = start(source);
    await engine.sync();
    await engine.sync();
    save(engine);
    return engine;
  }

  /// Rewrites A's ledger entry for one of B's records to what apps without
  /// [RecordMeta.unapplied] stored: as if it was applied, or (settings only)
  /// as deleted here, with the upload still pending.
  void storeLikeOldEngine(String collection, String id, {bool gone = false}) {
    final ledger = SyncLedger.fromJson(jsonDecode(prefs.getString(ledgerKey)!));
    final theirs = engineB.ledger.records['$collection/$id']!;
    ledger.records['$collection/$id']!
      ..hash = gone
          ? ''
          : '${sha1.convert(utf8.encode(b.data[collection]![id]!))}'
      ..time = gone ? Hlc('a', now: () => wall++).next() : theirs.time
      ..dirty = gone
      ..deleted = gone;
    prefs.setString(ledgerKey, jsonEncode(ledger.toJson()));
  }

  setUp(() {
    backend = MemoryBackend();
    keychain = Keychain.create();
    prefs = RecordingPreferences();
    b = MemorySource();
    engineB = SyncEngine(
      source: b,
      backend: backend,
      vaultId: 'vault',
      keychain: keychain,
      hlc: Hlc('b', now: () => wall++),
      ledger: SyncLedger({}, bootstrapped: true),
    );
  });

  for (final MapEntry(key: collection, value: (id, values, before))
      in unknown.entries) {
    String? local() => PreferencesSource(prefs).read()[collection]?[id];

    group('unknown $collection', () {
      test('survive an old app and arrive after its upgrade', () async {
        if (before != null) prefs.setBool(id, before);
        b.write(collection, id, values[0]);
        b.write('settings', 'app_theme', '1');
        await engineB.sync();
        final old = await run(OldSource(prefs));
        await engineB.sync();
        expect(b.data[collection]![id], values[0]);
        // Not offered for restoring: the old app could not store it.
        expect(old.recent().map((entry) => entry.$2), ['app_theme']);

        // Restarting and changes to the record do not matter either.
        b.write(collection, id, values[1]);
        await engineB.sync();
        await run(OldSource(prefs));
        b.write(collection, id, values[0]);
        await engineB.sync();
        await run(OldSource(prefs));
        await engineB.sync();
        expect(b.data[collection]![id], values[0]);

        final upgraded = await run(PreferencesSource(prefs));
        expect(local(), values[0]);
        await engineB.sync();
        expect(b.data[collection]![id], values[0]);

        // From here on it is a normal record.
        PreferencesSource(prefs).write(collection, id, values[1]);
        await upgraded.sync();
        await engineB.sync();
        expect(b.data[collection]![id], values[1]);
        b.write(collection, id, values[2]);
        await engineB.sync();
        await upgraded.sync();
        save(upgraded);
        expect(local(), values[2]);
        PreferencesSource(prefs).write(collection, id, null);
        await run(PreferencesSource(prefs));
        await engineB.sync();
        expect(b.data[collection], isNot(contains(id)));
        expect(b.data['settings']!['app_theme'], '1');
      });

      test('deleted elsewhere stay deleted after the upgrade', () async {
        if (before != null) prefs.setBool(id, before);
        b.write(collection, id, values[0]);
        await engineB.sync();
        await run(OldSource(prefs));
        b.write(collection, id, null);
        await engineB.sync();
        await run(OldSource(prefs));
        await run(PreferencesSource(prefs));
        await engineB.sync();
        expect(local(), isNull);
        expect(b.data[collection], isNot(contains(id)));
      });

      test('arrive even if the first pulls after the upgrade fail', () async {
        for (var i = 0; i < 5; i++) {
          b.write('cards', 'c$i', jsonEncode({'id': 'c$i', 'name': 'Card'}));
        }
        await engineB.sync();
        b.write(collection, id, values[0]);
        await engineB.sync();
        await run(OldSource(prefs));

        backend.pageSize = 2;
        var pulls = 0;
        backend.onPull = () {
          if ((++pulls).isEven) throw const SyncException('offline');
        };
        for (var i = 0; i < 2; i++) {
          final engine = start(PreferencesSource(prefs));
          await expectLater(engine.sync(), throwsA(isA<SyncException>()));
          save(engine);
        }
        backend.onPull = null;
        await run(PreferencesSource(prefs));
        await engineB.sync();
        expect(local(), values[0]);
        expect(b.data[collection]![id], values[0]);
        expect(b.data['cards'], hasLength(5));
      });
    });
  }
  for (final gone in [false, true]) {
    test(
      'a setting an older engine ${gone ? 'was about to delete' : 'took '
                'for applied'} is kept',
      () async {
        b.write('settings', 'confirm_delete', 'false');
        await engineB.sync();
        await run(OldSource(prefs));
        storeLikeOldEngine('settings', 'confirm_delete', gone: gone);
        await run(OldSource(prefs));
        await engineB.sync();
        expect(b.data['settings'], {'confirm_delete': 'false'});
        await run(PreferencesSource(prefs));
        await engineB.sync();
        expect(b.data['settings'], {'confirm_delete': 'false'});
        expect(prefs.get('confirm_delete'), false);
      },
    );
  }

  test('a collection an older engine took for applied arrives, also if the '
      'app dies between any two writes', () async {
    final plugins = {
      for (final id in ['p', 'q', 'r'])
        id: jsonEncode({'id': id, 'name': 'Plugin'}),
    };
    plugins.forEach((id, json) => b.write('plugins', id, json));
    await engineB.sync();
    await run(OldSource(prefs));
    for (final id in plugins.keys) {
      storeLikeOldEngine('plugins', id);
    }
    final before = prefs.writes.length;
    backend.pageSize = 1;
    await run(PreferencesSource(prefs));
    final upgraded = prefs;
    for (var count = before; count <= upgraded.writes.length; count++) {
      prefs = upgraded.crashedAfter(count);
      await run(PreferencesSource(prefs));
      await engineB.sync();
      expect(b.data['plugins'], plugins, reason: 'after $count writes');
      expect(PreferencesSource(prefs).read()['plugins'], plugins);
    }
  });
}
