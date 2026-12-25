import 'dart:typed_data';

import 'package:chameleonultragui/sync/backend.dart';
import 'package:chameleonultragui/sync/local_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// In-memory [SyncSource]: collection -> id -> JSON.
class MemorySource implements SyncSource {
  final Map<String, Map<String, String>> data = {
    'cards': {},
    'settings': {},
    '_devices': {},
  };

  @override
  Map<String, Map<String, String>> read() => {
    for (final e in data.entries) e.key: Map.of(e.value),
  };

  @override
  bool supports(String collection, String id) => true;

  @override
  void write(String collection, String id, String? json) {
    final items = data.putIfAbsent(collection, () => {});
    json == null ? items.remove(id) : items[id] = json;
  }

  @override
  void writeAll(Map<String, Map<String, String?>> changes) => changes.forEach(
    (collection, records) =>
        records.forEach((id, json) => write(collection, id, json)),
  );
}

/// In-memory [SharedPreferences] that logs every write (null: removal).
class RecordingPreferences implements SharedPreferences {
  final Map<String, Object> values;
  final writes = <(String, Object?)>[];

  RecordingPreferences([Map<String, Object> values = const {}])
    : values = {...values};

  /// What is on disk when the app dies after the first [count] writes.
  RecordingPreferences crashedAfter(int count) {
    final crashed = RecordingPreferences();
    for (final (key, value) in writes.take(count)) {
      crashed._write(key, value);
    }
    return RecordingPreferences(crashed.values);
  }

  Future<bool> _write(String key, Object? value) async {
    writes.add((key, value));
    value == null ? values.remove(key) : values[key] = value;
    return true;
  }

  @override
  Object? get(String key) => values[key];
  @override
  String? getString(String key) => values[key] as String?;
  @override
  int? getInt(String key) => values[key] as int?;
  @override
  List<String>? getStringList(String key) =>
      (values[key] as List<String>?)?.toList();
  @override
  Future<bool> setBool(String key, bool value) => _write(key, value);
  @override
  Future<bool> setInt(String key, int value) => _write(key, value);
  @override
  Future<bool> setDouble(String key, double value) => _write(key, value);
  @override
  Future<bool> setString(String key, String value) => _write(key, value);
  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _write(key, value.toList());
  @override
  Future<bool> remove(String key) => _write(key, null);

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// In-memory backend with the server's compare-and-swap and history rules.
class MemoryBackend implements SyncBackend {
  final records = <String, (int, Uint8List)>{};
  final previous = <String, List<(int, Uint8List)>>{};
  var seq = 0;

  /// Records per pull; the client asks again for the rest.
  int pageSize = 500;

  /// Run while a pull or push is "in flight", e.g. to simulate a
  /// concurrent edit.
  void Function()? onPull;
  void Function()? onPush;

  @override
  SyncCapabilities get capabilities => const SyncCapabilities(
    realtime: false,
    history: true,
    serverEnforced: true,
  );

  @override
  Future<PullResult> pull(String cursor) async {
    onPull?.call();
    final since = int.tryParse(cursor) ?? 0;
    final changed = records.entries.where((e) => e.value.$1 > since).toList()
      ..sort((a, b) => a.value.$1.compareTo(b.value.$1));
    final page = changed.take(pageSize);
    final more = changed.length > pageSize;
    return PullResult(
      [for (final e in page) RemoteRecord(e.key, '${e.value.$1}', e.value.$2)],
      more ? '${page.last.value.$1}' : '$seq',
      more,
    );
  }

  @override
  Future<Map<String, String>> push(List<OutgoingRecord> batch) async {
    onPush?.call();
    final stale = batch.where(
      (r) => (records[r.key] == null ? '' : '${records[r.key]!.$1}') != r.base,
    );
    if (stale.isNotEmpty) throw const SyncException('conflict', 409);
    final versions = <String, String>{};
    for (final r in batch) {
      if (records[r.key] case final old?) {
        previous.putIfAbsent(r.key, () => []).insert(0, old);
      }
      records[r.key] = (++seq, r.blob);
      versions[r.key] = '$seq';
    }
    return versions;
  }

  @override
  Future<List<RemoteRecord>> history(String key) async => [
    for (final (version, blob) in [?records[key], ...?previous[key]])
      RemoteRecord(key, '$version', blob),
  ];

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
