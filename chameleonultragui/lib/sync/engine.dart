import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as hashing;

import 'backend.dart';
import 'crypto.dart';
import 'hlc.dart';
import 'local_source.dart';

/// Local bookkeeping for one record (`collection/id`).
class RecordMeta {
  /// Hash of the local JSON; empty for tombstones and [unapplied] records.
  String hash;

  /// HLC of the last change; the higher one wins a conflict.
  String time;

  /// Last remote version seen (compare-and-swap base); empty if never synced.
  String version;
  bool dirty;
  bool deleted;

  /// Human readable name for history views.
  String label;

  RecordMeta({
    this.hash = '',
    this.time = Hlc.zero,
    this.version = '',
    this.dirty = false,
    this.deleted = false,
    this.label = '',
  });

  /// The vault has (or had) this record, but its value was never stored here
  /// because this app version did not know it. It must not be scanned: that it
  /// is missing locally says nothing. The time sorts before any other, so the
  /// record is applied when it is pulled again.
  RecordMeta.unapplied({required this.version, required this.label})
    : hash = '',
      time = Hlc.zero,
      dirty = false,
      deleted = false;

  bool get unapplied => hash.isEmpty && !deleted;

  factory RecordMeta.fromJson(Map<String, dynamic> json) => RecordMeta(
    hash: json['h'] as String,
    time: json['t'] as String,
    version: json['v'] as String,
    dirty: json['d'] as bool,
    deleted: json['x'] as bool,
    label: json['n'] as String,
  );

  Map<String, Object> toJson() => {
    'h': hash,
    't': time,
    'v': version,
    'd': dirty,
    'x': deleted,
    'n': label,
  };
}

/// Everything the engine persists between runs.
class SyncLedger {
  final Map<String, RecordMeta> records;
  String cursor;

  /// False until the first scan. Data that predates sync gets [Hlc.zero] so
  /// the vault's version wins when a device joins an existing vault.
  bool bootstrapped;

  SyncLedger(this.records, {this.cursor = '', this.bootstrapped = false});

  factory SyncLedger.fromJson(Map<String, dynamic> json) => SyncLedger(
    (json['records'] as Map<String, dynamic>).map(
      (key, value) =>
          MapEntry(key, RecordMeta.fromJson(value as Map<String, dynamic>)),
    ),
    cursor: json['cursor'] as String,
    bootstrapped: json['bootstrapped'] as bool,
  );

  Map<String, Object> toJson() => {
    'records': records.map((key, value) => MapEntry(key, value.toJson())),
    'cursor': cursor,
    'bootstrapped': bootstrapped,
  };
}

/// A decrypted previous version of a record.
class RecordVersion {
  final String version;
  final String time;

  /// The JSON value, or `null` for a deletion.
  final String? value;
  const RecordVersion(this.version, this.time, this.value);
}

/// Item too large to sync (gzip + encryption still above the blob limit).
const maxBlobBytes = 1 << 20;

/// Largest uncompressed record. Devices refuse to inflate anything bigger,
/// so a vault member cannot crash others with a decompression bomb.
const maxPlainBytes = 16 << 20;
const _maxBatchBytes = 4 << 20;
const _maxBatchRecords = 200;

/// Merges local and remote state: per-record last-writer-wins by HLC, with
/// tombstones for deletions. Stateless apart from [ledger] and [keychain].
class SyncEngine {
  final SyncSource source;
  final SyncBackend backend;
  final String vaultId;
  final Hlc hlc;
  final SyncLedger ledger;
  Keychain keychain;

  /// Called right after remote data was written to [source], to persist the
  /// [ledger]. Without it, a crash later in the round makes the next [scan]
  /// take that data for new local edits, which would beat newer remote ones.
  final void Function()? onApplied;

  /// Records the last run could not upload because they are too large.
  final Set<String> oversized = {};

  SyncEngine({
    required this.source,
    required this.backend,
    required this.vaultId,
    required this.keychain,
    required this.hlc,
    required this.ledger,
    this.onApplied,
  }) {
    for (final meta in ledger.records.values) {
      hlc.observe(meta.time);
    }
    _resetUnapplied();
  }

  /// Finds the records this app version cannot store, and pulls the vault
  /// again if an update made some of them storable. Older engines took such
  /// records for applied or deleted; those entries are corrected here. Save
  /// the ledger before syncing: once part of a collection is stored, the rest
  /// looks deleted to an uncorrected ledger.
  void _resetUnapplied() {
    if (ledger.records.isEmpty) return;
    final snapshot = source.read();
    ledger.records.updateAll((key, meta) {
      final [collection, id] = _split(key);
      final supported = source.supports(collection, id);
      if (!meta.unapplied && supported && snapshot.containsKey(collection)) {
        return meta;
      }
      if (supported) ledger.cursor = '';
      return RecordMeta.unapplied(version: meta.version, label: meta.label);
    });
  }

  static String _hash(String json) =>
      hashing.sha1.convert(utf8.encode(json)).toString();

  static String _label(String collection, String id, String? json) {
    if (collection == 'settings' || json == null) return id;
    final value = jsonDecode(json);
    return value is Map && value['name'] is String
        ? value['name'] as String
        : id;
  }

  /// Compares the current local data with the ledger and records changes.
  Map<String, Map<String, String>> scan() {
    final snapshot = source.read();
    final initial = !ledger.bootstrapped;
    for (final MapEntry(key: collection, value: items) in snapshot.entries) {
      for (final MapEntry(key: id, value: json) in items.entries) {
        final hash = _hash(json);
        final meta = ledger.records['$collection/$id'];
        if (meta == null) {
          ledger.records['$collection/$id'] = RecordMeta(
            hash: hash,
            time: initial ? Hlc.zero : hlc.next(),
            dirty: true,
            label: _label(collection, id, json),
          );
        } else if (!meta.unapplied && (meta.deleted || meta.hash != hash)) {
          meta
            ..hash = hash
            ..time = hlc.next()
            ..dirty = true
            ..deleted = false
            ..label = _label(collection, id, json);
        }
      }
    }
    for (final MapEntry(:key, value: meta) in ledger.records.entries) {
      if (meta.unapplied) continue;
      final [collection, id] = _split(key);
      final items = snapshot[collection];
      if (items != null && !meta.deleted && !items.containsKey(id)) {
        meta
          ..hash = ''
          ..time = hlc.next()
          ..dirty = true
          ..deleted = true;
      }
    }
    ledger.bootstrapped = true;
    return snapshot;
  }

  static List<String> _split(String key) {
    final slash = key.indexOf('/');
    return [key.substring(0, slash), key.substring(slash + 1)];
  }

  /// One full round: pull, then push (retrying after conflicts). Adds the
  /// collections changed by remote data to [changed] as they are applied, so
  /// they are known even if the round fails later, and returns them. Throws
  /// `epoch` when remote data needs a newer keychain.
  Future<Set<String>> sync([Set<String>? changed]) async {
    changed ??= {};
    // Timestamp local edits now, even if the server turns out unreachable.
    scan();
    for (var attempt = 0; ; attempt++) {
      await _pull(changed);
      try {
        await _push(scan());
        return changed;
      } on SyncException catch (error) {
        if (error.code != 'conflict' || attempt >= 3) rethrow;
      }
    }
  }

  Future<void> _pull(Set<String> changed) async {
    PullResult page;
    do {
      page = await backend.pull(ledger.cursor);
      final payloads = [
        for (final record in page.records)
          (record, await _decrypt(record.key, record.blob)),
      ];
      if (payloads.isNotEmpty) _apply(payloads, changed);
      ledger.cursor = page.cursor;
      if (payloads.isNotEmpty) onApplied?.call();
    } while (page.more);
  }

  /// Merges one page of remote records. Synchronous: nothing can edit local
  /// data between the scan, the merge and the write.
  void _apply(
    List<(RemoteRecord, Map<String, dynamic>?)> payloads,
    Set<String> changed,
  ) {
    // Edits made while waiting for the server are timestamped here and win.
    scan();
    final changes = <String, Map<String, String?>>{};
    final metas = <String, RecordMeta>{};
    for (final (record, payload) in payloads) {
      if (payload != null) _merge(record, payload, changes, metas);
    }
    if (changes.isEmpty) return;
    changed.addAll(changes.keys);
    // Data before ledger: a ledger that is ahead of the data would make the
    // next scan report the missing records as deleted.
    source.writeAll(changes);
    ledger.records.addAll(metas);
  }

  Future<Map<String, dynamic>?> _decrypt(String key, Uint8List blob) async {
    try {
      // Written after a key rotation this device has not picked up yet: stop
      // before the cursor moves past it.
      if (Keychain.blobEpoch(blob) > keychain.current) {
        throw const SyncException('epoch');
      }
      final plain = await keychain.open(vaultId, key, blob);
      final payload =
          jsonDecode(utf8.decode(_inflate(plain))) as Map<String, dynamic>;
      // A blob only counts for the record key it was encrypted for.
      if (await keychain.recordKey(payload['c'], payload['id']) != key) {
        return null;
      }
      return payload;
    } on SyncException {
      rethrow;
    } catch (_) {
      return null; // Undecryptable or foreign data is ignored.
    }
  }

  /// Gunzips data as [GZipEncoder] writes it (no optional header fields),
  /// inflating into an output that stops at [maxPlainBytes]. Only the first
  /// member's deflate stream is read; the trailer and anything after it are
  /// ignored. The library decoders buffer unbounded output and fall back to
  /// zlib for trailing data, so they are not used here.
  static Uint8List _inflate(Uint8List gzipped) {
    const headerLength = 10;
    if (gzipped.length < headerLength ||
        gzipped[0] != 0x1f ||
        gzipped[1] != 0x8b ||
        gzipped[2] != 8 || // deflate
        gzipped[3] != 0) {
      throw const FormatException('Unexpected gzip header');
    }
    final output = _BoundedOutput();
    Inflate.stream(
      InputMemoryStream(Uint8List.sublistView(gzipped, headerLength)),
      output: output,
    );
    return output.getBytes();
  }

  /// Queues a decrypted remote record in [changes] and [metas] if it is
  /// newer than the local one.
  void _merge(
    RemoteRecord record,
    Map<String, dynamic> payload,
    Map<String, Map<String, String?>> changes,
    Map<String, RecordMeta> metas,
  ) {
    final collection = payload['c'] as String;
    final id = payload['id'] as String;
    final time = payload['t'] as String;
    final value = payload['v'] as String?;
    // Membership records count only under the current key, so a revoked
    // device holding old keys cannot inject devices.
    if (internalCollections.contains(collection) &&
        Keychain.blobEpoch(record.blob) < keychain.current) {
      return;
    }
    hlc.observe(time);

    final name = '$collection/$id';
    if (!source.supports(collection, id)) {
      ledger.records[name] = RecordMeta.unapplied(
        version: record.version,
        label: id,
      );
      return;
    }
    final meta = metas[name] ?? ledger.records[name];
    final hash = value == null ? '' : _hash(value);
    if (meta != null) {
      // Newer time wins; equal times (e.g. two bootstrapped devices) fall
      // back to the hash so every device picks the same winner.
      final order = meta.time.compareTo(time);
      if (order > 0 || (order == 0 && meta.hash.compareTo(hash) >= 0)) {
        meta.version = record.version;
        return;
      }
    }
    (changes[collection] ??= {})[id] = value;
    metas[name] = RecordMeta(
      hash: hash,
      time: time,
      version: record.version,
      deleted: value == null,
      label: value == null ? meta?.label ?? id : _label(collection, id, value),
    );
  }

  Future<void> _push(Map<String, Map<String, String>> snapshot) async {
    final batch = <OutgoingRecord>[];
    // What each queued record looked like when it was sent.
    final metas = <String, (RecordMeta, String)>{};
    var bytes = 0;
    oversized.clear();
    // Keys rotated while uploading: what was sent goes out again (see
    // markInternalDirty).
    final epoch = keychain.current;

    Future<void> flush() async {
      if (batch.isEmpty) return;
      final versions = await backend.push(batch);
      for (final MapEntry(:key, value: (meta, time)) in metas.entries) {
        meta.version = versions[key] ?? meta.version;
        // Changed meanwhile (e.g. restored): that change still needs a push.
        if (meta.time == time && keychain.current == epoch) meta.dirty = false;
      }
      batch.clear();
      metas.clear();
      bytes = 0;
    }

    // A copy: restore() may add records while this awaits the server.
    for (final MapEntry(key: name, value: meta)
        in ledger.records.entries.toList()) {
      if (!meta.dirty) continue;
      final [collection, id] = _split(name);
      final value = meta.deleted ? null : snapshot[collection]?[id];
      // Restored after the snapshot: stays dirty for the next run.
      if ((value == null ? '' : _hash(value)) != meta.hash) continue;
      final time = meta.time;
      final key = await keychain.recordKey(collection, id);
      final raw = utf8.encode(
        jsonEncode({'c': collection, 'id': id, 't': time, 'v': value}),
      );
      final blob = raw.length > maxPlainBytes
          ? null
          : await keychain.seal(vaultId, key, GZipEncoder().encodeBytes(raw));
      if (blob == null || blob.length > maxBlobBytes) {
        // Stays dirty: retried (and reported) every run until it shrinks.
        oversized.add(meta.label);
        continue;
      }
      if (batch.length >= _maxBatchRecords ||
          bytes + blob.length > _maxBatchBytes) {
        await flush();
      }
      batch.add(OutgoingRecord(key, meta.version, blob));
      metas[key] = (meta, time);
      bytes += blob.length;
    }
    await flush();
  }

  /// Re-uploads vault bookkeeping under the current key (after rotation).
  /// Times stay, so a stale copy never beats a newer change.
  void markInternalDirty() {
    for (final MapEntry(:key, value: meta) in ledger.records.entries) {
      if (internalCollections.contains(_split(key).first)) meta.dirty = true;
    }
  }

  /// Previous versions of a record, newest first.
  Future<List<RecordVersion>> history(String collection, String id) async {
    final key = await keychain.recordKey(collection, id);
    final versions = <RecordVersion>[];
    for (final record in await backend.history(key)) {
      final payload = await _decrypt(key, record.blob);
      if (payload != null) {
        versions.add(
          RecordVersion(
            record.version,
            payload['t'] as String,
            payload['v'] as String?,
          ),
        );
      }
    }
    return versions;
  }

  /// Makes [value] the newest local version (undo / restore). Sync to upload.
  void restore(String collection, String id, String? value) {
    source.write(collection, id, value);
    final meta = ledger.records.putIfAbsent(
      '$collection/$id',
      () => RecordMeta(),
    );
    meta
      ..hash = value == null ? '' : _hash(value)
      ..time = hlc.next()
      ..dirty = true
      ..deleted = value == null
      ..label = value == null ? meta.label : _label(collection, id, value);
  }

  /// User-visible records, most recently changed first. Without unapplied
  /// ones: this app version could not restore them.
  List<(String, String, RecordMeta)> recent({int limit = 100}) {
    final entries = [
      for (final MapEntry(:key, value: meta) in ledger.records.entries)
        if (!meta.unapplied && !internalCollections.contains(_split(key).first))
          (_split(key).first, _split(key).last, meta),
    ]..sort((a, b) => b.$3.time.compareTo(a.$3.time));
    return entries.take(limit).toList();
  }
}

/// Inflate output that throws once it would exceed [maxPlainBytes]. These
/// are all the write paths `Inflate` uses.
class _BoundedOutput extends OutputMemoryStream {
  void _check(int count) {
    if (length + count > maxPlainBytes) {
      throw const FormatException('Record too large');
    }
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _check(count);
    super.writeBackReference(distance, count);
  }
}
