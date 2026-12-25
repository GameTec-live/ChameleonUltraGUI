// Stalls that are not handled must fail quickly instead of hanging.
@Timeout(Duration(seconds: 30))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chameleonultragui/sync/backend.dart';
import 'package:chameleonultragui/sync/request.dart';
import 'package:chameleonultragui/sync/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fakes.dart';

/// Just enough WebDAV for one vault, with connections that can stall.
class DavServer {
  final HttpServer _http;
  final _files = <String, (int, List<int>)>{};
  var _version = 0;

  /// Requests with this method never get an answer.
  String? stalled;

  /// GET responses stop after the headers and the first byte.
  bool stallBodies = false;

  DavServer._(this._http) {
    _http.listen((request) async {
      if (stalled == request.method) return;
      final response = request.response;
      try {
        await _answer(request, response);
      } on IOException {
        return; // The client gave up.
      }
    });
  }

  static Future<DavServer> start() async =>
      DavServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  Uri get url => Uri.parse('http://127.0.0.1:${_http.port}/dav');
  Iterable<String> get records =>
      _files.keys.where((path) => path.contains('/records/'));
  Future<void> close() => _http.close(force: true);

  Future<void> _answer(HttpRequest request, HttpResponse response) async {
    final path = request.uri.path;
    final file = _files[path];
    switch (request.method) {
      case 'PUT':
        final body = [await for (final chunk in request) ...chunk];
        final match = request.headers.value('If-Match');
        final create = request.headers.value('If-None-Match') == '*';
        if ((create && file != null) ||
            (match != null && match != '"${file?.$1}"')) {
          response.statusCode = 412;
        } else {
          _files[path] = (++_version, body);
          response.headers.set('ETag', '"$_version"');
        }
      case 'GET' when file != null:
        response.headers.set('ETag', '"${file.$1}"');
        response.contentLength = file.$2.length;
        if (stallBodies) {
          response.add(file.$2.sublist(0, 1));
          return response.flush();
        }
        response.add(file.$2);
      case 'GET':
        response.statusCode = 404;
      case 'PROPFIND':
        for (final MapEntry(:key, :value) in _files.entries) {
          if (!key.startsWith(path)) continue;
          response.write(
            '<d:response><d:href>$key</d:href>'
            '<d:getetag>"${value.$1}"</d:getetag></d:response>',
          );
        }
    }
    await response.close();
  }
}

/// Runs [body] with timers of a minute and more running 300 times faster.
T impatient<T>(T Function() body) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, duration, callback) => parent.createTimer(
      zone,
      duration.inMinutes > 0 ? duration ~/ 300 : duration,
      callback,
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test blocks real HTTP by default.
  setUp(() => HttpOverrides.global = null);

  group('SyncService', () {
    late DavServer server;
    late RecordingPreferences prefs;
    late SyncService service;

    setUp(() async {
      server = await DavServer.start();
      prefs = RecordingPreferences({
        'cards': [
          jsonEncode({'id': 'c1', 'name': 'Office'}),
        ],
      });
      service = SyncService(prefs);
      await service.createVault(
        WebDavConfig(server.url, 'user', 'pass'),
        'Laptop',
        acceptNotice: (_) async => true,
        askSignupToken: () async => null,
      );
      await service.syncNow();
      expect(service.status, SyncStatus.idle);
    });

    tearDown(() async {
      service.dispose();
      await server.close();
    });

    final stalls = <String, void Function(DavServer)>{
      'request': (server) => server.stalled = 'PROPFIND',
      'upload': (server) => server.stalled = 'PUT',
      'response': (server) => server.stallBodies = true,
    };
    for (final MapEntry(key: name, value: stall) in stalls.entries) {
      test('a stalled $name fails the sync and the next one works', () async {
        final uploaded = server.records.length;
        await prefs.setInt('app_theme', 2);
        stall(server);
        await impatient(service.syncNow);
        expect(service.status, SyncStatus.error);
        expect(service.lastError, isA<http.ClientException>());
        expect(server.records, hasLength(uploaded));

        server
          ..stalled = null
          ..stallBodies = false;
        await service.syncNow();
        expect(service.status, SyncStatus.idle);
        expect(server.records, hasLength(uploaded + 1));
      });
    }

    test('leaving works while the connection is stalled', () async {
      server.stalled = 'GET';
      await impatient(service.leave);
      expect(service.enabled, isFalse);
      expect(prefs.getStringList('cards'), hasLength(1));
    });

    test('a round without changes writes nothing', () async {
      await service.syncNow(); // Lists the records uploaded by setUp.
      prefs.writes.clear();
      await service.syncNow();
      expect(service.status, SyncStatus.idle);
      expect(prefs.writes, isEmpty);
    });

    test('a collection new to this app version is pulled, after the ledger '
        'was corrected', () async {
      final updated = RecordingPreferences({...prefs.values}..remove('cards'));
      final restarted = SyncService(updated)..start();
      addTearDown(restarted.dispose);
      await restarted.syncNow();
      expect(restarted.status, SyncStatus.idle);
      expect(updated.getStringList('cards'), prefs.getStringList('cards'));
      final writes = [for (final (key, _) in updated.writes) key];
      expect(
        writes.indexOf('sync_ledger_v1'),
        inExclusiveRange(-1, writes.indexOf('cards')),
      );
    });
  });

  test('a sync server that does not answer times out', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((_) {});
    final config = ServerConfig(Uri.parse('http://127.0.0.1:${server.port}'));
    final backend = config.connect(const Credentials('v', 'm', 't'));
    addTearDown(backend.close);
    final timesOut = throwsA(isA<http.ClientException>());
    await expectLater(impatient(config.info), timesOut);
    await expectLater(impatient(() => backend.pull('')), timesOut);
  });

  test('large uploads get more time than small ones', () async {
    final client = MockClient(
      (_) => Future.delayed(
        const Duration(minutes: 3),
        () => http.Response('', 200),
      ),
    );
    Future<http.Response> upload(int size) => impatient(
      () => sendRequest(
        client,
        'PUT',
        Uri.parse('http://localhost'),
        body: Uint8List(size),
      ),
    );
    await expectLater(upload(10), throwsA(isA<http.ClientException>()));
    expect((await upload(4 << 20)).statusCode, 200);
  });
}
