import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/partial_write.dart';

import '../../helpers/download_freeze_world.dart';

/// A consumer that takes everything and records that it was closed.
class _Taking implements StreamConsumer<List<int>> {
  final bytes = <int>[];
  bool closed = false;

  @override
  Future<void> addStream(Stream<List<int>> stream) =>
      stream.forEach(bytes.addAll);

  @override
  Future<void> close() async => closed = true;
}

void main() {
  test('everything is written and the sink closed', () async {
    final device = _Taking();
    final sink = IOSink(device);
    sink.add([1, 2]);

    await writeThrough(sink, Future.value());

    expect(device.bytes, [1, 2]);
    expect(device.closed, isTrue);
  });

  test('a write that failed before the body ended is thrown', () async {
    final sink = IOSink(FullDevice());
    final body = Completer<void>();
    final written = expectLater(
      writeThrough(sink, body.future),
      throwsA(isA<FileSystemException>()),
    );
    sink.add([1]);

    await written;
  });

  // IOSink.flush never completes after such a write.
  test('a write that failed before the flush is thrown', () async {
    final sink = IOSink(FullDevice());
    final body = Completer<void>();
    final written = expectLater(
      writeThrough(sink, body.future),
      throwsA(isA<FileSystemException>()),
    );
    sink.add([1]);
    body.complete();

    await written;
  });

  test("the body's error is thrown and the sink closed", () async {
    final device = _Taking();

    await expectLater(
      writeThrough(IOSink(device), Future.error(StateError('dropped'))),
      throwsStateError,
    );

    expect(device.closed, isTrue);
  });
}
