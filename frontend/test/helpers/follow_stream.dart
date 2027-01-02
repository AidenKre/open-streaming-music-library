import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

/// The values one subscription to [stream] gives, the next one for each call.
/// The subscription ends with the test.
Future<T> Function() followStream<T>(Stream<T> stream) {
  final values = StreamIterator(stream);
  addTearDown(values.cancel);
  return () async {
    expect(await values.moveNext(), isTrue);
    return values.current;
  };
}
