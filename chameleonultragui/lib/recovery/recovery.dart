import 'dart:async';
import 'dart:core';
import 'dart:ffi';
import 'dart:io' as io;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:chameleonultragui/helpers/general.dart';
import 'package:chameleonultragui/helpers/recovery_operation.dart';
import 'package:dylib/dylib.dart';
import 'bindings.dart';
import 'package:ffi/ffi.dart';
import 'dart:ffi' as ffi;
import 'package:logger/logger.dart';

class DarksideItemDart {
  int nt1;
  int ks1;
  int par;
  int nr;
  int ar;

  DarksideItemDart(
      {required this.nt1,
      required this.ks1,
      required this.par,
      required this.nr,
      required this.ar});
}

class DarksideDart {
  int uid;
  List<DarksideItemDart> items;

  DarksideDart({required this.uid, required this.items});
}

class NestedDart {
  int uid;
  int distance;
  int nt0;
  int nt0Enc;
  int par0;
  int nt1;
  int nt1Enc;
  int par1;

  NestedDart(
      {required this.uid,
      required this.distance,
      required this.nt0,
      required this.nt0Enc,
      required this.par0,
      required this.nt1,
      required this.nt1Enc,
      required this.par1});
}

class StaticNestedDart {
  int uid;
  int keyType;
  int nt0;
  int nt0Enc;
  int nt1;
  int nt1Enc;

  StaticNestedDart(
      {required this.uid,
      required this.keyType,
      required this.nt0,
      required this.nt0Enc,
      required this.nt1,
      required this.nt1Enc});
}

class StaticEncryptedNestedDart {
  int uid;
  int nt;
  int ntEnc;
  int ntParEnc;

  StaticEncryptedNestedDart(
      {required this.uid,
      required this.nt,
      required this.ntEnc,
      required this.ntParEnc});
}

class HardNestedDart {
  Uint8List nonces;

  HardNestedDart({required this.nonces});
}

class Mfkey32Dart {
  int uid;
  int nt0;
  int nt1;
  int nr0Enc;
  int ar0Enc;
  int nr1Enc;
  int ar1Enc;

  Mfkey32Dart(
      {required this.uid,
      required this.nt0,
      required this.nt1,
      required this.nr0Enc,
      required this.ar0Enc,
      required this.nr1Enc,
      required this.ar1Enc});
}

class Mfkey64Dart {
  int uid;
  int nt;
  int nrEnc;
  int arEnc;
  int atEnc;

  Mfkey64Dart(
      {required this.uid,
      required this.nt,
      required this.nrEnc,
      required this.arEnc,
      required this.atEnc});
}

final _setCancelled = ffi.DynamicLibrary.open(resolvePath())
    .lookupFunction<ffi.Void Function(ffi.Int32), void Function(int)>(
        'recovery_set_cancelled');

// Results are allocated by the library's C runtime, which has to free them too:
// on Windows it differs from the one behind package:ffi.
final _freeNative = ffi.DynamicLibrary.open(resolvePath()).lookupFunction<
    ffi.Void Function(ffi.Pointer<ffi.Uint64>),
    void Function(ffi.Pointer<ffi.Uint64>)>('recovery_free');

// Submit one native search at a time. Only the active request owns the shared
// native cancellation flag; cancelled queued requests never reach the worker.
Future<void> _nativeQueue = Future.value();

Future<List<int>> _request(
    Object Function(int) createRequest, RecoveryOperation? operation) async {
  final previous = _nativeQueue;
  final finished = Completer<void>();
  _nativeQueue = finished.future;
  try {
    await previous;
    operation?.checkCancelled();
    final port = await _helperIsolateSendPort;
    operation?.checkCancelled();
    _setCancelled(0);
    final id = _nextSumRequestId++;
    final completer = Completer<List<int>>();
    requests[id] = completer;
    port.send(createRequest(id));
    if (operation != null) {
      return await operation.wait(completer.future,
          interrupt: () => _setCancelled(1));
    }
    return await completer.future;
  } finally {
    finished.complete();
  }
}

Future<List<int>> darkside(DarksideDart darkside,
        {RecoveryOperation? operation}) =>
    _request((id) => DarksideRequest(id, darkside), operation);

Future<List<int>> nested(NestedDart nested, {RecoveryOperation? operation}) =>
    _request((id) => NestedRequest(id, nested), operation);

Future<List<int>> hardNested(HardNestedDart nested,
        {RecoveryOperation? operation}) =>
    _request((id) => HardNestedRequest(id, nested), operation);

Future<List<int>> staticNested(StaticNestedDart nested,
        {RecoveryOperation? operation}) =>
    _request((id) => StaticNestedRequest(id, nested), operation);

Future<List<int>> staticEncryptedNested(StaticEncryptedNestedDart nested,
        {RecoveryOperation? operation}) =>
    _request((id) => StaticEncryptedNestedRequest(id, nested), operation);

Future<List<int>> mfkey32(Mfkey32Dart mfkey, {RecoveryOperation? operation}) =>
    _request((id) => Mfkey32Request(id, mfkey), operation);

Future<List<int>> mfkey64(Mfkey64Dart mfkey, {RecoveryOperation? operation}) =>
    _request((id) => Mfkey64Request(id, mfkey), operation);

String resolvePath() {
  String path = resolveDylibPath(
    'recovery',
    dartDefine: 'LIBRECOVERY_PATH',
    environmentVariable: 'LIBRECOVERY_PATH',
  );
  if (!io.File(path).existsSync() &&
      Platform.environment.containsKey('FLUTTER_TEST')) {
    Logger log = Logger();
    log.d("Library test hotfix: Library not exists");
    Directory dir = Directory('build/${platformToPath()}');
    for (var f in dir.listSync(recursive: true).toList()) {
      if (f.path.endsWith(path)) {
        log.e(
            "THIS HOTFIX IS ONLY FOR TESTS. IF YOU SEE THIS LINE ON DEBUG/RELEASE BUILDS REPORT IT IMMEDIATELY.");
        log.e("THIS WILL LEAD TO HIGH SECURITY VULNERABILITY.");
        log.e("Library test hotfix: found at ${f.path}");
        path = f.path;
        break;
      }
    }
  } else if (!io.File(path).existsSync() &&
      (Platform.isMacOS || Platform.isIOS)) {
    return 'recovery.framework/recovery';
  }
  return path;
}

/// The bindings to the native functions in [_dylib].
final Recovery _bindings = Recovery(ffi.DynamicLibrary.open(resolvePath()));

class DarksideRequest {
  final int id;
  final DarksideDart darkside;

  const DarksideRequest(this.id, this.darkside);
}

class NestedRequest {
  final int id;
  final NestedDart nested;

  const NestedRequest(this.id, this.nested);
}

class StaticNestedRequest {
  final int id;
  final StaticNestedDart nested;

  const StaticNestedRequest(this.id, this.nested);
}

class HardNestedRequest {
  final int id;
  final HardNestedDart nested;

  const HardNestedRequest(this.id, this.nested);
}

class StaticEncryptedNestedRequest {
  final int id;
  final StaticEncryptedNestedDart nested;

  const StaticEncryptedNestedRequest(this.id, this.nested);
}

class Mfkey32Request {
  final int id;
  final Mfkey32Dart mfkey32;

  const Mfkey32Request(this.id, this.mfkey32);
}

class Mfkey64Request {
  final int id;
  final Mfkey64Dart mfkey64;

  const Mfkey64Request(this.id, this.mfkey64);
}

/// A response with the result of `sum`.
///
/// Typically sent from one isolate to another.
class KeyResponse {
  final int id;
  final List<int> result;

  const KeyResponse(this.id, this.result);
}

/// Counter to identify requests and [Response]s.
int _nextSumRequestId = 0;

/// Mapping from request `id`s to the completers corresponding to the correct future of the pending request.
final Map<int, Completer<List<int>>> requests = <int, Completer<List<int>>>{};

/// The SendPort belonging to the helper isolate.
Future<SendPort> _helperIsolateSendPort = () async {
  // The helper isolate is going to send us back a SendPort, which we want to
  // wait for.
  final Completer<SendPort> completer = Completer<SendPort>();

  // Receive port on the main isolate to receive messages from the helper.
  // We receive two types of messages:
  // 1. A port to send messages on.
  // 2. Responses to requests we sent.
  final ReceivePort receivePort = ReceivePort()
    ..listen((dynamic data) {
      if (data is SendPort) {
        // The helper isolate sent us the port on which we can sent it requests.
        completer.complete(data);
        return;
      }
      if (data is KeyResponse) {
        // The helper isolate sent us a response to a request we sent.
        final Completer<List<int>> completer = requests[data.id]!;
        requests.remove(data.id);
        completer.complete(data.result);
        return;
      }
      throw UnsupportedError('Unsupported message type: ${data.runtimeType}');
    });

  // Start the helper isolate.
  await Isolate.spawn((SendPort sendPort) async {
    final ReceivePort helperReceivePort = ReceivePort()
      ..listen((dynamic data) => using((arena) {
        // On the helper isolate listen to requests and respond to them. The
        // arena frees the arguments and results once a request is done.
        if (data is DarksideRequest) {
          Pointer<Darkside> pointer = arena();
          final itemPointer = arena<DarksideItem>(data.darkside.items.length);
          pointer.ref.uid = data.darkside.uid;
          var i = 0;
          for (var item in data.darkside.items) {
            var value = itemPointer[i];
            value.ar = item.ar;
            value.ks1 = item.ks1;
            value.nr = item.nr;
            value.nt1 = item.nt1;
            value.par = item.par;
            i++;
          }
          pointer.ref.items = itemPointer;
          pointer.ref.count = i;

          Pointer<Uint32> count = arena();
          count.value = 0;
          List<int> keys = [];
          final Pointer<Uint64> result =
              arena.using(_bindings.darkside(pointer, count), _freeNative);
          for (var i = 0; i < count.value; i++) {
            keys.add(result[i]);
          }
          final KeyResponse response = KeyResponse(data.id, keys);
          sendPort.send(response);
          return;
        } else if (data is NestedRequest) {
          Pointer<Nested> pointer = arena();
          pointer.ref.uid = data.nested.uid;
          pointer.ref.dist = data.nested.distance;
          pointer.ref.nt0 = data.nested.nt0;
          pointer.ref.nt0_enc = data.nested.nt0Enc;
          pointer.ref.par0 = data.nested.par0;
          pointer.ref.nt1 = data.nested.nt1;
          pointer.ref.nt1_enc = data.nested.nt1Enc;
          pointer.ref.par1 = data.nested.par1;

          Pointer<Uint32> count = arena();
          count.value = 0;
          List<int> keys = [];
          final Pointer<Uint64> result =
              arena.using(_bindings.nested(pointer, count), _freeNative);
          for (var i = 0; i < count.value; i++) {
            keys.add(result[i]);
          }
          final KeyResponse response = KeyResponse(data.id, keys);
          sendPort.send(response);
          return;
        } else if (data is Mfkey32Request) {
          Pointer<Mfkey32> pointer = arena();
          pointer.ref.uid = data.mfkey32.uid;
          pointer.ref.nt0 = data.mfkey32.nt0;
          pointer.ref.nt1 = data.mfkey32.nt1;
          pointer.ref.nr0_enc = data.mfkey32.nr0Enc;
          pointer.ref.ar0_enc = data.mfkey32.ar0Enc;
          pointer.ref.nr1_enc = data.mfkey32.nr1Enc;
          pointer.ref.ar1_enc = data.mfkey32.ar1Enc;

          final int result = _bindings.mfkey32(pointer);
          final KeyResponse response = KeyResponse(data.id, [result]);
          sendPort.send(response);
          return;
        } else if (data is Mfkey64Request) {
          Pointer<Mfkey64> pointer = arena();
          pointer.ref.uid = data.mfkey64.uid;
          pointer.ref.nt = data.mfkey64.nt;
          pointer.ref.nr_enc = data.mfkey64.nrEnc;
          pointer.ref.ar_enc = data.mfkey64.arEnc;
          pointer.ref.at_enc = data.mfkey64.atEnc;

          final int result = _bindings.mfkey64(pointer);
          final KeyResponse response = KeyResponse(data.id, [result]);
          sendPort.send(response);
          return;
        } else if (data is StaticNestedRequest) {
          Pointer<StaticNested> pointer = arena();
          pointer.ref.uid = data.nested.uid;
          pointer.ref.key_type = data.nested.keyType;
          pointer.ref.nt0 = data.nested.nt0;
          pointer.ref.nt0_enc = data.nested.nt0Enc;
          pointer.ref.nt1 = data.nested.nt1;
          pointer.ref.nt1_enc = data.nested.nt1Enc;

          Pointer<Uint32> count = arena();
          count.value = 0;
          List<int> keys = [];
          final Pointer<Uint64> result =
              arena.using(_bindings.static_nested(pointer, count), _freeNative);
          for (var i = 0; i < count.value; i++) {
            keys.add(result[i]);
          }
          final KeyResponse response = KeyResponse(data.id, keys);
          sendPort.send(response);
          return;
        } else if (data is StaticEncryptedNestedRequest) {
          Pointer<StaticEncryptedNested> pointer = arena();
          pointer.ref.uid = data.nested.uid;
          pointer.ref.nt = data.nested.nt;
          pointer.ref.nt_enc = data.nested.ntEnc;
          pointer.ref.nt_par_enc = data.nested.ntParEnc;

          Pointer<Uint32> count = arena();
          count.value = 0;
          List<int> keys = [];
          final Pointer<Uint64> result =
              arena.using(
                  _bindings.static_encrypted_nested(pointer, count),
                  _freeNative);
          for (var i = 0; i < count.value; i++) {
            keys.add(result[i]);
          }
          final KeyResponse response = KeyResponse(data.id, keys);
          sendPort.send(response);
          return;
        } else if (data is HardNestedRequest) {
          Pointer<HardNested> pointer = arena();
          final Pointer<Uint8> uint8Ptr =
              arena<Uint8>(data.nested.nonces.length);
          uint8Ptr
              .asTypedList(data.nested.nonces.length)
              .setAll(0, data.nested.nonces);
          pointer.ref.nonces = uint8Ptr.cast<Char>();
          pointer.ref.length = data.nested.nonces.length;

          List<int> keys = [];
          final int result = _bindings.hardnested(pointer);
          keys.add(result);
          final KeyResponse response = KeyResponse(data.id, keys);
          sendPort.send(response);
          return;
        }
        throw UnsupportedError('Unsupported message type: ${data.runtimeType}');
      }));

    // Send the port to the main isolate on which we can receive requests.
    sendPort.send(helperReceivePort.sendPort);
  }, receivePort.sendPort);

  // Wait until the helper isolate has sent us back the SendPort on which we
  // can start sending requests.
  return completer.future;
}();
