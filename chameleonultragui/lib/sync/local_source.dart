import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// The app data the engine syncs, as `collection -> id -> JSON string`.
/// Values are the exact strings the app persists, so every device hashes and
/// stores byte-identical data.
abstract interface class SyncSource {
  /// Leaves out collections that were never stored on this device; one the
  /// user emptied is an empty map. The engine deletes what is missing from a
  /// present collection everywhere, but fetches an absent one again.
  Map<String, Map<String, String>> read();

  /// Whether this app version can store the record. If not, [write] ignores
  /// it and the engine leaves it alone until an update supports it.
  bool supports(String collection, String id);

  /// Inserts, replaces or (with `null`) deletes one record.
  void write(String collection, String id, String? json);

  /// [write] for many records, as `collection -> id -> JSON string or null`.
  /// Malformed values throw before anything is written.
  void writeAll(Map<String, Map<String, String?>> changes);
}

/// Settings that follow the user across devices. Everything else (sidebar
/// state, debug flags, logs, sync secrets) stays local.
///
/// Do not add to this set while builds without [SyncSource.supports] are in
/// use: they delete settings they do not know on every device. They leave
/// unknown collections alone, so use a new collection, stored under a
/// preference those builds never wrote (see [SyncSource.read]).
const syncedSettings = {
  'app_theme',
  'app_theme_color',
  'locale',
  'confirm_delete',
  'auto_scan_enabled',
  'auto_connect_first_found',
  'sidebar_auto_expanded',
  'sidebar_expanded_index',
  'plugin_repositories',
};

/// Collections stored as SharedPreferences string lists of JSON objects with
/// an `id` field, mapped to their preference key.
const _listCollections = {
  'cards': 'cards',
  'card_folders': 'card_folders',
  'dictionaries': 'dictionaries',
  'dictionary_folders': 'dictionary_folders',
  'plugins': 'plugins_v1',
};

/// Vault bookkeeping records (`_devices`, `_vault`) that live only in sync state.
const internalCollections = {'_devices', '_vault'};

const _internalKey = 'sync_internal_v1';

class PreferencesSource implements SyncSource {
  final SharedPreferences _prefs;
  PreferencesSource(this._prefs);

  static String? _id(String json) =>
      (jsonDecode(json) as Map<String, dynamic>)['id'] as String?;

  Map<String, dynamic> _internal() =>
      jsonDecode(_prefs.getString(_internalKey) ?? '{}')
          as Map<String, dynamic>;

  @override
  Map<String, Map<String, String>> read() {
    final internal = _internal();
    return {
      for (final MapEntry(key: collection, value: pref)
          in _listCollections.entries)
        if (_prefs.getStringList(pref) case final items?)
          collection: {
            for (final json in items)
              if (_id(json) case final id? when id.isNotEmpty) id: json,
          },
      'settings': {
        for (final key in syncedSettings)
          if (_prefs.get(key) case final value?) key: jsonEncode(value),
      },
      for (final collection in internalCollections)
        collection: (internal[collection] as Map<String, dynamic>? ?? {})
            .cast<String, String>(),
    };
  }

  @override
  bool supports(String collection, String id) => collection == 'settings'
      ? syncedSettings.contains(id)
      : _listCollections.containsKey(collection) ||
            internalCollections.contains(collection);

  @override
  void write(String collection, String id, String? json) => writeAll({
    collection: {id: json},
  });

  /// Collects the new value of every affected preference first, then writes
  /// each one once: some platforms rewrite the whole settings file per write.
  @override
  void writeAll(Map<String, Map<String, String?>> changes) {
    final updates = <String, Object?>{};
    final internal = _internal();
    for (final MapEntry(key: collection, value: records) in changes.entries) {
      if (_listCollections[collection] case final pref?) {
        updates[pref] = _updatedList(pref, records);
      } else if (collection == 'settings') {
        for (final MapEntry(key: id, value: json) in records.entries) {
          if (!supports(collection, id)) continue;
          updates[id] = json == null ? null : jsonDecode(json);
        }
      } else if (internalCollections.contains(collection)) {
        internal[collection] = {
          ...?internal[collection] as Map<String, dynamic>?,
          ...records,
        }..removeWhere((_, json) => json == null);
        updates[_internalKey] = jsonEncode(internal);
      }
    }
    updates.forEach(_set);
  }

  /// The items of a list preference with [records] replaced in place,
  /// removed or appended.
  List<String> _updatedList(String pref, Map<String, String?> records) {
    final pending = Map.of(records);
    final items = <String>[];
    for (final item in _prefs.getStringList(pref) ?? const <String>[]) {
      final id = _id(item);
      if (!pending.containsKey(id)) {
        items.add(item);
      } else if (pending.remove(id) case final json?) {
        items.add(json);
      }
    }
    return items..addAll(pending.values.nonNulls);
  }

  void _set(String key, Object? value) {
    switch (value) {
      case null:
        _prefs.remove(key);
      case final bool value:
        _prefs.setBool(key, value);
      case final int value:
        _prefs.setInt(key, value);
      case final double value:
        _prefs.setDouble(key, value);
      case final String value:
        _prefs.setString(key, value);
      case final List<String> value:
        _prefs.setStringList(key, value);
    }
  }

  /// Removes all vault bookkeeping (used when leaving a vault).
  void clearInternal() => _prefs.remove(_internalKey);
}
