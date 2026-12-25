import 'dart:async';

import 'package:http/http.dart' as http;

const _stallTimeout = Duration(minutes: 1);

/// Slowest upload that is still allowed to finish (64 kbit/s): a full batch
/// (see `_maxBatchBytes`) gets about 12 minutes.
const _minUploadBytesPerSecond = 8 << 10;

/// Sends one request for a sync backend and reads the whole response. Gives
/// up like on a lost connection, with a [http.ClientException], when the
/// response does not start in time or stops arriving for [_stallTimeout].
/// [body] is a String or bytes, or null.
Future<http.Response> sendRequest(
  http.Client client,
  String method,
  Uri url, {
  Map<String, String> headers = const {},
  Object? body,
}) async {
  final abort = Completer<void>();
  final request = http.AbortableRequest(method, url, abortTrigger: abort.future)
    ..headers.addAll(headers);
  if (body is String) request.body = body;
  if (body is List<int>) request.bodyBytes = body;

  final timedOut = http.ClientException('Request timed out', url);
  final response = await client
      .send(request)
      .timeout(
        _stallTimeout +
            Duration(
              seconds: request.contentLength ~/ _minUploadBytesPerSecond,
            ),
        onTimeout: () {
          abort.complete();
          throw timedOut;
        },
      );
  // Restarts with every chunk, so slow downloads finish. The error also
  // cancels the response, which closes the connection.
  final bytes = await http.ByteStream(
    response.stream.timeout(
      _stallTimeout,
      onTimeout: (sink) => sink.addError(timedOut),
    ),
  ).toBytes();
  return http.Response.bytes(
    bytes,
    response.statusCode,
    headers: response.headers,
  );
}
