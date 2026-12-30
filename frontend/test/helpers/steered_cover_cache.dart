import 'dart:async';

import 'package:frontend/services/cover_cache.dart';

/// A cover disk cache whose calls are out until the test completes them.
class SteeredCoverCache implements CoverDiskCache {
  /// Calls of [sizeInBytes], oldest first.
  final sizes = <Completer<int>>[];

  /// Calls of [clear], oldest first.
  final clearings = <Completer<void>>[];

  @override
  Future<int> sizeInBytes() => _call(sizes);

  @override
  Future<void> clear() => _call(clearings);

  static Future<T> _call<T>(List<Completer<T>> calls) {
    final call = Completer<T>();
    calls.add(call);
    return call.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
