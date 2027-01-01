import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Cancels the body of an [answer] nobody will read, which frees its
/// connection.
void closeAnswer(http.StreamedResponse answer) =>
    answer.stream.listen((_) {}, onError: (Object _) {}).cancel().ignore();

/// Sends one request and returns its answer as soon as it begins.
///
/// Throws a [TimeoutException] when none begins within [silenceLimit], and an
/// [http.RequestAbortedException] as soon as [abortTrigger] completes, also
/// while connecting. Either way the request is aborted and an answer that
/// comes after all is closed. A trigger that completes later ends the body.
Future<http.StreamedResponse> openAnswer(
  http.Client client,
  String method,
  Uri uri, {
  Map<String, String>? headers,
  String? body,
  required Duration silenceLimit,
  Future<void>? abortTrigger,
}) async {
  final ended = Completer<void>();
  void end() {
    if (!ended.isCompleted) ended.complete();
  }

  unawaited(abortTrigger?.whenComplete(end));
  final request = http.AbortableRequest(
    method,
    uri,
    abortTrigger: ended.future,
  );
  if (headers != null) request.headers.addAll(headers);
  if (body != null) request.body = body;
  final answer = Future.sync(() => client.send(request));
  try {
    // A transport cannot always abort, so the abort also ends the wait.
    return await Future.any([
      answer,
      ended.future.then<http.StreamedResponse>(
        (_) => throw http.RequestAbortedException(uri),
      ),
    ]).timeout(silenceLimit);
  } catch (_) {
    end();
    answer.then(closeAnswer, onError: (Object _) {}).ignore();
    rethrow;
  }
}

/// Reads the whole of an [answer]; see [readBody].
Future<http.Response> readAnswer(
  http.StreamedResponse answer, {
  required Duration silenceLimit,
}) async => http.Response.bytes(
  await readBody(answer.stream, silenceLimit: silenceLimit),
  answer.statusCode,
  request: answer.request,
  headers: answer.headers,
  reasonPhrase: answer.reasonPhrase,
);

/// Reads [body], at most [maxBytes] of it, and cancels it. Throws a
/// [TimeoutException] when nothing comes for [silenceLimit], and an
/// [http.RequestAbortedException] when [abortTrigger] completes first.
///
/// Not `Stream.timeout`: that holds the end of a body back until the next turn
/// of the real event loop, which a test with its own clock never takes.
Future<Uint8List> readBody(
  Stream<List<int>> body, {
  int? maxBytes,
  Duration? silenceLimit,
  Future<void>? abortTrigger,
}) {
  final done = Completer<Uint8List>();
  final out = BytesBuilder(copy: false);
  Timer? silence;
  late final StreamSubscription<List<int>> subscription;
  void end(void Function() complete) {
    if (done.isCompleted) return;
    silence?.cancel();
    unawaited(subscription.cancel());
    complete();
  }

  void fail(Object error, [StackTrace? stackTrace]) =>
      end(() => done.completeError(error, stackTrace));
  void awaitNext() {
    silence?.cancel();
    if (silenceLimit == null) return;
    silence = Timer(
      silenceLimit,
      () => fail(TimeoutException('No data came', silenceLimit)),
    );
  }

  subscription = body.listen(
    (chunk) {
      if (done.isCompleted) return;
      awaitNext();
      final room = maxBytes == null ? chunk.length : maxBytes - out.length;
      out.add(chunk.length <= room ? chunk : chunk.sublist(0, room));
      if (maxBytes != null && out.length >= maxBytes) {
        end(() => done.complete(out.takeBytes()));
      }
    },
    onError: fail,
    onDone: () => end(() => done.complete(out.takeBytes())),
  );
  awaitNext();
  unawaited(abortTrigger?.then((_) => fail(http.RequestAbortedException())));
  return done.future;
}
